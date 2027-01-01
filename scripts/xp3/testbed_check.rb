#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side round-trip check for the dependency-free KiriKiri2 XP3 archive +
# cp932/Shift_JIS decode foundation in scripts/xp3/xp3_archive.rb.
#
# In a Dir.mktmpdir it WRITES minimal synthetic unencrypted XP3 archives with an
# in-check Ruby writer that uses the SAME constants/layout the reader parses
# (magic, index offset, File/info/segm chunks, zlib index + segment), then
# asserts:
#   * XP3\r\n magic validation and a clear ParseError for bad/truncated input,
#   * entry count + names decode to expected UTF-8 (UTF-16LE and cp932 names),
#   * a zlib-compressed segment inflates to the original bytes,
#   * multi-segment (compressed + stored) concatenation,
#   * cp932/Windows-31J .ks scenario bytes decode to UTF-8,
#   * an encrypted/obfuscated index is REPORTED as UnsupportedEncryption with
#     no uncaught crash, no key guessing and no decryption claim.
#
# No real game/proprietary data and no network: every fixture is synthetic.
# Same standalone host-CRuby, error-collecting style as scripts/kag and
# scripts/wolf. Usage: ruby scripts/xp3/testbed_check.rb ; exits 0/1.

require_relative 'xp3_archive'
require 'tmpdir'
require 'fileutils'
require 'zlib'

# In-check XP3 writer. The on-disk layout here mirrors KrkrXp3::Archive's reader
# exactly; chunk ids / flags / magic come from the module constants so the two
# cannot drift. This is a deliberately minimal common-case writer, not a full
# XP3 packer (real krkr2/krkrz reserved/header variance is residual).
module Xp3Fixture
  HEADER_SIZE = 24 # magic(5) + tail(3) + index_offset u64(8) + version u32 + reserved u32

  def self.encode_name(name, encoding)
    case encoding
    when :utf16le
      [name.encode('UTF-16LE').b, 0]
    when :cp932
      [name.encode('Windows-31J').b, KrkrXp3::INFO_FLAG_ANSI_NAME]
    else
      raise ArgumentError, "unknown name encoding #{encoding.inspect}"
    end
  end

  # entries: [{ name:, name_encoding: :utf16le|:cp932,
  #            segments: [{ bytes: String, compressed: bool }] }]
  # index_encrypted: set the index protected flag (reader must report
  # UnsupportedEncryption rather than decrypt).
  def self.build(entries, index_encrypted: false)
    pos = HEADER_SIZE
    stored_blobs = []
    file_descs = []

    entries.each do |entry|
      name_bytes, name_flag = encode_name(entry[:name],
                                          entry.fetch(:name_encoding, :utf16le))
      info_flags = name_flag | (entry[:info_flags] || 0)
      orig_total = 0
      packed_total = 0
      segm_descs = []

      entry[:segments].each do |seg|
        raw = seg[:bytes].to_s.b
        unpacked = raw.bytesize
        if seg[:compressed]
          blob = Zlib.deflate(raw) # standard zlib (RFC1950), the documented form
          flags = KrkrXp3::SEGM_FLAG_COMPRESSED
        else
          blob = raw.dup
          flags = 0
        end

        offset = pos
        stored_blobs << blob
        segm_descs << { flags: flags, offset: offset,
                        packed: blob.bytesize, unpacked: unpacked }
        pos += blob.bytesize
        orig_total += unpacked
        packed_total += blob.bytesize
      end

      file_descs << { info_flags: info_flags, orig: orig_total,
                      packed: packed_total, name_bytes: name_bytes,
                      segms: segm_descs }
    end

    index_offset = pos

    # Index payload: one FILE chunk per entry, each with info + segm chunks.
    payload = +''.b
    file_descs.each do |fd|
      info = +''.b
      info << [fd[:info_flags], fd[:orig], fd[:packed]].pack('V Q< Q<')
      info << [fd[:name_bytes].bytesize].pack('v')
      info << fd[:name_bytes]

      file_data = +''.b
      file_data << [KrkrXp3::CHUNK_INFO, info.bytesize].pack('V Q<')
      file_data << info

      fd[:segms].each do |s|
        segm = [s[:flags], s[:offset], s[:packed], s[:unpacked]]
               .pack('V Q< Q< Q<')
        file_data << [KrkrXp3::CHUNK_SEGM, segm.bytesize].pack('V Q<')
        file_data << segm
      end

      payload << [KrkrXp3::CHUNK_FILE, file_data.bytesize].pack('V Q<')
      payload << file_data
    end

    # Index section: flags byte + packed_size u64 + unpacked_size u64 + payload.
    if index_encrypted
      # Protected/obfuscated index. The reader checks this flag BEFORE the
      # sizes/payload and must raise UnsupportedEncryption; sizes are zero
      # placeholders and the payload is opaque (no real key/ciphertext).
      index_section = [KrkrXp3::INDEX_FLAG_ENCRYPTED, 0, 0].pack('C Q< Q<')
      index_section << payload
    else
      compressed_index = Zlib.deflate(payload)
      index_header = [KrkrXp3::INDEX_FLAG_COMPRESSED,
                      compressed_index.bytesize, payload.bytesize]
                     .pack('C Q< Q<')
      index_section = index_header + compressed_index
    end

    header = +''.b
    header << KrkrXp3::MAGIC
    header << [0x20, 0x0A, 0x1A].pack('C C C') # reserved tail; reader skips, doesn't validate
    header << [index_offset].pack('Q<')
    header << [1, 0].pack('V V') # version=1, reserved=0; jumped over via index_offset
    raise 'XP3 fixture header size drift' unless header.bytesize == HEADER_SIZE

    total_seg = stored_blobs.map { |b| b.bytesize }.sum
    unless index_offset == HEADER_SIZE + total_seg
      raise 'XP3 fixture index offset mismatch'
    end

    archive = header + stored_blobs.join + index_section
    unless archive.byteslice(index_offset, 1) == index_section.byteslice(0, 1)
      raise 'XP3 fixture index pointer mismatch'
    end

    archive
  end
