# encoding: UTF-8
# frozen_string_literal: false

# scripts/xp3/xp3_archive.rb
#
# Host-CRuby, dependency-free reader for the COMMON UNENCRYPTED KiriKiri2/KAG
# XP3 archive format, plus a Windows-31J/CP932 (Shift_JIS) -> UTF-8 decode
# helper for entry names and .ks/.tjs scenario bytes.
#
# Scope / hard residual:
#   * Reads the well-known "XP3\r\n" header, the absolute index-offset pointer,
#     the (possibly zlib-compressed) index, and File/info/segm chunks with
#     zlib-compressed or stored segments. Multi-segment files are concatenated.
#   * Encrypted or obfuscated indices/segments/entries are NOT decrypted and no
#     key is ever guessed. They are reported as a narrow structured error
#     (KrkrXp3::UnsupportedEncryption / KrkrXp3::UnsupportedFlag) so callers and
#     checks can assert the residual instead of seeing a raw exception or a
#     silently wrong result.
#   * Exact reserved-header bytes, some chunk ordering and the real encryption
#     signaling vary across krkr2/krkrz/packer versions. The reader is tolerant
#     (it skips reserved tail bytes and jumps via the index offset rather than
#     hard-coding uncertain constants); byte-for-byte compatibility with real
#     commercial/encrypted games is explicitly residual and is covered by the
#     synthetic round-trip check in scripts/xp3/testbed_check.rb, not by real
#     game data.
#
# Parse-only: no eval / send / const_get / method_missing; chunk ids and flags
# are explicit constants and every dispatch is a literal case/when.

require 'zlib'

