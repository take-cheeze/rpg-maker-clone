# frozen_string_literal: true

# BIN2UF2: wraps a firmware .bin in UF2 blocks for the SAMD51 bootloader (family 0x55114460, base 0x4000, as the
# Wio Terminal's UF2 bootloader expects). Each block carries 256 bytes.
#
#   ruby scripts/wio/bin2uf2.rb FIRMWARE.bin OUT.uf2
abort 'usage: bin2uf2.rb IN.bin OUT.uf2' unless ARGV.size == 2
BASE = 0x4000
FAMILY = 0x55_11_44_60
data = File.binread(ARGV[0])
count = (data.bytesize + 255) / 256
out = +''.b
count.times do |i|
  chunk = data.byteslice(i * 256, 256).to_s.ljust(256, "\x00".b)
  out << [0x0A324655, 0x9E5D5157, 0x2000, BASE + i * 256, 256, i, count, FAMILY].pack('V8')
  out << chunk.ljust(476, "\x00".b) << [0x0AB16F30].pack('V')
end
File.binwrite(ARGV[1], out)
puts "#{count} blocks -> #{ARGV[1]}"