end

errors = []
check = lambda do |label, got, want|
  return if got == want

  errors << label
  warn "  FAIL #{label}"
  warn "    got:  #{got.inspect}"
  warn "    want: #{want.inspect}"
end

# Run a block and return the raised exception (or nil), so an expected error is
# a collected assertion rather than an uncaught crash.
def capture_error
  yield
  nil
rescue StandardError => e
  e
end

Dir.mktmpdir('xp3-check') do |dir|
  # --- synthetic Japanese scenario content (cp932/Shift_JIS) -----------------
  scenario1 = <<~KS
    ; 第一話 サンプルシナリオ
    *start
    [bg storage="room.jpg"]
    「こんにちは、世界！」
    [cm]
  KS
  content1 = scenario1.encode('Windows-31J').b

  scenario2 = "; おまけシナリオ\n*bonus\nおまけのテキスト\n"
  content2 = scenario2.encode('Windows-31J').b

  # Split entry1 after its first newline: segment 1 is zlib-compressed, segment
  # 2 is stored raw, exercising both inflate and multi-segment concatenation.
  nl = content1.index("\n".b)
  split_at = nl ? nl + 1 : content1.bytesize / 2
  part1 = content1.byteslice(0, split_at)
  part2 = content1.byteslice(split_at..-1)

  entries = [
    { name: 'シナリオ/第一話.ks', name_encoding: :utf16le,
      segments: [
        { bytes: part1, compressed: true },
        { bytes: part2, compressed: false }
      ] },
    { name: 'シナリオ/おまけ.ks', name_encoding: :cp932,
      segments: [
        { bytes: content2, compressed: false }
      ] }
  ]

  good_path = File.join(dir, 'good.xp3')
  File.binwrite(good_path, Xp3Fixture.build(entries))

  encrypted_path = File.join(dir, 'encrypted.xp3')
  File.binwrite(encrypted_path, Xp3Fixture.build(entries, index_encrypted: true))

  bad_magic_path = File.join(dir, 'bad_magic.xp3')
  File.binwrite(bad_magic_path, "This is not an XP3 archive file.\n")

  truncated_path = File.join(dir, 'truncated.xp3')
  File.binwrite(truncated_path,
                KrkrXp3::MAGIC + [0x20, 0x0A, 0x1A].pack('C C C'))

  bad_offset_path = File.join(dir, 'bad_offset.xp3')
  File.binwrite(bad_offset_path,
                KrkrXp3::MAGIC + [0x20, 0x0A, 0x1A].pack('C C C') +
                [999_999].pack('Q<'))

  # --- good archive: open + round-trip ---------------------------------------
  archive = nil
  begin
    archive = KrkrXp3::Archive.new(good_path)
  rescue StandardError => e
    errors << "good archive raised #{e.class}: #{e.message}"
    warn "  FAIL good archive open raised #{e.class}: #{e.message}"
    warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
  end

  if archive
    expected_names = ['シナリオ/第一話.ks', 'シナリオ/おまけ.ks']

    check.call('entry count', archive.entries.size, 2)
    check.call('entry names decode to UTF-8 (UTF-16LE + cp932)',
               archive.names, expected_names)

    e1 = archive.entries[0]
    e2 = archive.entries[1]
    check.call('entry1 name encoding', e1.name_encoding, :utf16le)
    check.call('entry2 name encoding', e2.name_encoding, :cp932)
    check.call('entry1 multi-segment count', e1.segments.size, 2)
    check.call('entry1 seg1 is compressed', e1.segments[0].compressed?, true)
    check.call('entry1 seg2 is stored/raw', e1.segments[1].compressed?, false)
    check.call('entry2 segment count', e2.segments.size, 1)

    read1 = archive.read('シナリオ/第一話.ks')
    check.call('read entry1 concatenated bytes == original cp932',
               read1, content1)

    text1 = KrkrXp3.cp932_to_utf8(read1)
    check.call('decoded scenario is UTF-8', text1.encoding, Encoding::UTF_8)
    check.call('decoded scenario keeps label', text1.include?('*start'), true)
    check.call('decoded scenario keeps tag',
               text1.include?('[bg storage="room.jpg"]'), true)
    check.call('decoded scenario has Japanese dialogue',
               text1.include?('こんにちは'), true)

    read2 = archive.read('シナリオ/おまけ.ks')
    check.call('read entry2 raw bytes == original cp932', read2, content2)
    text2 = KrkrXp3.cp932_to_utf8(read2)
    check.call('entry2 cp932 content decodes', text2.include?('おまけ'), true)

    files = []
    archive.each_file { |n, b| files << [n, b] }
    check.call('each_file yields all names',
               files.map { |f| f[0] }, expected_names)
    check.call('each_file entry1 bytes', files[0][1], content1)
    check.call('each_file entry2 bytes', files[1][1], content2)

    missing = capture_error { archive.read('does/not/exist.ks') }
    check.call('missing entry raises ParseError',
               missing.class, KrkrXp3::ParseError)
  end

  # --- cp932 helper directly --------------------------------------------------
  jp = '日本語テスト'
  check.call('cp932 helper round-trip',
             KrkrXp3.cp932_to_utf8(jp.encode('Windows-31J').b), jp)

  replaced = KrkrXp3.cp932_to_utf8("\xFF\xFE\x82".b)
  check.call('cp932 invalid bytes replaced without raise',
             replaced.encoding, Encoding::UTF_8)
  check.call('cp932 replacement char present',
             replaced.include?("\uFFFD"), true)

  # --- bad magic / truncation: clear ParseError, never a silent wrong result --
  bad_magic_err = capture_error { KrkrXp3::Archive.new(bad_magic_path) }
  check.call('bad magic raises ParseError',
             bad_magic_err.class, KrkrXp3::ParseError)

  truncated_err = capture_error { KrkrXp3::Archive.new(truncated_path) }
  check.call('truncated header raises ParseError',
             truncated_err.class, KrkrXp3::ParseError)

  bad_offset_err = capture_error { KrkrXp3::Archive.new(bad_offset_path) }
  check.call('index offset past EOF raises ParseError',
             bad_offset_err.class, KrkrXp3::ParseError)

  # --- encrypted/unsupported index: REPORTED narrowly, no uncaught crash ------
  enc_err = capture_error { KrkrXp3::Archive.new(encrypted_path) }
  check.call('encrypted index raises UnsupportedEncryption',
             enc_err.class, KrkrXp3::UnsupportedEncryption)
  check.call('encrypted error is a narrow Unsupported result',
             enc_err.is_a?(KrkrXp3::Unsupported), true)
  check.call('encrypted error reason is flagged',
             enc_err && enc_err.reason, :encrypted_index)
  check.call('encrypted error carries the flag value',
             enc_err && enc_err.flag, KrkrXp3::INDEX_FLAG_ENCRYPTED)
