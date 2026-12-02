# frozen_string_literal: true

# BMP565_TO_PNG: converts a Wio screenshot (the 16-bit BI_BITFIELDS BMP written by the `shot N` scenario line)
# to a PNG for viewing. Either row order is accepted.
#
#   ruby scripts/wio/bmp565_to_png.rb SHOT.bmp SHOT.png
require 'zlib'

def chunk(type, body)
  [body.bytesize].pack('N') + type + body + [Zlib.crc32(type + body)].pack('N')
end

abort 'usage: bmp565_to_png.rb IN.bmp OUT.png' unless ARGV.size == 2
data = File.binread(ARGV[0])
offset = data.byteslice(10, 4).unpack1('V')
width = data.byteslice(18, 4).unpack1('l<')
height = data.byteslice(22, 4).unpack1('l<')
top_down = height.negative?
height = height.abs
row_bytes = width * 2

rows = Array.new(height) do |y|
  line = data.byteslice(offset + y * row_bytes, row_bytes).unpack('v*')
  rgb = line.flat_map do |v|
    [((v >> 11) & 31) * 255 / 31, ((v >> 5) & 63) * 255 / 63, (v & 31) * 255 / 31]
  end
  "\x00".b + rgb.pack('C*')
end
rows.reverse! unless top_down

png = "\x89PNG\r\n\x1a\n".b +
      chunk('IHDR'.b, [width, height, 8, 2, 0, 0, 0].pack('NNCCCCC')) +
      chunk('IDAT'.b, Zlib::Deflate.deflate(rows.join)) +
      chunk('IEND'.b, '')
File.binwrite(ARGV[1], png)
puts "#{width}x#{height} #{top_down ? 'top-down' : 'bottom-up'} -> #{ARGV[1]}"
