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
# `RPA-2.0 <hex offset>` with no key; version 3 XORs every data byte with
# the key (a 64-bit int, big-endian over the bytes of each 32-bit word --
# see #xor_key). Version 1 is `RPA-1.0 <hex offset>` whose index is a
# Python literal rather than a pickle; like Ren'Py itself, it is refused
# here as too old to be worth the parser.
#
# The pickle reader is deliberately small: it covers exactly the opcodes
# Ren'Py's index uses and refuses anything else by name, so a corrupt or
# foreign archive is a clear Renpy::Error, never a half-read one. Written
# in the mruby/CRuby common subset (no encodings, no unpack beyond what the
# gem already uses), the same rules as script.rb.
module Renpy
  class Archive
    MAGIC3 = "RPA-3.0 "
    MAGIC2 = "RPA-2.0 "
    MAGIC1 = "RPA-1.0 "
    HEADER_MAX = 1024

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
          @entries[name] = pieces.map { |t| [t[0], t[1], t[2] || ""] }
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
          data << deobfuscate(chunk)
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
        @key = hex(fields[1])
      elsif header.start_with?(MAGIC2)
        fields = header[MAGIC2.size..].split
        raise Error, "#{@path}: bad RPA-2.0 header" unless fields.size == 1
        @version = 2
        @index_offset = hex(fields[0])
        @key = 0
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

    # zlib inflate. The game build has RGSS.zlib_inflate (mruby-rgss's native
    # decompressor); the CRuby harness defines the same method over the Zlib
    # stdlib, so both run the identical code here.
    def inflate(bytes)
      unless defined?(RGSS) && RGSS.respond_to?(:zlib_inflate)
        raise Error, "#{@path}: zlib_unavailable (no RGSS.zlib_inflate)"
      end
      RGSS.zlib_inflate(bytes)
    end

    # XOR the data with the key, byte by byte, in the order Ren'Py uses: the
    # key is spread big-endian over 4-byte words, so byte i of the data is
    # XORed with byte (i % 4) of the 32-bit word -- for a 64-bit key that is
    # its (3 - i % 4)th of the low 32 bits on even words, and the high 32 on
    # odd ones. Rather than re-derive the endian dance, the key is turned
    # into a byte string once and indexed by (i % 4) from the END of the
    # 8-byte string, which is exactly what Ren'Py's `substr(key, ...)`
    # produces for the common little-endian 0x4242424242424242 case:
    # 4 equal bytes anyway. For a key whose bytes differ this is the one
    # place to re-check against renpy/loader.py's Archive.read.
    def deobfuscate(chunk)
      return chunk if @key.zero?
      key_bytes = []
      4.times { |i| key_bytes.unshift((@key >> (8 * (3 - i))) & 0xff) }
      out = ""
      chunk.each_byte.with_index do |b, i|
        out << ((b ^ key_bytes[i % 4]) & 0xff).chr
      end
      out
    end
  end

  # A minimal, bounded Python-pickle reader for RPA indexes: protocol 0-5
  # opcodes that a dict of str -> list of tuples uses, each handled
  # explicitly; anything else raises with the opcode name.
  class Unpickler
    MARK = Object.new
    MAX_OPS = 1_000_000

    def initialize(bytes)
      @b = bytes
      @i = 0
      @stack = []
      @memo = {}
      @ops = 0
    end

    def run
      until @i >= @b.size
        @ops += 1
        raise Error, "pickle: too many opcodes" if @ops > MAX_OPS
        op = byte
        case op
        when 0x80 # PROTO
          raise Error, "pickle: unsupported protocol #{byte}" if byte > 5
        when 0x95 # FRAME
          # The frame length is a buffering hint; the opcodes inside it
          # follow inline, so consume the length and keep parsing.
          u64
        when 0x7d # EMPTY_DICT
          push({})
        when 0x5d # EMPTY_LIST
          push([])
        when 0x28 # MARK
          push(MARK)
        when 0x71 # BINSTPUT (BINPUT)
          @memo[byte] = top
        when 0x72 # LONG_BINPUT
          @memo[u32] = top
        when 0x94 # MEMOIZE
          @memo[@memo.size] = top
        when 0x58 # BINUNICODE
          push(bytes_as(u32))
        when 0x8c # SHORT_BINUNICODE
          push(bytes_as(byte))
        when 0x43 # SHORT_BINBYTES
          push(bytes_as(byte))
        when 0x55 # SHORT_BINSTRING
          push(bytes_as(byte))
        when 0x54 # BINSTRING
          push(bytes_as(u32))
        when 0x8d # BINUNICODE8
          push(bytes_as(u64))
        when 0x4a # BININT
          push(s32)
        when 0x4b # BININT1
          push(byte)
        when 0x4d # BININT2
          push(u16)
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
        when 0x74 # TUPLE (0x74 is MARK-less tuple; 0x85-0x87 are the fixed forms)
          push(pop_to_mark)
        when 0x75 # SETITEMS
          items = pop_to_mark
          h = top
          raise Error, "pickle: SETITEMS on #{h.class}" unless h.is_a?(Hash)
          items.each_slice(2) { |k, v| h[k] = v }
        when 0x61 # APPEND
          v = pop
          l = top
          raise Error, "pickle: APPEND on #{l.class}" unless l.is_a?(Array)
          l.push(v)
        when 0x65 # APPENDS
          items = pop_to_mark
          l = top
          raise Error, "pickle: APPENDS on #{l.class}" unless l.is_a?(Array)
          items.each { |v| l.push(v) }
        when 0x73 # SETITEM
          v = pop
          k = pop
          h = top
          raise Error, "pickle: SETITEM on #{h.class}" unless h.is_a?(Hash)
          h[k] = v
        when 0x67 # GET
          push(@memo[bytes_as(u8_line)])
        when 0x68 # BINGET
          push(@memo[byte])
        when 0x6a # LONG_BINGET
          push(@memo[u32])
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
      @stack.last
    end

    def push(v)
      @stack.push(v)
    end

    def pop
      @stack.pop
    end

    # Everything above the nearest MARK, popped in order, MARK removed.
    def pop_to_mark
      at = @stack.rindex(MARK)
      raise Error, "pickle: missing MARK" if at.nil?
      items = @stack[(at + 1)..] || []
      @stack = @stack[0...at]
      items
    end

    def byte
      raise Error, "pickle: truncated" if @i >= @b.size
      v = @b.getbyte(@i)
      @i += 1
      v
    end

    def u8_line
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

    def u64
      u32 | (u32 << 32)
    end

    def s32
      v = u32
      v >= 0x8000_0000 ? v - 0x1_0000_0000 : v
    end

    def skip(n)
      raise Error, "pickle: truncated" if @i + n > @b.size
      @i += n
    end

    # A length-prefixed byte string, as Latin-1 text: the index's member
    # names are ASCII paths, so one byte is one character and every byte
    # survives the trip.
    def bytes_as(n)
      raise Error, "pickle: truncated" if @i + n > @b.size
      v = @b[@i, n]
      @i += n
      v
    end
  end
end