end

# --- optional real XP3 beds (ARGV dirs/files; no decryption, no network) ----
# Lenient probe: open every .xp3 found under each argument, list entries and
# try to read each entry's bytes. Encrypted/unsupported archives and entries
# are reported (counted) but do not abort the sweep; only unexpected crashes
# become failures. No keys are guessed and no bytes are decrypted.
extra_beds = ARGV.dup
extra_beds << ENV['XP3_BED'] if ENV['XP3_BED'] && !ENV['XP3_BED'].to_s.empty?
extra_archives = 0
extra_entries = 0
extra_read = 0
extra_unsupported = 0
extra_beds.each do |raw|
  dir = File.expand_path(raw)
  unless File.exist?(dir)
    errors << "bed path missing: #{dir}"
    warn "  FAIL bed path missing: #{dir}"
    next
  end
  files = if File.directory?(dir)
            Dir.glob(File.join(dir, '**', '*.xp3')).sort
          else
            [dir]
          end
  if files.empty?
    warn "  skip #{dir}: no .xp3 files"
    next
  end
  puts "== #{dir}"
  files.each do |xp3|
    begin
      archive = KrkrXp3::Archive.new(xp3)
      extra_archives += 1
      archive.entries.each do |entry|
        extra_entries += 1
        begin
          bytes = archive.read_entry(entry)
          extra_read += 1
          # if it looks like a .ks scenario, cp932-decode as a smoke check
          if entry.name.downcase.end_with?('.ks')
            KrkrXp3.cp932_to_utf8(bytes)
          end
        rescue KrkrXp3::Unsupported => e
          extra_unsupported += 1
          warn "  note: #{File.basename(xp3)}:#{entry.name}: #{e.class}: #{e.message}"
        rescue StandardError => e
          extra_unsupported += 1
          errors << "#{xp3}:#{entry.name}: #{e.class}: #{e.message}"
          warn "  FAIL #{xp3}:#{entry.name}: #{e.class}: #{e.message}"
        end
      end
      puts "  ok: #{File.basename(xp3)}: #{archive.entries.size} entries"
    rescue KrkrXp3::Unsupported => e
      extra_unsupported += 1
      warn "  note: #{File.basename(xp3)}: unsupported: #{e.class}: #{e.message}"
    rescue StandardError => e
      errors << "#{xp3}: #{e.class}: #{e.message}"
      warn "  FAIL #{xp3}: #{e.class}: #{e.message}"
    end
  end
end

if errors.empty?
  extra = extra_archives > 0 ? "; real beds: #{extra_archives} xp3, #{extra_entries} entries, #{extra_read} read, #{extra_unsupported} unsupported" : ""
  puts 'ok: XP3 archive + cp932 decode (2 entries; XP3\r\n magic, ' \
       'File/info/segm chunks, zlib index+segment, multi-segment concat, ' \
       'UTF-16LE+cp932 names, cp932 scenario; bad-magic/truncated/encrypted ' \
       "reported#{extra})"
  exit 0
else
  warn "FAIL: #{errors.size} XP3 archive/encoding check(s) failed"
  errors.each { |label| warn "  - #{label}" }
  exit 1
end
