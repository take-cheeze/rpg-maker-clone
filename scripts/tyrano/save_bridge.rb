#!/usr/bin/env ruby
# encoding: UTF-8
#
# Tyrano::SaveBridge -- a pure, dependency-free host save/storage ADAPTER and
# planner for the TyranoScript web family. It sits on top of the merged
# Tyrano::HostBridge contract (scripts/tyrano/tyrano_probe.rb, #3930) and the
# Tyrano::WebHost planner (scripts/tyrano/web_host.rb, #3940) and adds the
# documented residual: namespaced save-slot/config key planning plus a
# versioned host save ENVELOPE with a deterministic dump/load round-trip.
#
# It is NOT a reverse-engineered real TyranoScript save format and it runs NO
# JavaScript/tag/component/plugin code:
#
#   * The envelope below is a HOST-side container
#     ("tyrano-host-save" v1), not the on-disk shape tyrano.js writes to
#     localStorage/WebStorage or to its save files. Mapping the real
#     tyrano.js variable object (`TF`/`sf`/`f`), its save/load tag behaviour
#     and the actual localStorage keys is residual and needs a real SDK bed.
#   * NullHost PERFORMS storage in an in-memory Hash and has no namespace, so
#     the bridge adds the "<namespace>:<key>" prefix itself. WebHost PLANS
#     browser localStorage actions (getItem/setItem descriptors) and already
#     owns the same "<namespace>:<key>" mapping, so the bridge passes logical
#     keys to it and lets the planner prefix them. The two return kinds are
#     the same perform-vs-plan seam documented in web_host.rb.
#   * There is no network, no fetch, no node, no QuickJS/wasm execution, no
#     tyrano.js/SDK download and no vendored game data. All fixtures are
#     synthetic.
#
# The envelope text codec is a tiny tagged, length-prefixed, PARSE-ONLY format
# (no eval/send/const_get/method_missing, no Marshal, no YAML.load, no JSON
# dependency -- the merged tyrano/renpy host checks use only stdlib-free CRuby,
# so this matches that house style). Strings are byte-length framed, which
# makes embedded newlines/arbitrary text safe without escaping; every parse
# failure is reported as the narrow Tyrano::SaveBridge::FormatError, never as a
# raw IndexError/ArgumentError/ScriptError crash.

require_relative 'tyrano_probe'

