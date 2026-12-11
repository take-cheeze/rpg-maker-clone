# Reads Ren'Py .rpa archives (renpy/loader.py's Archive).
#
# Layout, as Ren'Py writes it:
#
#   RPA-3.0 <hex offset of the index> <hex key>\n
#   <file data ...>
#   <index at the offset: zlib-compressed Python pickle>
#
# The index is a pickle of a dict mapping each member's name to a list of
# (offset, length, prefix) tuples -- a member may be split in pieces, and
# `prefix` is bytes stored inline before the data at `offset`. Version 2 is
# `RPA-2.0 <hex offset>` with no key; version 3 stores each offset and
# length XORed with its 32-bit key (renpy/loader.py RPAv3ArchiveHandler);
# the data itself is plain. Version 1 is `RPA-1.0 <hex offset>` whose index is a
# Python literal rather than a pickle; like Ren'Py itself, it is refused
# here as too old to be worth the parser.
#
# The pickle reader is deliberately small: it covers exactly the opcodes
# Ren'Py's index and .rpyc ASTs use and refuses anything else by name, so a corrupt or
# foreign archive is a clear Renpy::Error, never a half-read one. Written
# in the mruby/CRuby common subset (no encodings, no unpack beyond what the
# gem already uses), the same rules as script.rb.
module Renpy
  # zlib inflate. The game build has RGSS.zlib_inflate (mruby-rgss's native
  # decompressor); the CRuby harness defines the same method over the Zlib
  # stdlib, so both run the identical code here.
  def self.zlib_inflate(bytes, path)
    unless defined?(RGSS) && RGSS.respond_to?(:zlib_inflate)
      raise Error, "#{path}: zlib_unavailable (no RGSS.zlib_inflate)"
    end
    # binary, as Zlib's: the pickle reader indexes it by byte, a UTF-8 String by character
    RGSS.zlib_inflate(bytes).b
  # StandardError: the game raises RGSS::RGSSError, the harness Zlib::Error;
  # either is a corrupt stream, reported as this file's Error.
  rescue StandardError => e
    raise e if e.is_a?(Error)
    raise Error, "#{path}: zlib inflate failed (#{e.message})"
  end

  class Archive
    MAGIC3 = "RPA-3.0 "
    MAGIC2 = "RPA-2.0 "
    MAGIC1 = "RPA-1.0 "
    HEADER_MAX = 1024

    # key: the RPA-3.0 key's four bytes, low first ([0, 0, 0, 0] for 2.0).
    attr_reader :path, :version, :key, :entries

    def self.open(path)
      new(path)
    end

    def initialize(path)
      @path = path
      @entries = {}
      File.open(path, "rb") do |f|
        header = read_header(f)
        parse_header(header)
        f.seek(@index_offset)
        packed = f.read
        raise Error, "#{path}: empty index" if packed.nil? || packed.empty?
        raw = inflate(packed)
        pick = Unpickler.new(raw).run
        unless pick.is_a?(Hash)
          raise Error, "#{path}: index is not a dict (#{pick.class})"
        end
        pick.each do |name, pieces|
          @entries[name] = pieces.map { |t| [unkey(t[0]), unkey(t[1]), t[2] || ""] }
        end
      end
    end

    def exist?(rel)
      @entries.key?(rel)
    end

    def read(rel)
      pieces = @entries[rel]
      raise Error, "#{@path}: no such member #{rel.inspect}" if pieces.nil?
      data = ""
      File.open(@path, "rb") do |f|
        pieces.each do |offset, length, prefix|
          f.seek(offset)
          chunk = f.read(length)
          if chunk.nil? || chunk.bytesize != length
            raise Error, "#{@path}: short read for #{rel.inspect}"
          end
          data << chunk
        end
      end
      first = pieces.first
      data = first[2] + data unless first.nil?
      data
    end

    private

    # First line of the archive, up to the newline (or HEADER_MAX bytes).
    def read_header(f)
      buf = ""
      HEADER_MAX.times do
        c = f.getc
        break if c.nil? || c == "\n"
        buf << c
      end
      buf
    end

    def parse_header(header)
      if header.start_with?(MAGIC3)
        fields = header[MAGIC3.size..].split
        raise Error, "#{@path}: bad RPA-3.0 header" unless fields.size == 2
        @version = 3
        @index_offset = hex(fields[0])
        @key = key_bytes(fields[1])
      elsif header.start_with?(MAGIC2)
        fields = header[MAGIC2.size..].split
        raise Error, "#{@path}: bad RPA-2.0 header" unless fields.size == 1
        @version = 2
        @index_offset = hex(fields[0])
        @key = [0, 0, 0, 0]
      elsif header.start_with?(MAGIC1)
        raise Error, "#{@path}: RPA-1.0 (pre-2008) archives are not supported"
      else
        raise Error, "#{@path}: not an RPA archive (#{header[0, 16].inspect})"
      end
    end

    # "1a2b3c" -> Integer. Only [0-9a-fA-F] is accepted, so a malformed
    # header fails here rather than as a weird offset later.
    def hex(s)
      raise Error, "#{@path}: bad hex #{s.inspect}" unless s.match?(/\A[0-9a-fA-F]+\z/)
      s.to_i(16)
    end

    def inflate(bytes)
      Renpy.zlib_inflate(bytes, @path)
    end

    # Ren'Py reads the key as 8 hex digits; kept as bytes so a key past
    # 0x7fff_ffff never becomes a bignum on a 32-bit mrb_int.
    def key_bytes(s)
      raise Error, "#{@path}: bad hex #{s.inspect}" unless s.match?(/\A[0-9a-fA-F]{1,8}\z/)
      digits = ("0000000" + s)[-8, 8]
      [6, 4, 2, 0].map { |at| digits[at, 2].to_i(16) }
    end

    # An index offset or length XOR the key, byte-wise over the low 32 bits.
    # Past 0x7fff_ffff the pickle holds a 5-byte long (Unpickler keeps it
    # raw); a member that far into the file is refused.
    def unkey(v)
      if v.is_a?(Integer) && v >= 0
        b = [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]
      elsif v.is_a?(PyObject) && v.cls == "builtins.int" && v.args[0].is_a?(String)
        raw = v.args[0]
        b = [0, 1, 2, 3].map { |k| k < raw.size ? raw.getbyte(k) : 0 }
      else
        raise Error, "#{@path}: bad index value #{v.inspect}"
      end
      b = [0, 1, 2, 3].map { |k| b[k] ^ @key[k] }
      raise Error, "#{@path}: member past 2 GiB" if b[3] >= 0x80
      b[0] | (b[1] << 8) | (b[2] << 16) | (b[3] << 24)
    end
  end

  # A Python global (`module.name`) named by GLOBAL / STACK_GLOBAL. Only a
  # name: nothing is imported or called.
  class PyGlobal
    attr_reader :name

    def initialize(name)
      @name = name
    end
  end

  # An object the pickle rebuilt by NEWOBJ / REDUCE: its class name, the
  # constructor arguments and the attributes BUILD gave it. `state` keeps a
  # BUILD state that is not an attribute dict (renpy.ast.PyCode's tuple);
  # `items` takes APPENDs onto a list subclass this reader does not map.
  class PyObject
    attr_reader :cls, :args, :attrs, :items
    attr_accessor :state

    def initialize(cls, args)
      @cls = cls
      @args = args
      @attrs = {}
      @items = []
      @state = nil
    end

    # The last dotted component: "renpy.ast.Say" -> "Say".
    def short
      @cls.split(".").last
    end

    def [](key)
      @attrs[key]
    end
  end

  # A bounded Python-pickle reader, protocols 2-5: the opcodes RPA indexes
  # and .rpyc ASTs (renpy/script.py) use, each handled explicitly; anything
  # else raises with the opcode. Objects come back as PyObject data --
  # nothing named in the pickle is ever imported or called -- except the
  # container classes listed below, which become plain Arrays / Hashes.
  class Unpickler
    MARK = Object.new

    LIST_CLASSES = %w[
      renpy.revertable.RevertableList renpy.python.RevertableList
      renpy.revertable.RevertableSet renpy.python.RevertableSet
      builtins.set builtins.frozenset __builtin__.set __builtin__.frozenset
      builtins.list __builtin__.list
    ].freeze
    DICT_CLASSES = %w[
      renpy.revertable.RevertableDict renpy.python.RevertableDict
      collections.OrderedDict builtins.dict __builtin__.dict
    ].freeze
    RECONSTRUCTORS = %w[copyreg._reconstructor copy_reg._reconstructor].freeze

    def initialize(bytes)
      @b = bytes
      @i = 0
      @stack = []
      @memo = {}
    end

    # Every opcode consumes at least one byte, so the loop is bounded by the
    # input size.
    def run
      until @i >= @b.size
        op = byte
        case op
        when 0x80 # PROTO
          raise Error, "pickle: unsupported protocol" if byte > 5
        when 0x95 # FRAME
          # The frame length is a buffering hint; the opcodes inside it
          # follow inline. Skipped, not decoded: it is a 64-bit word.
          skip(8)
        when 0x7d # EMPTY_DICT
          push({})
        when 0x5d, 0x29, 0x8f # EMPTY_LIST, EMPTY_TUPLE, EMPTY_SET
          push([])
        when 0x28 # MARK
          push(MARK)
        when 0x30 # POP
          pop
        when 0x31 # POP_MARK
          pop_to_mark
        when 0x32 # DUP
          push(top)
        when 0x71 # BINPUT
          @memo[byte] = top
        when 0x72 # LONG_BINPUT
          @memo[u32] = top
        when 0x70 # PUT
          @memo[line.to_i] = top
        when 0x94 # MEMOIZE
          @memo[@memo.size] = top
        when 0x67 # GET
          push(memo_get(line.to_i))
        when 0x68 # BINGET
          push(memo_get(byte))
        when 0x6a # LONG_BINGET
          push(memo_get(u32))
        when 0x58, 0x54, 0x42 # BINUNICODE, BINSTRING, BINBYTES
          push(bytes_as(u32))
        when 0x8c, 0x43, 0x55 # SHORT_BINUNICODE, SHORT_BINBYTES, SHORT_BINSTRING
          push(bytes_as(byte))
        when 0x8d, 0x8e, 0x96 # BINUNICODE8, BINBYTES8, BYTEARRAY8
          push(bytes_as(u64_small))
        when 0x4a # BININT
          push(s32)
        when 0x4b # BININT1
          push(byte)
        when 0x4d # BININT2
          push(u16)
        when 0x8a # LONG1
          push(long_bytes(byte))
        when 0x8b # LONG4
          push(long_bytes(u32))
        when 0x49 # INT
          v = line
          push(v == "01" ? true : (v == "00" ? false : v.to_i))
        when 0x47 # BINFLOAT
          # An 8-byte IEEE double. Nothing a translated script reads is a
          # float, so it stays raw rather than decoded.
          push(PyObject.new("builtins.float", [bytes_as(8)]))
        when 0x88 # NEWTRUE
          push(true)
        when 0x89 # NEWFALSE
          push(false)
        when 0x4e # NONE
          push(nil)
        when 0x85 # TUPLE1
          push([pop])
        when 0x86 # TUPLE2
          b = pop
          a = pop
          push([a, b])
        when 0x87 # TUPLE3
          c = pop
          b = pop
          a = pop
          push([a, b, c])
        when 0x74, 0x6c, 0x91 # TUPLE, LIST, FROZENSET
          push(pop_to_mark)
        when 0x64 # DICT
          h = {}
          pop_to_mark.each_slice(2) { |k, v| h[k] = v }
          push(h)
        when 0x75 # SETITEMS
          items = pop_to_mark
          h = top
          items.each_slice(2) { |k, v| set_item(h, k, v) }
        when 0x73 # SETITEM
          v = pop
          k = pop
          set_item(top, k, v)
        when 0x61 # APPEND
          v = pop
          append(top, v)
        when 0x65, 0x90 # APPENDS, ADDITEMS
          items = pop_to_mark
          l = top
          items.each { |v| append(l, v) }
        when 0x63 # GLOBAL
          mod = line
          push(PyGlobal.new("#{mod}.#{line}"))
        when 0x93 # STACK_GLOBAL
          name = pop
          mod = pop
          unless mod.is_a?(String) && name.is_a?(String)
            raise Error, "pickle: STACK_GLOBAL on non-strings"
          end
          push(PyGlobal.new("#{mod}.#{name}"))
        when 0x81 # NEWOBJ
          args = pop
          push(instantiate(pop, args))
        when 0x92 # NEWOBJ_EX
          pop # kwargs: no class this reader builds takes any
          args = pop
          push(instantiate(pop, args))
        when 0x52 # REDUCE
          args = pop
          push(reduce(pop, args))
        when 0x62 # BUILD
          state = pop
          build(top, state)
        when 0x2e # STOP
          return top
        else
          raise Error, "pickle: unsupported opcode 0x#{op.to_s(16)}"
        end
      end
      raise Error, "pickle: no STOP"
    end

    private

    def top
      raise Error, "pickle: stack underflow" if @stack.empty?
      @stack.last
    end

    def push(v)
      @stack.push(v)
    end

    def pop
      raise Error, "pickle: stack underflow" if @stack.empty?
      @stack.pop
    end

    def memo_get(key)
      raise Error, "pickle: memo #{key} unset" unless @memo.key?(key)
      @memo[key]
    end

    # Everything above the nearest MARK, popped in order, MARK removed.
    def pop_to_mark
      at = @stack.rindex(MARK)
      raise Error, "pickle: missing MARK" if at.nil?
      items = @stack[(at + 1)..] || []
      @stack = @stack[0...at]
      items
    end

    def set_item(h, k, v)
      if h.is_a?(Hash)
        h[k] = v
      elsif h.is_a?(PyObject)
        h.attrs[k] = v
      else
        raise Error, "pickle: SETITEM on #{h.class}"
      end
    end

    def append(l, v)
      if l.is_a?(Array)
        l.push(v)
      elsif l.is_a?(PyObject)
        l.items.push(v)
      else
        raise Error, "pickle: APPEND on #{l.class}"
      end
    end

    def class_name(cls)
      raise Error, "pickle: instantiating a non-class" unless cls.is_a?(PyGlobal)
      cls.name
    end

    # cls(*args) as data: containers become Ruby ones, the rest PyObject.
    def instantiate(cls, args)
      name = class_name(cls)
      args = [] unless args.is_a?(Array)
      return (args[0].is_a?(Array) ? args[0].dup : []) if LIST_CLASSES.include?(name)
      return {} if DICT_CLASSES.include?(name)
      PyObject.new(name, args)
    end

    # callable(*args) for the callables a pickle names to rebuild objects;
    # copyreg._reconstructor (cls, base, state) is protocol <2's NEWOBJ.
    def reduce(callable, args)
      name = class_name(callable)
      if RECONSTRUCTORS.include?(name) && args.is_a?(Array) && args[0].is_a?(PyGlobal)
        return instantiate(args[0], [])
      end
      instantiate(callable, args)
    end

    # obj.__setstate__(state) as data. A dict state, or the (dict, slots)
    # pair object.__reduce_ex__ and renpy/cslots.pyx write, becomes
    # attributes; any other state is kept whole.
    def build(obj, state)
      return unless obj.is_a?(PyObject)
      if state.is_a?(Hash)
        state.each { |k, v| obj.attrs[k] = v }
      elsif state.is_a?(Array) && state.size == 2 &&
            (state[0].nil? || state[0].is_a?(Hash)) && state[1].is_a?(Hash)
        state.each { |d| d.each { |k, v| obj.attrs[k] = v } unless d.nil? }
      else
        obj.state = state
      end
    end

    def byte
      raise Error, "pickle: truncated" if @i >= @b.size
      v = @b.getbyte(@i)
      @i += 1
      v
    end

    # A newline-terminated argument (GLOBAL, PUT, GET, INT).
    def line
      v = ""
      loop do
        c = byte
        break if c == 0x0a
        v << c.chr
      end
      v
    end

    # Pickle lengths and integers are LITTLE-endian on the wire.
    def u16
      byte | (byte << 8)
    end

    def u32
      u16 | (u16 << 16)
    end

    # A 64-bit length whose high word must be zero: anything larger cannot
    # be in memory anyway, and refusing keeps the value off bignums.
    def u64_small
      lo = u32
      raise Error, "pickle: 64-bit length" unless u32.zero?
      lo
    end

    # Signed without a 32-bit intermediate: the top byte carries the sign,
    # so no value passes 0x7fff_ffff on a 32-bit mrb_int.
    def s32
      lo = byte | (byte << 8) | (byte << 16)
      hi = byte
      hi -= 256 if hi >= 0x80
      (hi << 24) + lo
    end

    # LONG1/LONG4: n bytes of little-endian two's complement. Up to 4 bytes
    # decode without passing 31 bits (a negative is -(~v) - 1 over the
    # inverted bytes); longer ones (a PyCode hashcode can be) stay raw.
    def long_bytes(n)
      raw = bytes_as(n)
      return PyObject.new("builtins.int", [raw]) if n > 4
      return 0 if n == 0
      neg = raw.getbyte(n - 1) >= 0x80
      v = 0
      (n - 1).downto(0) do |k|
        b = raw.getbyte(k)
        b = (~b) & 0xff if neg
        v = (v << 8) | b
      end
      neg ? -v - 1 : v
    end

    def skip(n)
      raise Error, "pickle: truncated" if @i + n > @b.size
      @i += n
    end

    # A length-prefixed byte string, as raw bytes: one byte is one character
    # and every byte survives the trip (text stays UTF-8 bytes).
    def bytes_as(n)
      raise Error, "pickle: truncated" if @i + n > @b.size
      v = @b[@i, n]
      @i += n
      v
    end
  end
end
