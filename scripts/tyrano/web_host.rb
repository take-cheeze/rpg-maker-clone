#!/usr/bin/env ruby
# encoding: UTF-8
#
# Tyrano::WebHost -- a pure, dependency-free PLANNER/ADAPTER for the real
# browser/wasm TyranoScript host. It maps the merged Tyrano::HostBridge
# contract (scripts/tyrano/tyrano_probe.rb, #3930) onto the browser path that
# already exists in this repo, WITHOUT fetching, running JS, shelling out to
# node, loading an SDK or touching the network:
#
#   load_scenario / asset_url -> the fetch() URL a browser host would request,
#                                served by scripts/serve.rb (static root, COOP/
#                                COEP, .js/.wasm MIME), with the optional
#                                scripts/cors-proxy prefix only for a
#                                cross-origin, allow-listed host;
#   storage_get / storage_set -> the namespaced localStorage key/value plan;
#   tag_call                  -> the intended tyrano tag/component dispatch
#                                plan (no tag is executed here).
#
# It is the same five-method interface as Tyrano::HostBridge / Tyrano::NullHost
# (it `include`s the contract and matches its arities), but where NullHost
# PERFORMS the action (reads a file, writes an in-memory Hash, expands a path),
# WebHost PLANS the browser action and returns a frozen descriptor Hash. That
# return-kind difference is the adapter seam: a real browser/wasm host executes
# the plan (fetch/localStorage/tyrano dispatch), this CRuby planner only
# derives the deterministic mapping and is unit-testable with no browser.
#
# Conventions here are derived from the actual host code, not invented:
#
#   * scripts/serve.rb binds port 8000 by default and serves one directory at
#     "/"; with coep on (the default; --no-coep omits them) it sends
#     Cross-Origin-Opener-Policy: same-origin and
#     Cross-Origin-Embedder-Policy: require-corp, and maps .js/.mjs to
#     text/javascript and .wasm to application/wasm. TyranoScript .ks scenarios
#     have no MIME entry and fall back to application/octet-stream, which
#     fetch()/XHR can still read as text.
#   * scripts/cors-proxy/worker.js re-serves a cross-origin target with CORS
#     headers. It accepts a query prefix "<worker>/?url=<encoded target>" (the
#     style scripts/cors-proxy/README.md documents as "append /?url=" and the
#     one that also carries ?key= for AUTH_KEY) and a path style. ALLOWED_HOSTS
#     is a comma list where a leading dot matches the apex and subdomains
#     (".github.com" matches github.com and codeload.github.com); an unset/empty
#     list means the worker allows every host (an open proxy -- a real
#     deployment must set ALLOWED_HOSTS + AUTH_KEY + ALLOWED_ORIGINS). This
#     planner mirrors that leading-dot match and never embeds AUTH_KEY.
#   * localStorage is a single per-origin, flat key/value store. Several
#     TyranoScript beds on one origin would collide on bare keys such as
#     "save_1", so every key is prefixed with a storage namespace. The planner
#     only derives keys; it does not implement save/variable I/O.
#
# The other possible target, headless QuickJS / mruby-mvjs
# (mruby-mvjs/src/mvhost.hxx: mv_resolve_path asset rooting against
# MV::JS.base_dir=, mv_install_* natives, mruby-io-backed storage), is a native
# compiled extension not reachable from host CRuby; this planner targets the
# browser path and leaves that host as residual.

require_relative 'tyrano_probe'