module KrkrXp3
  # Leading signature: ASCII "XP3" followed by CRLF (58 50 33 0D 0A).
  MAGIC = "XP3\r\n".b.freeze

  # Bytes 5..7 after the magic are a reserved/signature-tail region (commonly
  # 20 0A 1A). We skip it rather than validate its values: packers/versions
  # vary it, and the index-offset pointer is what actually locates the index.
  SIGNATURE_TAIL_SKIP = 3

  # Index header flag byte (at the index offset).
  INDEX_FLAG_COMPRESSED = 0x01 # index payload is zlib-compressed
  INDEX_FLAG_ENCRYPTED  = 0x80 # index encrypted/obfuscated; no key, no decrypt

  # Info-chunk entry flags (uint32 LE). The high protected bit mirrors the
  # common XP3 encrypted/protected marker convention; the ANSI-name bit is a
  # foundation marker for legacy cp932 entry names (real XP3 normally stores
  # names as UTF-16LE). Exact real-world bit assignments vary and are residual.
  INFO_FLAG_ENCRYPTED = 0x80000000
  INFO_FLAG_ANSI_NAME = 0x00000100

  # Segment flags (uint32 LE).
  SEGM_FLAG_COMPRESSED = 0x00000001 # segment payload is zlib-compressed
  SEGM_FLAG_ENCRYPTED  = 0x80000000 # segment encrypted/obfuscated; unsupported

  # Index chunk FourCC ids, read as little-endian uint32 from their ASCII bytes.
  CHUNK_FILE = 'File'.unpack1('V')
  CHUNK_INFO = 'info'.unpack1('V')
  CHUNK_SEGM = 'segm'.unpack1('V')
  CHUNK_ADLR = 'adlr'.unpack1('V') # adler32 checksum; tolerated, not verified

  REPLACEMENT = "\uFFFD".freeze

  class Error < StandardError; end

  # Malformed/truncated input or bad magic: a clear parse failure, never a
  # silent wrong result.
  class ParseError < Error; end

  # Base for the narrow "this real-game feature is residual" results. Carries
  # structured context so the check/caller can assert exactly what is
  # unsupported instead of matching on message text.
  class Unsupported < Error
    attr_reader :reason, :entry_name, :flag

    def initialize(message, reason: nil, entry_name: nil, flag: nil)
      @reason = reason
      @entry_name = entry_name
      @flag = flag
      super(message)
    end
  end

  # Encryption / obfuscation residual. We never guess keys or claim decryption.
  class UnsupportedEncryption < Unsupported; end

  # A recognized-but-unsupported compression method or flag combination.
  class UnsupportedFlag < Unsupported; end

  # Bounds-checked little-endian byte cursor. Every read goes through +need+,
  # so truncation raises ParseError instead of leaking IndexError/nil.
  class Cursor
    attr_reader :data
    attr_accessor :pos

    def initialize(data, pos = 0)
      @data = data.to_s.b
      @pos = pos
    end

    def eof?
      @pos >= @data.bytesize
    end

    def seek(p)
      @pos = p
    end

    def u8
      need(1)
      v = @data.getbyte(@pos)
      @pos += 1
      v
    end

    def u16le
      need(2)
      v = @data.byteslice(@pos, 2).unpack1('v')
      @pos += 2
      v
    end

    def u32le
      need(4)
      v = @data.byteslice(@pos, 4).unpack1('V')
      @pos += 4
      v
    end

    def u64le
      need(8)
      v = @data.byteslice(@pos, 8).unpack1('Q<')
      @pos += 8
      v
    end

    def read_bytes(n)
      need(n)
      b = @data.byteslice(@pos, n)
      @pos += n
      b
    end

    private

    def need(n)
      if n < 0 || @pos < 0 || @pos + n > @data.bytesize
        raise ParseError,
              "truncated or out-of-range XP3 read: wanted #{n} byte(s) at " \
              "offset #{@pos}, archive size #{@data.bytesize}"
      end
    end
  end

  Segment = Struct.new(:flags, :offset, :packed_size, :unpacked_size,
                       keyword_init: true) do
    def compressed?
      (flags & KrkrXp3::SEGM_FLAG_COMPRESSED) != 0
    end

    def encrypted?
      (flags & KrkrXp3::SEGM_FLAG_ENCRYPTED) != 0
    end
  end

  Entry = Struct.new(:name, :flags, :original_size, :packed_size, :segments,
                     :name_encoding, :encrypted, keyword_init: true) do
    def encrypted?
      encrypted == true || (flags & KrkrXp3::INFO_FLAG_ENCRYPTED) != 0
    end

    def compressed?
      segments.any? { |s| s.compressed? }
    end
  end

  class Archive
    attr_reader :path, :data, :index_offset, :index_flags, :entries

    # Archive.new('game.xp3') reads a file; Archive.new(bytes: blob) parses
    # in-memory bytes (used by the synthetic check).
    def initialize(path = nil, bytes: nil)
      if bytes
        @path = path || '<memory>'
        @data = bytes.to_s.b
      elsif path
        @path = path
        @data = File.binread(path)
      else
        raise ArgumentError, 'KrkrXp3::Archive.new requires a path or bytes:'
      end
      @entries = []
      parse_header!
      parse_index!
    end

    def self.from_bytes(data, source_name: '<memory>')
      new(source_name, bytes: data)
    end

    def names
      @entries.map { |e| e.name }
    end

    def size
      @entries.size
    end

    def find(name)
      wanted = normalize_name(name)
      @entries.find { |e| e.name == name || normalize_name(e.name) == wanted }
    end

    def entry?(name)
      !find(name).nil?
    end

    # Concatenated original (decompressed) bytes of every segment of +name+.
    # Raises UnsupportedEncryption if the entry or any segment is protected.
    def read(name)
      entry = find(name)
      raise ParseError, "XP3 entry not found: #{name.inspect}" unless entry

      read_entry(entry)
    end

    # Yields [name, bytes] for every file in index order.
    def each_file
      raise ArgumentError, 'each_file requires a block' unless block_given?

      @entries.each do |entry|
        yield entry.name, read_entry(entry)
      end
    end

    private

    def parse_header!
      if @data.bytesize < KrkrXp3::MAGIC.bytesize
        raise ParseError,
              "not an XP3 archive: only #{@data.bytesize} byte(s), need at " \
              "least #{KrkrXp3::MAGIC.bytesize} for the XP3\\r\\n signature"
      end

      unless @data.byteslice(0, KrkrXp3::MAGIC.bytesize) == KrkrXp3::MAGIC
        got = @data.byteslice(0, KrkrXp3::MAGIC.bytesize).bytes
                   .map { |b| format('%02X', b) }.join(' ')
        raise ParseError,
              "bad XP3 magic: expected 58 50 33 0D 0A (\"XP3\\r\\n\"), got #{got}"
      end

      r = Cursor.new(@data, KrkrXp3::MAGIC.bytesize)
      # Skip the reserved/signature tail (bytes 5..7) without validating it and
      # read the absolute uint64 index-offset pointer at offset 8. Any further
      # version/reserved header bytes before the index are jumped over via the
      # pointer, so we do not assume an exact total header size.
      r.read_bytes(KrkrXp3::SIGNATURE_TAIL_SKIP)
      @index_offset = r.u64le

      return unless @index_offset > @data.bytesize

      raise ParseError,
            "XP3 index offset #{@index_offset} points past end of archive " \
            "(#{@data.bytesize} bytes)"
    end

    def parse_index!
      r = Cursor.new(@data, @index_offset)
      @index_flags = r.u8

      # Encrypted/obfuscated index: check the protected bit BEFORE trusting the
      # size fields or payload. We never derive a key and never claim to decrypt;
      # this is the explicit, narrow residual for protected/commercial games.
      if (@index_flags & KrkrXp3::INDEX_FLAG_ENCRYPTED) != 0
        raise UnsupportedEncryption.new(
          "XP3 archive index is encrypted or obfuscated " \
          "(index_flags=0x#{@index_flags.to_s(16)}); no key is available and " \
          'decryption is not supported',
          reason: :encrypted_index, flag: @index_flags
        )
      end

      packed_size = r.u64le
      # The header also carries the expected uncompressed index length. We read
      # it to advance the cursor and accept it tolerantly (some packers use 0 or
      # a hint); the inflated payload is itself bounds-checked while parsing.
      @index_unpacked_size = r.u64le
      payload = r.read_bytes(packed_size)

      if (@index_flags & KrkrXp3::INDEX_FLAG_COMPRESSED) != 0
        payload = inflate(payload, where: 'XP3 archive index')
      end

      parse_file_chunks!(payload)
    end

    def parse_file_chunks!(payload)
      r = Cursor.new(payload, 0)
      until r.eof?
        chunk_id = r.u32le
        chunk_size = r.u64le
        chunk_end = r.pos + chunk_size

        if chunk_end > payload.bytesize
          raise ParseError,
                "XP3 index chunk id=0x#{chunk_id.to_s(16)} size=#{chunk_size} " \
                "overruns index payload (#{payload.bytesize} bytes); the index " \
                'may be truncated or obfuscated'
        end

        case chunk_id
        when KrkrXp3::CHUNK_FILE
          @entries << parse_file_chunk(r, chunk_end)
        else
          # Unknown top-level index chunk: tolerate and skip rather than fail;
          # real archives can carry additional top-level records.
          r.seek(chunk_end)
        end
      end
    end

    def parse_file_chunk(r, chunk_end)
      entry = Entry.new(segments: [], encrypted: false, flags: 0, name: nil,
                        original_size: 0, packed_size: 0, name_encoding: nil)

      until r.pos >= chunk_end
        sub_id = r.u32le
        sub_size = r.u64le
        sub_end = r.pos + sub_size

        if sub_end > chunk_end
          raise ParseError,
                "XP3 file sub-chunk id=0x#{sub_id.to_s(16)} size=#{sub_size} " \
                "overruns file entry (end=#{chunk_end})"
        end

        case sub_id
        when KrkrXp3::CHUNK_INFO then parse_info(r, sub_end, entry)
        when KrkrXp3::CHUNK_SEGM then entry.segments << parse_segm(r)
        when KrkrXp3::CHUNK_ADLR then r.seek(sub_end) # checksum; not verified
        else r.seek(sub_end) # unknown sub-chunk (time/crc variants): skip
        end

        # Realign to the sub-chunk end. Handlers read their fixed fields plus
        # name, so this also skips any tolerant padding a packer added.
        r.seek(sub_end)
      end

      if entry.name.nil? || entry.name.empty?
        raise ParseError, 'XP3 File chunk has no info/name entry'
      end

      entry
    end

    def parse_info(r, _sub_end, entry)
      info_flags = r.u32le
      original_size = r.u64le
      packed_size = r.u64le
      name_len = r.u16le
      name_bytes = r.read_bytes(name_len)

      name, encoding = KrkrXp3.decode_entry_name(name_bytes, info_flags)

      entry.flags = info_flags
      entry.original_size = original_size
      entry.packed_size = packed_size
      entry.name = name
      entry.name_encoding = encoding
      # Mark protected entries but keep listing them; read_entry raises the
      # narrow UnsupportedEncryption when their bytes are actually requested.
      entry.encrypted = true if (info_flags & KrkrXp3::INFO_FLAG_ENCRYPTED) != 0
    end

    def parse_segm(r)
      flags = r.u32le
      offset = r.u64le
      packed_size = r.u64le
      unpacked_size = r.u64le

      Segment.new(flags: flags, offset: offset, packed_size: packed_size,
                  unpacked_size: unpacked_size)
    end

    def read_entry(entry)
      if entry.encrypted?
        raise UnsupportedEncryption.new(
          "XP3 entry #{entry.name.inspect} is encrypted or protected; no key " \
          'is available and decryption is not supported',
          reason: :encrypted_entry, entry_name: entry.name, flag: entry.flags
        )
      end

      out = +''.b
      entry.segments.each_with_index do |seg, idx|
        if seg.encrypted?
          raise UnsupportedEncryption.new(
            "XP3 segment #{idx} of #{entry.name.inspect} is encrypted or " \
            "obfuscated (segm_flags=0x#{seg.flags.to_s(16)}); no key is guessed",
            reason: :encrypted_segment, entry_name: entry.name, flag: seg.flags
          )
        end

        if seg.offset > @data.bytesize ||
           seg.packed_size > @data.bytesize - seg.offset
          raise ParseError,
                "XP3 segment #{idx} of #{entry.name.inspect} overruns archive: " \
                "offset=#{seg.offset} packed_size=#{seg.packed_size} " \
                "archive_size=#{@data.bytesize}"
        end

        raw = @data.byteslice(seg.offset, seg.packed_size)

        if seg.compressed?
          raw = inflate(raw, where: "segment #{idx} of #{entry.name}")
        elsif seg.unpacked_size > 0 && raw.bytesize < seg.unpacked_size
          raise ParseError,
                "XP3 segment #{idx} of #{entry.name.inspect} truncated: got " \
                "#{raw.bytesize} bytes, expected #{seg.unpacked_size}"
        end

        out << raw
      end

      out
    end

    # Common XP3 form is a zlib-wrapped stream (RFC1950). A few packers emit raw
    # deflate (RFC1951); try the documented common form first, then raw. A
    # payload that inflates neither way is reported as a narrow unsupported /
    # possibly-obfuscated result rather than leaking a raw Zlib exception.
    def inflate(compressed, where:)
      out = try_inflate(Zlib::MAX_WBITS, compressed) ||
            try_inflate(-Zlib::MAX_WBITS, compressed)

      unless out
        raise UnsupportedEncryption.new(
          "#{where} is marked zlib-compressed but both standard and raw-deflate " \
          'inflate failed; the data may be encrypted, obfuscated, or use an ' \
          'unsupported compression method (no key is guessed)',
          reason: :inflate_failed
        )
      end

      out
    end

    def try_inflate(wbits, compressed)
      z = Zlib::Inflate.new(wbits)
      begin
        out = z.inflate(compressed)
        out << z.finish
        out.b
      rescue Zlib::Error
        nil
      ensure
        z.close rescue nil # rubocop:disable Style/RescueModifier
      end
    end

    def normalize_name(name)
      name.to_s.tr('\\', '/').sub(%r{\A\./}, '')
    end
  end

  # --- cp932 / Shift_JIS decode ---------------------------------------------

  # Decode Japanese Windows-31J/CP932 (a Shift_JIS superset) bytes to UTF-8,
  # replacing invalid/undefined sequences instead of raising. Host CRuby has
  # these encodings natively; the on-target mruby/wasm table-based path is a
  # later residual (data/unicode-mappings + mruby-lcf), not implemented here.
  def self.cp932_to_utf8(str, replacement: KrkrXp3::REPLACEMENT)
    s = str.to_s.dup
    # Retag the raw bytes then transcode; :replace matches the host-check style
    # used by scripts/wolf and the mruby-lcf cp932 path.
    s.force_encoding('Windows-31J')
    s.encode('UTF-8', invalid: :replace, undef: :replace, replace: replacement)
  rescue EncodingError
    # Last resort: never leak an encoding crash; return a scrubbed UTF-8 string.
    str.to_s.dup.force_encoding('UTF-8').scrub(replacement)
  end

  # Decode an info-chunk name field. Real XP3 names are UTF-16LE; legacy/ANSI
  # cp932 names are supported via the INFO_FLAG_ANSI_NAME marker or a tolerant
  # fallback when the bytes are not plausible UTF-16.
  def self.decode_entry_name(raw, info_flags = 0)
    bytes = raw.to_s.b

    if (info_flags & KrkrXp3::INFO_FLAG_ANSI_NAME) != 0
      return [cp932_to_utf8(bytes), :cp932]
    end

    if utf16le_plausible?(bytes)
      begin
        name = bytes.dup.force_encoding('UTF-16LE')
                    .encode('UTF-8', invalid: :replace, undef: :replace,
                                     replace: KrkrXp3::REPLACEMENT)
        return [name, :utf16le]
      rescue EncodingError
        # Fall through to cp932 for legacy/ANSI names.
      end
    end

    [cp932_to_utf8(bytes), :cp932_fallback]
  end

  # Best-effort UTF-16LE validity: even length and no lone surrogates / invalid
  # code units. Deterministic cp932 names use the explicit ANSI flag; this only
  # covers unflagged legacy names and cannot be perfect for cp932 bytes that
  # happen to form valid UTF-16, which is why the flag is preferred.
  def self.utf16le_plausible?(bytes)
    return false if bytes.bytesize.odd?

    test = bytes.dup.force_encoding('UTF-16LE')
    test.valid_encoding?
  end
end
