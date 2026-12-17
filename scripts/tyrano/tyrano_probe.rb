#!/usr/bin/env ruby
# encoding: UTF-8
#
# Dependency-free host-CRuby probe + host-adapter boundary for TyranoScript,
# the browser/JS visual-novel engine that runs on tyrano.js and KAG-like `.ks`
# scenarios. This is NOT a JS interpreter and NOT tyrano.js: it recognises the
# on-disk TyranoScript v5 SDK/game layout, discovers `.ks` scenarios, and defines
# the HostBridge contract a real JS/wasm or QuickJS host plugs into. The bundled
# NullHost is an in-memory recording adapter; it implements no tag behaviour and
# runs no JavaScript.
#
# JS host reuse map (where a real tyrano.js execution would plug in; see the PR
# body for the longer form):
#
#   * Browser/wasm (the natural tyrano.js host): tyrano.js expects a DOM,
#     <script> loading, fetch/XHR for scenarios/assets, localStorage for saves
#     and <img>/WebAudio. The existing web substrate is scripts/serve.rb (static
#     server with the COOP/COEP + .js/.wasm MIME headers an Emscripten-style page
#     needs), scripts/cors-proxy/ (a locked-down Cloudflare Worker that re-serves
#     cross-origin archives/assets with CORS headers) and the headless-Chrome
#     smoke pattern in scripts/wasm/browser_smoke.mjs. On that host the bridge
#     maps load_scenario/asset_url to fetch() URLs (serve.rb + the cors-proxy
#     prefix), tag_call to tyrano.js tag dispatch, and storage_get/set to
#     localStorage. This CRuby probe never shells out to node.
#
#   * Headless QuickJS / mruby-mvjs (native or wasm, deeper follow-up): the
#     mruby-mvjs gem embeds quickjs-ng (vendored at 3rd/quickjs; see
#     mruby-mvjs/mrbgem.rake and the JSContext/install_* bridge in
#     mruby-mvjs/src/mvhost.hxx), with mv_resolve_path asset rooting and
#     mruby-io-backed storage. A Tyrano QuickJS host would mirror that bridge.
#     JS eval there is a compiled mruby/C++ extension, NOT reachable from plain
#     host CRuby, and node is not a CI dependency, so this check cannot use it.
#
# The shared KAG lexer/parser is scripts/kag/kag_scenario.rb (KagScenario, from
# #3925); this file only locates scenarios and defines the host boundary, and
# the check drives KagScenario + NullHost together.

