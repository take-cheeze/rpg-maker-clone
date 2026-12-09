# frozen_string_literal: true

# Derive an *encrypted* copy of an RPG Maker MZ/MV project, the way the editor's deployment does.
#
# Real releases very often ship with "Encrypt Images"/"Encrypt Audio" ticked, and an encrypted project takes a
# different loading route: the engine XHRs the file as an ArrayBuffer, decrypts it in its own JavaScript, wraps the
# plaintext in a `Blob` and hands the object URL to an `Image`. See ADR 0004 M6.3r.
#
# The format is obfuscation, not security:
#
#   * the asset gains a 16-byte header `52 50 47 4D 56 00 00 00 00 03 01 00 00 00 00 00` ("RPGMV" + a version), and
#   * its first 16 bytes are XORed with the 16 bytes of the encryption key (`System.json`'s `encryptionKey`, 32 hex
#     characters). Everything after those 16 bytes is stored as-is.
#
# MZ appends an underscore to the extension (`.png_`, `.ogg_`), MV renames to `.rpgmvp`/`.rpgmvo`/`.rpgmvm`.
#
# This writes a derived copy rather than committing one, which keeps scripts/gen/mz-sample.rb the single source of
# truth for what the bed contains.
#
# Usage: mz-encrypted.rb <src-project> <dst-project> [--mv]
require 'fileutils'
require 'json'

# "RPGMV" + version, then padding, exactly as the editor writes it.
HEADER = [0x52, 0x50, 0x47, 0x4D, 0x56, 0x00, 0x00, 0x00, 0x00, 0x03, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00].pack('C*')

# The key the derived project declares. Any 32 hex characters will do; this is a fixed, recognisable one.
KEY_HEX = 'd41d8cd98f00b204e9800998ecf8427e'

# What gets encrypted, and what the encrypted file is called. Audio takes the same XHR-then-decrypt route.
MZ_EXT = { '.png' => '.png_', '.ogg' => '.ogg_', '.m4a' => '.m4a_' }.freeze
MV_EXT = { '.png' => '.rpgmvp', '.ogg' => '.rpgmvo', '.m4a' => '.rpgmvm' }.freeze

# Header + the first 16 bytes XORed with the key + the rest verbatim.
def encrypt(data, key)
  head = data.byteslice(0, 16).bytes.each_with_index.map { |b, i| b ^ key.getbyte(i) }.pack('C*')
  HEADER + head + (data.byteslice(16..) || ''.b)
end

def main(argv)
  args = argv.reject { |a| a.start_with?('--') }
  abort 'usage: mz-encrypted.rb <src-project> <dst-project> [--mv]' unless args.size == 2
  src, dst = args
  ext_map = argv.include?('--mv') ? MV_EXT : MZ_EXT
  key = [KEY_HEX].pack('H*')

  FileUtils.rm_rf(dst)
  FileUtils.mkdir_p(dst)

  encrypted = 0
  Dir.glob('**/*', File::FNM_DOTMATCH, base: src).sort.each do |rel|
    next if File.basename(rel) == '.'

    src_path = File.join(src, rel)
    out_path = File.join(dst, rel)
    if File.directory?(src_path)
      FileUtils.mkdir_p(out_path)
      next
    end
    ext = File.extname(rel).downcase
    # Only img/ and audio/ are encrypted; data/, js/ and fonts/ are copied through, as the editor does.
    top = rel.split('/').first
    if ext_map.key?(ext) && %w[img audio].include?(top)
      out_path = out_path.delete_suffix(File.extname(rel)) + ext_map[ext]
      File.binwrite(out_path, encrypt(File.binread(src_path), key))
      encrypted += 1
    else
      FileUtils.cp(src_path, out_path, preserve: true)
    end
  end

  # The flags are what make the engine take the decrypt path at all.
  sys_path = File.join(dst, 'data', 'System.json')
  system = JSON.parse(File.read(sys_path, encoding: 'UTF-8'))
  system['hasEncryptedImages'] = true
  system['hasEncryptedAudio'] = true
  system['encryptionKey'] = KEY_HEX
  File.write(sys_path, "#{JSON.generate(system)}\n")

  puts "encrypted #{encrypted} asset(s) into #{dst}"
end

main(ARGV)
