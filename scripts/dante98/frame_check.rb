#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks a frame of a scripts/gen/dante98-sample.rb game shows its map and hero.
# Usage: ruby scripts/dante98/frame_check.rb FRAME.png

require 'zlib'

png = File.binread(ARGV.fetch(0))
idat = +''.b
pos = 8
while pos < png.bytesize
  size, type = png[pos, 8].unpack('Na4')
  idat << png[pos + 8, size] if type == 'IDAT'
  pos += size + 12
end
rows = Zlib::Inflate.inflate(idat)
stride = (640 * 3) + 1
abort "not a 640x400 RGB frame (#{rows.bytesize} bytes)" unless rows.bytesize == stride * 400

counts = Hash.new(0)
400.times do |y|
  abort "row #{y}: PNG filter not expected" unless rows.getbyte(y * stride).zero?
  rows[(y * stride) + 1, 640 * 3].unpack('a3' * 640).each { |c| counts[c] += 1 }
end
# the sample's PALETTE 1, 2 (map) and 4 (hero), 4 bits a channel
{ 'dark' => [2, 9, 2, 30_000], 'light' => [3, 12, 3, 30_000], 'hero' => [15, 4, 4, 900] }.each do |name, (r, g, b, least)|
  seen = counts[[r * 17, g * 17, b * 17].pack('C3')]
  abort "#{name}: #{seen} pixels, expected at least #{least}" if seen < least
end