module Tyrano
  INDEX_FILE = 'index.html'
  SCENARIO_DIR = File.join('data', 'scenario')
  # Common engine directory names: TyranoScript v5 ships the engine under
  # tyrano/ (tyrano/tyrano.js); some layouts use js/.
  ENGINE_DIRS = %w[tyrano js].freeze
  ENGINE_ENTRY = 'tyrano.js'
  PLUGINS_DIR = 'plugins'

  # A TyranoScript game/SDK root: an index.html entry and/or discovered
  # data/scenario/*.ks scenarios. The engine dir and plugins/ are common markers
  # but not required for recognition (a minimal deployed bed may omit sources).
  def self.tyrano_project?(dir)
    return false if dir.nil? || !File.directory?(dir)

    !discover_scenarios(dir).empty? || File.file?(File.join(dir, INDEX_FILE))
  end

  # Game-root-relative, sorted `.ks` scenario paths under data/scenario
  # (e.g. "data/scenario/first.ks"). Returns [] when there is no scenario dir.
  def self.discover_scenarios(root)
    root = File.expand_path(root.to_s)
    pattern = File.join(root, SCENARIO_DIR, '*.ks')
    prefix = root + File::SEPARATOR
    Dir.glob(pattern).sort.map do |f|
      f.start_with?(prefix) ? f[prefix.length..] : f
    end
  end

  # Engine/entry markers for a root: the index.html <script src> values, whether
  # one references tyrano.js, which engine dirs (tyrano/ and/or js/) and marker
  # files exist, and whether plugins/ is present. Layout detection only; it does
  # not validate or execute the engine.
  def self.engine_entry(root)
    root = File.expand_path(root.to_s)
    result = {
      index: false,
      script_srcs: [],
      references_tyrano_js: false,
      engine_dirs: [],
      engine_marker_files: [],
      plugins_dir: false
    }

    index_path = File.join(root, INDEX_FILE)
    if File.file?(index_path)
      result[:index] = true
      html = File.read(index_path, encoding: 'UTF-8')
      srcs = html.scan(/\bsrc\s*=\s*["']([^"']+)["']/i).flatten
      result[:script_srcs] = srcs
      result[:references_tyrano_js] = srcs.any? { |s| s.downcase.include?(ENGINE_ENTRY) }
    end

    ENGINE_DIRS.each do |d|
      next unless File.directory?(File.join(root, d))

      result[:engine_dirs] << d
      marker = File.join(root, d, ENGINE_ENTRY)
      result[:engine_marker_files] << File.join(d, ENGINE_ENTRY) if File.file?(marker)
    end

    result[:plugins_dir] = File.directory?(File.join(root, PLUGINS_DIR))
    result
  end

  # Full additive layout report for a bed root.
  def self.analyze(root)
    root = File.expand_path(root.to_s)
    {
      root: root,
      tyrano_project: tyrano_project?(root),
      index: File.file?(File.join(root, INDEX_FILE)),
      scenarios: discover_scenarios(root),
      engine: engine_entry(root)
    }
  end

  # Dispatch parsed KagScenario nodes to a HostBridge. Every
  # `[:tag, name, attrs, line]` node becomes host.tag_call(name, attrs, text),
  # where `text` is the narration/dialogue mixed into the same source line (nil
  # for a standalone tag) -- a real host maps that to its queued text buffer.
  # This is a probe driver only: it forwards tags, it does not implement or run
  # them, and it never evaluates JavaScript.
  def self.dispatch(host, nodes)
    text_by_line = {}
    nodes.each do |n|
      next unless n[0] == :text

      line = n.last
      (text_by_line[line] ||= '') << n[1].to_s
    end

    nodes.each do |n|
      next unless n[0] == :tag

      _, name, attrs, line = n
      text = text_by_line[line]
      text = nil if text.nil? || text.empty?
      host.tag_call(name, attrs, text)
    end
    nil
  end

  # HostBridge is the adapter CONTRACT a real TyranoScript JS/wasm or QuickJS
  # host must satisfy. Include it and implement the five methods; the defaults
  # raise NotImplementedError so an incomplete host fails loudly. The null
  # in-memory implementation is Tyrano::NullHost.
  #
  #   load_scenario(path)              -> String source of a .ks scenario
  #                                      (browser: fetch; QuickJS/mruby-io: read)
  #   tag_call(name, attrs, text)      called per parsed KAG/Tyrano tag
  #                                      (browser: tyrano tag dispatch;
  #                                       QuickJS: native bridge)
  #   storage_get(key) / storage_set(key, value)
  #                                      save/variable storage
  #                                      (browser: localStorage; QuickJS: files)
  #   asset_url(path)                  resolve a game-relative asset (bg/chara
  #                                      storage) to a loadable URL/path
  #                                      (browser: serve.rb + cors-proxy;
  #                                       QuickJS: mv_resolve_path-style base dir)
  module HostBridge
    def load_scenario(_path)
      raise NotImplementedError, "#{self.class} must implement #load_scenario(path) -> String"
    end

    def tag_call(_name, _attrs, _text)
      raise NotImplementedError, "#{self.class} must implement #tag_call(name, attrs, text)"
    end

    def storage_get(_key)
      raise NotImplementedError, "#{self.class} must implement #storage_get(key)"
    end

    def storage_set(_key, _value)
      raise NotImplementedError, "#{self.class} must implement #storage_set(key, value)"
    end

    def asset_url(_path)
      raise NotImplementedError, "#{self.class} must implement #asset_url(path) -> String"
    end
  end

  # NullHost is an in-memory, recording HostBridge used by the probe/check. It
  # serves scenario source from the game root, records every bridge call, keeps
  # storage in a Hash and roots asset paths on the game directory. It implements
  # NO tag behaviour and runs NO JavaScript -- it is the seam a real host
  # replaces, and the evidence that the probe reached the bridge boundary.
  class NullHost
    include HostBridge

    attr_reader :root, :calls, :loaded_scenarios, :tag_calls, :storage, :asset_urls

    def initialize(root)
      @root = File.expand_path(root.to_s)
      @calls = []
      @loaded_scenarios = []
      @tag_calls = []
      @storage = {}
      @asset_urls = []
    end

    def load_scenario(path)
      record(:load_scenario, path)
      @loaded_scenarios << path
      File.read(File.expand_path(path.to_s, @root), encoding: 'UTF-8')
    end

    def tag_call(name, attrs, text)
      record(:tag_call, name, attrs, text)
      @tag_calls << [name, attrs, text]
      nil
    end

    def storage_get(key)
      record(:storage_get, key)
      @storage[key]
    end

    def storage_set(key, value)
      record(:storage_set, key, value)
      @storage[key] = value
    end

    def asset_url(path)
      record(:asset_url, path)
      @asset_urls << path
      # The null host only roots the path. A real browser host returns an
      # http(s) URL served by scripts/serve.rb (with the cors-proxy prefix for
      # cross-origin archives); a QuickJS host resolves against its game base dir.
      File.expand_path(path.to_s, @root)
    end

    private

    def record(*entry)
      @calls << entry
    end
  end
end