module Tyrano
  class SaveBridge
    include HostBridge

    # Raised when stored save text is not a recognisable, supported, intact
    # host envelope. A narrow StandardError subclass so callers can rescue
    # save-load problems specifically instead of catching every Exception.
    class FormatError < StandardError; end

    # Wire/codec magic for the envelope text framing, and the envelope schema
    # identity carried inside the Hash. The magic lets load reject unrelated
    # localStorage values before parsing; FORMAT/VERSION are the in-Hash
    # identity a real host would branch on.
    MAGIC_LINE = 'TYRANO-HOST-SAVE-ENVELOPE'.freeze
    MAGIC = "#{MAGIC_LINE}\n".freeze
    FORMAT = 'tyrano-host-save'.freeze
    VERSION = 1

    # Must match Tyrano::WebHost::DEFAULT_NAMESPACE; the check asserts this
    # alignment so the two planners cannot drift.
    DEFAULT_NAMESPACE = 'tyrano'.freeze

    # Logical key segments. Slots are "save_<positive integer>"; the global
    # config object is "config" (or "config_<name>" for named sections). Both
    # are prefixed by the storage namespace, so full keys look like
    # "tyrano:save_1" / "tyrano:config" and never collide with each other or
    # across beds/namespaces on a shared origin/localStorage.
    SLOT_PREFIX = 'save_'.freeze
    CONFIG_KEY = 'config'.freeze
    KEY_SEPARATOR = ':'.freeze

    attr_reader :host, :namespace

    # host:: a Tyrano::NullHost (performing, in-memory) or Tyrano::WebHost
    #       (planner), or any HostBridge-compatible adapter.
    # namespace:: localStorage key prefix. Defaults to the wrapped WebHost's
    #            own storage_namespace when present, else "tyrano". An explicit
    #            namespace overrides (used to isolate NullHost beds).
    def initialize(host:, namespace: nil)
      raise ArgumentError, 'SaveBridge.new requires a host:' if host.nil?

      @host = host
      derived = host.respond_to?(:storage_namespace) ? host.storage_namespace : nil
      @namespace = (namespace || derived || DEFAULT_NAMESPACE).to_s.strip
      if @namespace.empty?
        raise ArgumentError, 'storage namespace must be a non-empty String'
      end
      @namespace.freeze
    end

    # -- HostBridge contract (same five methods / arities as NullHost/WebHost) -

    def load_scenario(path)
      @host.load_scenario(path)
    end

    def tag_call(name, attrs, text)
      @host.tag_call(name, attrs, text)
    end

    # Read a logical storage key (e.g. "save_1" or "config"). The bridge
    # normalises an already-namespaced key, then either performs the read
    # (NullHost, using the full namespaced key) or returns the WebHost
    # getItem descriptor plan (WebHost, which namespaces the logical key).
    def storage_get(key)
      logical = strip_namespace(key)
      if planner_host?
        @host.storage_get(logical)
      else
        @host.storage_get(storage_key(logical))
      end
    end

    # Write a logical storage key/value. NullHost performs the write under the
    # full namespaced key and returns the stored value; WebHost returns the
    # frozen setItem descriptor plan and does not persist.
    def storage_set(key, value)
      logical = strip_namespace(key)
      if planner_host?
        @host.storage_set(logical, value)
      else
        @host.storage_set(storage_key(logical), value)
      end
    end

    def asset_url(path)
      @host.asset_url(path)
    end

    # -- key planning (aligned with Tyrano::WebHost#storage_key) --------------

    # The full namespaced localStorage key for a logical key, e.g.
    # storage_key("save_1") => "tyrano:save_1". Idempotent: passing an already
    # namespaced key does not double the prefix.
    def storage_key(logical_key)
      "#{@namespace}#{KEY_SEPARATOR}#{strip_namespace(logical_key)}"
    end
    alias namespaced_key storage_key

    def slot_logical_key(slot)
      "#{SLOT_PREFIX}#{self.class.normalize_slot(slot)}"
    end

    def config_logical_key(name = nil)
      return CONFIG_KEY if name.nil? || name.to_s.strip.empty?

      section = name.to_s.strip
      unless section =~ /\A[A-Za-z0-9_-]+\z/
        raise ArgumentError,
              "invalid config key name: #{name.inspect} (use letters, digits, '_' or '-')"
      end

      "#{CONFIG_KEY}_#{section}"
    end

    def slot_storage_key(slot)
      storage_key(slot_logical_key(slot))
    end

    def config_storage_key(name = nil)
      storage_key(config_logical_key(name))
    end

    # -- save / load / list event descriptors ---------------------------------

    # Build + encode a save envelope for slot and write it through the host.
    # Returns a frozen descriptor the future tag/JS bridge consumes: for a
    # performing NullHost `performed: true` and the text is really stored; for
    # a WebHost planner `performed: false` and host_result is the setItem plan.
    def save_slot(slot, vars, saved_at: nil)
      n = self.class.normalize_slot(slot)
      logical = slot_logical_key(n)
      envelope = self.class.build_envelope(slot: n, vars: vars, saved_at: saved_at)
      text = self.class.dump(envelope)
      host_result = storage_set(logical, text)

      {
        op: :save_slot,
        performed: !planner_host?,
        storage: :localStorage,
        action: 'setItem',
        slot: n,
        key: logical,
        localStorage_key: storage_key(logical),
        namespace: @namespace,
        format: FORMAT,
        version: VERSION,
        saved_at: envelope['saved_at'],
        vars: vars,
        data: text,
        host_result: host_result
      }.freeze
    end

    # Read a slot through the host. NullHost performs the read and parses the
    # envelope (found:false for an empty slot; FormatError for corrupt/unknown
    # bytes). WebHost has no real storage, so it returns the getItem read plan
    # (performed:false, found:nil) -- the real browser/QuickJS host executes
    # that read and then calls SaveBridge.load on the returned text.
    def load_slot(slot)
      n = self.class.normalize_slot(slot)
      logical = slot_logical_key(n)
      full_key = storage_key(logical)

      if planner_host?
        plan = storage_get(logical)
        return {
          op: :load_slot,
          performed: false,
          found: nil,
          storage: :localStorage,
          action: 'getItem',
          slot: n,
          key: logical,
          localStorage_key: full_key,
          namespace: @namespace,
          host_result: plan,
          note: 'planner only: the real host reads localStorage then parses the envelope'
        }.freeze
      end

      text = storage_get(logical)
      if text.nil?
        return {
          op: :load_slot,
          performed: true,
          found: false,
          storage: :localStorage,
          action: 'getItem',
          slot: n,
          key: logical,
          localStorage_key: full_key,
          namespace: @namespace
        }.freeze
      end

      envelope = self.class.load(text)
      {
        op: :load_slot,
        performed: true,
        found: true,
        storage: :localStorage,
        action: 'getItem',
        slot: n,
        key: logical,
        localStorage_key: full_key,
        namespace: @namespace,
        envelope: envelope,
        vars: envelope['vars'],
        saved_at: envelope['saved_at'],
        version: envelope['version'],
        host_result: text
      }.freeze
    end

    # List the save slots present for this namespace. NullHost reads its
    # in-memory key Hash and returns sorted slot numbers; a WebHost planner
    # returns the intended localStorage key-listing plan (real enumeration is
    # residual -- localStorage has no list API, the browser host iterates
    # key(i)/length or Object.keys and filters the prefix).
    def list_slots
      prefix = "#{@namespace}#{KEY_SEPARATOR}#{SLOT_PREFIX}"

      if planner_host?
        return {
          op: :list_slots,
          performed: false,
          storage: :localStorage,
          action: 'listKeys',
          namespace: @namespace,
          key_prefix: prefix,
          slot_key_pattern: "#{prefix}<slot>",
          note: 'planner only: the real host enumerates localStorage keys and filters this prefix'
        }.freeze
      end

      keys = performing_storage_keys
      matching = keys.select { |k| k.to_s.start_with?(prefix) }.sort
      slots = self.class.slot_numbers_from_keys(keys, namespace: @namespace)

      {
        op: :list_slots,
        performed: true,
        storage: :localStorage,
        action: 'listKeys',
        namespace: @namespace,
        key_prefix: prefix,
        slots: slots,
        keys: matching
      }.freeze
    end

    # -- envelope codec + key parsing (pure, no host) -------------------------

    # Build the deterministic versioned envelope Hash. String keys, fixed
    # field order; vars is the game variable snapshot (a JSON-like Hash).
    def self.build_envelope(slot:, vars:, saved_at: nil)
      raise ArgumentError, 'envelope vars must be a Hash' unless vars.is_a?(Hash)

      n = normalize_slot(slot)
      {
        'format' => FORMAT,
        'version' => VERSION,
        'slot' => n,
        'saved_at' => saved_at || default_timestamp,
        'vars' => vars
      }
    end

    # Encode an envelope Hash (or any supported JSON-like value) to deterministic
    # tagged text. The first line is the wire magic; the body is the value tree.
    def self.dump(envelope)
      raise ArgumentError, 'envelope must be a Hash' unless envelope.is_a?(Hash)

      buf = String.new.force_encoding(Encoding::BINARY)
      buf << MAGIC
      encode_value(envelope, buf)
      buf
    end

    # Parse envelope text produced by dump. Raises FormatError (never a raw
    # crash) for non-String/empty input, bad magic, an unknown format/version,
    # missing fields, truncation, unknown tags or trailing garbage.
    def self.load(text)
      raise FormatError, 'save envelope must be a String' unless text.is_a?(String)

      data = text.b
      raise FormatError, 'save envelope is empty' if data.empty?

      reader = Reader.new(data)
      magic = reader.read_line
      unless magic == MAGIC_LINE
        raise FormatError,
              "unknown save envelope (bad magic: #{magic.to_s.slice(0, 32).inspect})"
      end

      root = reader.read_value
      reader.finish!

      raise FormatError, 'save envelope root is not a Hash' unless root.is_a?(Hash)

      format = root['format']
      unless format == FORMAT
        raise FormatError, "unknown save envelope format: #{format.inspect}"
      end

      version = root['version']
      unless version == VERSION
        raise FormatError,
              "unsupported save envelope version: #{version.inspect} (expected #{VERSION})"
      end

      %w[slot saved_at vars].each do |field|
        unless root.key?(field)
          raise FormatError, "save envelope missing field: #{field}"
        end
      end

      unless root['slot'].is_a?(Integer)
        raise FormatError, 'save envelope slot must be an Integer'
      end
      unless root['vars'].is_a?(Hash)
        raise FormatError, 'save envelope vars must be a Hash'
      end

      root
    rescue FormatError
      raise
    rescue StandardError => e
      # Defensive parse boundary: a bounds/type bug in the cursor must surface
      # as the narrow FormatError, not as a raw IndexError/ArgumentError.
      raise FormatError, "corrupt save envelope: #{e.class}: #{e.message}"
    end

    # Extract sorted unique positive slot numbers from a list of storage keys
    # for one namespace. Keys from other namespaces or bare logical keys are
    # ignored, so beds/namespaces cannot leak slots into each other's lists.
    def self.slot_numbers_from_keys(keys, namespace:)
      prefix = "#{namespace}#{KEY_SEPARATOR}#{SLOT_PREFIX}"
      Array(keys).each_with_object([]) do |key, acc|
        s = key.to_s
        next unless s.start_with?(prefix)

        suffix = s[prefix.length..]
        next unless suffix =~ /\A\d+\z/

        n = suffix.to_i
        next if n <= 0

        acc << n
      end.uniq.sort
    end

    # Strict positive-integer slot normalisation (ArgumentError for programmer
    # input; FormatError is reserved for corrupt envelope load).
    def self.normalize_slot(slot)
      n =
        case slot
        when Integer
          slot
        when String
          s = slot.strip
          unless s =~ /\A\d+\z/
            raise ArgumentError,
                  "invalid save slot: #{slot.inspect} (expected a positive Integer)"
          end
          s.to_i
        else
          raise ArgumentError,
                "invalid save slot: #{slot.inspect} (expected a positive Integer)"
        end

      raise ArgumentError, "save slot must be positive, got #{n}" if n <= 0

      n
    end

    def self.default_timestamp
      Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    # -- encoder (tagged, length-prefixed; parse-only counterpart in Reader) --

    def self.encode_value(value, buf)
      case value
      when Hash
        buf << "H#{value.size}\n"
        value.each do |k, v|
          encode_value(k, buf)
          encode_value(v, buf)
        end
      when Array
        buf << "A#{value.size}\n"
        value.each { |e| encode_value(e, buf) }
      when String
        buf << "S#{value.bytesize}\n"
        buf << value.b
        buf << "\n"
      when Integer
        buf << "I#{value}\n"
      when Float
        buf << "D#{value}\n"
      when true
        buf << "B1\n"
      when false
        buf << "B0\n"
      when nil
        buf << "N\n"
      else
        raise ArgumentError,
              "cannot encode save value: unsupported type #{value.class} (only Hash/Array/String/Integer/Float/true/false/nil)"
      end
      buf
    end

    private

    # WebHost is a pure planner that owns namespacing and returns descriptor
    # Hashes; NullHost performs storage in a Hash and has no storage_key. This
    # is a capability check (respond_to?), not dynamic dispatch -- no send.
    def planner_host?
      @host.respond_to?(:storage_key)
    end

    def strip_namespace(key)
      s = key.to_s
      prefix = "#{@namespace}#{KEY_SEPARATOR}"
      if s.start_with?(prefix)
        s[prefix.length..]
      else
        s
      end
    end

    # The enumerable key list of a performing in-memory host (NullHost). A
    # performing host without an enumerable store yields no keys rather than
    # raising; a real file/QuickJS host list is residual.
    def performing_storage_keys
      if @host.respond_to?(:storage) && @host.storage.respond_to?(:keys)
        @host.storage.keys
      else
        []
      end
    end

    # Parse-only cursor over the deterministic envelope text. Every structural
    # problem raises FormatError; there is no eval/send/const_get/method_missing.
    class Reader # :nodoc:
      def initialize(data)
        @data = data.b
        @pos = 0
      end

      def read_line
        nl = @data.index("\n", @pos)
        if nl.nil?
          raise FormatError, 'corrupt save envelope: truncated line (missing newline)'
        end

        line = @data.byteslice(@pos...nl)
        @pos = nl + 1
        line = line.force_encoding(Encoding::UTF_8)
        line = line.chomp("\r") if line.end_with?("\r")
        line
      end

      def read_value
        tag = read_line

        if (m = /\AH(\d+)\z/.match(tag))
          read_hash(m[1].to_i)
        elsif (m = /\AA(\d+)\z/.match(tag))
          read_array(m[1].to_i)
        elsif (m = /\AS(\d+)\z/.match(tag))
          read_string(m[1].to_i)
        elsif (m = /\AI(-?\d+)\z/.match(tag))
          m[1].to_i
        elsif (m = /\AD(.*)\z/.match(tag))
          parse_float(m[1])
        elsif tag == 'B1'
          true
        elsif tag == 'B0'
          false
        elsif tag == 'N'
          nil
        else
          raise FormatError,
                "corrupt save envelope: unknown value tag #{tag.slice(0, 16).inspect}"
        end
      end

      def finish!
        rest = @pos < @data.bytesize ? @data.byteslice(@pos..-1).to_s : ''
        return true if rest =~ /\A[\s\n\r\t ]*\z/

        raise FormatError, 'corrupt save envelope: trailing data after envelope'
      end

      private

      def read_hash(count)
        hash = {}
        count.times do
          key = read_value
          value = read_value
          hash[key] = value
        end
        hash
      end

      def read_array(count)
        Array.new(count) { read_value }
      end

      def read_string(length)
        if length < 0 || @pos + length > @data.bytesize
          raise FormatError, 'corrupt save envelope: truncated string payload'
        end

        bytes = @data.byteslice(@pos, length)
        @pos += length

        if @data.byteslice(@pos, 1) != "\n"
          raise FormatError, 'corrupt save envelope: missing string terminator'
        end
        @pos += 1

        bytes.force_encoding(Encoding::UTF_8)
      end

      def parse_float(token)
        Float(token)
      rescue ArgumentError, TypeError
        raise FormatError,
              "corrupt save envelope: bad float #{token.to_s.slice(0, 24).inspect}"
      end
    end
  end
end