module Tyrano
  class WebHost
    include HostBridge

    # serve.rb's default bind/port and the origin a local browser loads. Derived
    # from `port = 8000` / TCPServer.new('0.0.0.0', port) in scripts/serve.rb.
    DEFAULT_STATIC_ORIGIN = 'http://localhost:8000'

    # localStorage keys are flat and origin-scoped; this is the default bed
    # namespace so two Tyrano games on one origin do not share save/variable
    # keys. Override per bed with storage_namespace:.
    DEFAULT_NAMESPACE = 'tyrano'

    # The subset of scripts/serve.rb's MIME table the Tyrano browser host
    # touches. serve.rb falls back to application/octet-stream for anything not
    # listed (notably .ks scenarios); mime_for below reproduces that fallback.
    MIME = {
      '.html' => 'text/html', '.htm' => 'text/html',
      '.js' => 'text/javascript', '.mjs' => 'text/javascript',
      '.wasm' => 'application/wasm', '.json' => 'application/json',
      '.css' => 'text/css', '.txt' => 'text/plain',
      '.png' => 'image/png', '.jpg' => 'image/jpeg', '.jpeg' => 'image/jpeg',
      '.gif' => 'image/gif', '.webp' => 'image/webp', '.ogg' => 'audio/ogg',
      '.mp3' => 'audio/mpeg', '.wav' => 'audio/x-wav', '.m4a' => 'audio/mp4'
    }.freeze

    # The response-header / MIME assumptions the browser host needs, kept next
    # to the planner and asserted against the real scripts/serve.rb + worker.js
    # by web_host_check.rb so a server change is caught as drift.
    SERVE_ASSUMPTIONS = {
      static_server: 'scripts/serve.rb',
      default_port: 8000,
      default_origin: DEFAULT_STATIC_ORIGIN,
      # serve.rb sends this pair only when coep is enabled (the default). These
      # are the COOP/COEP headers an Emscripten/SharedArrayBuffer/wasm page needs.
      headers: {
        'Cross-Origin-Opener-Policy' => 'same-origin',
        'Cross-Origin-Embedder-Policy' => 'require-corp'
      }.freeze,
      coop: 'same-origin',
      coep: 'require-corp',
      mime: {
        '.js' => 'text/javascript',
        '.mjs' => 'text/javascript',
        '.wasm' => 'application/wasm'
      }.freeze,
      # TyranoScript scenarios are .ks; serve.rb has no .ks MIME entry, so they
      # are served as the generic binary type. fetch().text still decodes them.
      scenario_ext: '.ks',
      scenario_mime: 'application/octet-stream',
      # serve.rb adds "SourceMap: <path>.map" on .js/.wasm responses.
      source_map_header: 'SourceMap',
      cors_proxy: {
        worker: 'scripts/cors-proxy/worker.js',
        # Query prefix style the README documents; the planner appends the
        # percent-encoded target. AUTH_KEY (?key=) is never stored here.
        query_prefix: '/?url=',
        # Mirrors worker.js ALLOWED_HOSTS: a leading dot matches apex+subdomains.
        leading_dot_subdomains: true,
        # worker.js: an unset/empty ALLOWED_HOSTS allows every target.
        unset_allowlist_allows_all: true
      }.freeze,
      storage: {
        engine: 'localStorage',
        # localStorage is per-origin; the namespace keeps beds isolated.
        namespaced_key_separator: ':',
        default_namespace: DEFAULT_NAMESPACE
      }.freeze
    }.freeze

    attr_reader :bed_root, :static_origin, :mount_prefix, :proxy_origin,
                :allowed_hosts, :storage_namespace

    # bed_root:: the game/SDK root scripts/serve.rb would serve (filesystem
    #            path). Used only to make absolute input paths game-relative;
    #            the planner never reads or serves files itself.
    # static_origin:: origin of the serve.rb static root (default localhost:8000).
    # mount_prefix:: optional URL path prefix where the bed is mounted under the
    #                static origin (serve.rb mounts one dir at "/"; a prefix
    #                only applies behind a parent mount/proxy). Pure path join.
    # proxy_origin:: deployed cors-proxy worker origin, or nil. When nil, no
    #                target is ever proxied.
    # allowed_hosts:: Array or comma String of target host allowlist (worker
    #                 ALLOWED_HOSTS semantics). nil/empty => worker open default.
    # storage_namespace:: localStorage key prefix (default "tyrano").
    def initialize(bed_root:, static_origin: DEFAULT_STATIC_ORIGIN, mount_prefix: nil,
                   proxy_origin: nil, allowed_hosts: nil, storage_namespace: DEFAULT_NAMESPACE)
      raise ArgumentError, 'WebHost.new requires a bed_root:' if bed_root.nil? || bed_root.to_s.empty?

      @bed_root = File.expand_path(bed_root.to_s)
      @static_origin = normalize_origin(static_origin)
      @mount_prefix = normalize_prefix(mount_prefix)
      @proxy_origin = normalize_origin(proxy_origin)
      @allowed_hosts = normalize_hosts(allowed_hosts)
      @storage_namespace = normalize_namespace(storage_namespace)
      @static_scheme, @static_host, @static_port = split_origin(@static_origin)
    end

    # -- HostBridge contract (same five methods / arities as NullHost) --------

    # Plan a scenario load. NullHost returns the .ks source String; the planner
    # returns a fetch descriptor (URL + method + MIME/COOP-COEP assumptions) and
    # never fetches. Scenarios are bed-relative, so they are always same-origin
    # static URLs (the cors-proxy is for cross-origin archives/assets).
    def load_scenario(path)
      fetch_descriptor(:load_scenario, path, response: 'text')
    end

    # Plan an asset URL (bg/chara/audio/archive). Returns a descriptor whose
    # :url is the static fetch URL, or the cors-proxy-prefixed URL for a
    # cross-origin allow-listed target, or the direct cross-origin URL with
    # :proxy_applied => false when the proxy is unconfigured or the host is not
    # allowed. It does not fetch asset bytes.
    def asset_url(path)
      fetch_descriptor(:asset_url, path, response: 'asset')
    end

    # Plan a tyrano tag/component dispatch. The planner records the intended
    # call; it does NOT execute tags, components or plugins (residual). A real
    # browser host maps this onto tyrano.js's tag/component dispatcher.
    def tag_call(name, attrs, text)
      freeze_plan(
        op: :tag_call,
        dispatch: :tyrano_tag_component,
        name: name,
        attrs: attrs || {},
        text: text
      )
    end

    # Plan a localStorage read of the namespaced key. NullHost returns the
    # stored value; the planner returns the key/action plan (it has no browser
    # storage to read).
    def storage_get(key)
      storage_descriptor(:storage_get, key, action: 'getItem', value: nil)
    end

    # Plan a localStorage write of the namespaced key/value. The planner does
    # not persist; it returns the setItem plan.
    def storage_set(key, value)
      storage_descriptor(:storage_set, key, action: 'setItem', value: value)
    end

    # -- deterministic mapping helpers ---------------------------------------

    # The namespaced localStorage key for a bridge key, e.g.
    # storage_key("save_1") => "tyrano:save_1".
    def storage_key(key)
      "#{@storage_namespace}:#{key}"
    end

    # The static same-origin fetch URL for a game-relative path, applying the
    # optional mount prefix. Absolute paths under bed_root are made relative.
    def static_url(path)
      rel = game_relative(path)
      join_url(@static_origin, @mount_prefix, rel)
    end

    # The cors-proxy query-style URL for an absolute target:
    # "<proxy_origin>/?url=<percent-encoded target>". Mirrors worker.js query
    # style and the README "append /?url=" instruction. No AUTH_KEY is added.
    def proxy_url(target)
      raise ArgumentError, 'proxy_url requires a configured proxy_origin' if @proxy_origin.nil?

      @proxy_origin + SERVE_ASSUMPTIONS[:cors_proxy][:query_prefix] + encode_query(target.to_s)
    end

    # worker.js hostAllowed semantics: nil/empty allowlist => allow all; a
    # leading-dot entry matches the apex and any subdomain (".github.com"
    # matches "github.com" and "codeload.github.com", not "evilgithub.com");
    # an exact entry matches only that host.
    def host_allowed?(host)
      return true if @allowed_hosts.nil? || @allowed_hosts.empty?

      h = host.to_s.downcase
      @allowed_hosts.any? do |entry|
        e = entry.downcase
        if e.start_with?('.')
          h == e[1..] || h.end_with?(e)
        else
          h == e
        end
      end
    end

    # The COOP/COEP + MIME assumptions, as a frozen Hash (also embedded in
    # fetch plans). The check asserts these match the real serve.rb/worker.js.
    def serve_assumptions
      SERVE_ASSUMPTIONS
    end

    private

    # -- descriptors ----------------------------------------------------------

    def fetch_descriptor(op, path, response:)
      s = path.to_s
      base = {
        op: op,
        path: s,
        method: 'GET',
        response: response,
        storage: :fetch
      }

      if http_url?(s)
        target = s
        if same_origin?(target)
          # An absolute URL pointing at our own static origin is still
          # same-origin: serve.rb already supplies COOP/COEP/CORS, so it must
          # never be sent through the cross-origin proxy.
          freeze_plan(base.merge(
                        url: target, via: :static, proxy_applied: false,
                        host_allowed: true, target: nil,
                        mime: mime_for(url_path(target))
                      ))
        elsif @proxy_origin && host_allowed?(host_of(target))
          # Cross-origin AND a configured proxy AND an allow-listed host: the
          # only case the cors-proxy prefix is applied.
          freeze_plan(base.merge(
                        url: proxy_url(target), via: :cors_proxy, proxy_applied: true,
                        host_allowed: true, target: target,
                        proxy_origin: @proxy_origin,
                        mime: mime_for(url_path(target))
                      ))
        else
          # Cross-origin but no proxy configured, or the host is not allowed.
          # Do NOT prefix: routing a disallowed/unconfigured target through an
          # open proxy would be wrong and an open-proxy risk. Return the direct
          # URL and let the real browser report the CORS block; the planner does
          # not fetch, so it cannot observe that failure.
          allowed = host_allowed?(host_of(target))
          reason = if @proxy_origin.nil?
                     'cors proxy origin not configured; direct cross-origin URL planned'
                   elsif !allowed
                     'target host not in ALLOWED_HOSTS; proxy prefix not applied'
                   else
                     'cross-origin target not proxied'
                   end
          freeze_plan(base.merge(
                        url: target, via: :direct_cross_origin, proxy_applied: false,
                        host_allowed: allowed, target: target, note: reason,
                        mime: mime_for(url_path(target))
                      ))
        end
      else
        rel = game_relative(s)
        freeze_plan(base.merge(
                      url: static_url(rel), via: :static, proxy_applied: false,
                      host_allowed: true, target: nil,
                      mount_prefix: @mount_prefix,
                      mime: mime_for(rel),
                      coop_coep: SERVE_ASSUMPTIONS[:headers]
                    ))
      end
    end

    def storage_descriptor(op, key, action:, value:)
      freeze_plan(
        op: op,
        storage: :localStorage,
        action: action,
        key: key.to_s,
        localStorage_key: storage_key(key),
        namespace: @storage_namespace,
        separator: SERVE_ASSUMPTIONS[:storage][:namespaced_key_separator],
        value: value
      )
    end

    def freeze_plan(hash)
      hash.freeze
    end

    # -- path / URL normalisation --------------------------------------------

    def game_relative(path)
      s = path.to_s
      return s if http_url?(s)

      expanded = File.expand_path(s, @bed_root)
      prefix = @bed_root + File::SEPARATOR
      if expanded.start_with?(prefix)
        expanded[prefix.length..]
      elsif expanded == @bed_root
        ''
      else
        # An absolute path outside the served root cannot be served by
        # serve.rb (its local_path drops ".."); fall back to the slash-stripped
        # input so the plan is still a deterministic URL path. The real host
        # would 404 it, which is honest -- the planner does not read files.
        s.sub(%r{\A/+}, '')
      end
    end

    def join_url(*parts)
      segs = []
      parts.compact.each do |part|
        seg = part.to_s.sub(%r{\A/+}, '').sub(%r{/+\z}, '')
        segs << seg unless seg.empty?
      end
      segs.join('/')
    end

    def normalize_origin(value)
      return nil if value.nil?

      v = value.to_s.strip
      return nil if v.empty?

      v.sub(%r{/+\z}, '')
    end

    def normalize_prefix(value)
      return nil if value.nil?

      v = value.to_s.strip
      v = v.sub(%r{\A/+}, '').sub(%r{/+\z}, '')
      v.empty? ? nil : v
    end

    def normalize_hosts(value)
      list =
        case value
        when nil then nil
        when Array then value
        when String then value.split(',')
        else [value.to_s]
        end
      return nil if list.nil?

      out = list.map { |h| h.to_s.strip.downcase }.reject(&:empty?)
      out.empty? ? nil : out.freeze
    end

    def normalize_namespace(value)
      v = value.nil? ? DEFAULT_NAMESPACE : value.to_s.strip
      raise ArgumentError, 'storage_namespace must be a non-empty String' if v.empty?

      v
    end

    def http_url?(s)
      s =~ %r{\Ahttps?://}i ? true : false
    end

    # Lightweight scheme/host/port parse without pulling in URI (the planner is
    # dependency-free and only needs same-origin + host allowlist decisions).
    ORIGIN_RE = %r{\A(https?)://([^/:?#]+)(?::(\d+))?}i.freeze

    def split_origin(url)
      m = url.to_s.match(ORIGIN_RE)
      return [nil, nil, nil] unless m

      scheme = m[1].downcase
      host = m[2].downcase
      port = m[3] ? m[3].to_i : (scheme == 'https' ? 443 : 80)
      [scheme, host, port]
    end

    def host_of(url)
      _, host, = split_origin(url)
      host
    end

    def same_origin?(url)
      scheme, host, port = split_origin(url)
      return false if scheme.nil? || @static_scheme.nil?

      scheme == @static_scheme && host == @static_host && port == @static_port
    end

    # The path portion of an absolute http(s) URL, for MIME lookup.
    def url_path(url)
      m = url.to_s.match(%r{\Ahttps?://[^/?#]+([^?#]*)}i)
      m ? m[1].to_s : ''
    end

    def mime_for(path)
      ext = File.extname(path.to_s.split('?', 2).first.to_s).downcase
      MIME.fetch(ext, 'application/octet-stream')
    end

    # Percent-encode a query parameter value the way encodeURIComponent /
    # URI.encode_www_form_component would for the worker's ?url= target. The
    # worker decodes with URLSearchParams, so percent-encoding every
    # non-unreserved byte is correct (space becomes %20, which URLSearchParams
    # decodes alongside "+"). Kept local to avoid a stdlib/URI dependency.
    def encode_query(s)
      s.bytes.map do |b|
        c = b.chr
        if c =~ /[A-Za-z0-9\-_.~]/
          c
        else
          format('%%%02X', b)
        end
      end.join
    end
  end
end
