#!/usr/bin/env ruby
# encoding: UTF-8
# frozen_string_literal: true
#
# Writes scripts/nscr/fixtures/boot, the small NScripter game boot_check.bash
# plays: a Shift_JIS 0.txt, a loose background, and an arc.nsa holding one
# SPB and one LZSS picture so the real binary decodes both. The files are
# committed; run this again only to change the fixture.
#
# Usage: ruby scripts/nscr/gen_fixture.rb

require 'fileutils'

OUT = File.expand_path('fixtures/boot', __dir__)
FileUtils.mkdir_p(OUT)

SCRIPT = <<~NSCR
  ;mode320
  *define
  caption "NScripter 起動テスト"
  numalias count,10
  effect 2,10,100
  defsub greet
  game
  *start
  bg "bg.bmp",1
  ld c,":a;image\\stand.bmp",2
  こんにちは。@NScripterの起動テストです。\\
  mov %count,2+3
  greet "太郎"
  select "はい",*yes,
         "いいえ",*no
  *yes
  ld l,":l;image\\key.bmp",1
  「はい」を選びました。カウントは%countです。\\
  goto *fin
  *no
  「いいえ」を選びました。\\
  *fin
  cl a,2
  おわり。\\
  savegame 1
  inc %200
  if %200<2 loadgame 1
  end
  *greet
  getparam $0
  $0さん、ようこそ。\\
  return
NSCR
File.binwrite(File.join(OUT, '0.txt'), SCRIPT.gsub("\n", "\r\n").encode('Windows-31J'))

# rows: top first, each an Array of [r, g, b]
def bmp(rows)
  w = rows[0].size
  pad = (4 - (w * 3) % 4) % 4
  body = rows.reverse.map { |row| row.map { |r, g, b| [b, g, r].pack('C3') }.join + "\0" * pad }.join
  ['BM', 54 + body.bytesize, 0, 54, 40, w, rows.size, 1, 24, 0, body.bytesize, 0, 0, 0, 0].pack('a2VVVVVVvvVVVVVV') + body
end

def bits_to_bytes(bits)
  [bits].pack('B*')
end

# SPB with every group of four stored raw (code 6).
def spb(rows)
  w = rows[0].size
  h = rows.size
  bits = +''
  [2, 1, 0].each do |channel|
    plane = []
    rows.each_with_index do |row, j|
      values = row.map { |px| px[channel] }
      plane.concat(j.odd? ? values.reverse : values)
    end
    bits << format('%08b', plane[0])
    plane[1..].each_slice(4) do |group|
      bits << '110' << (group + [0, 0, 0]).first(4).map { |v| format('%08b', v) }.join
    end
  end
  [w, h].pack('nn') + bits_to_bytes(bits)
end

# LZSS as literals only.
def lzss(data)
  bits_to_bytes(data.bytes.map { |b| format('1%08b', b) }.join)
end

# entries: [name, type, stored bytes, original size]
def nsa(entries)
  index = +''
  offset = 0
  entries.each do |name, type, stored, original|
    index << name.encode('Windows-31J').b << "\0" << [type, offset, stored.bytesize, original].pack('CNNN')
    offset += stored.bytesize
  end
  [entries.size, 6 + index.bytesize].pack('nN') + index + entries.map { |e| e[2] }.join
end

sky = Array.new(24) { |y| Array.new(32) { |x| [x * 8, 64 + y * 4, 200] } }
File.binwrite(File.join(OUT, 'bg.bmp'), bmp(sky))

# 8x16 figure with its mask (black = opaque) in the right half
figure = Array.new(16) do |y|
  left = Array.new(8) { |x| [220, 120 + y * 8, 40 + x * 16] }
  mask = Array.new(8) { |x| (x - 3.5).abs + (y - 7.5).abs / 2 < 5 ? [0, 0, 0] : [255, 255, 255] }
  left + mask
end
# 8x8 block on a green key colour
keyed = Array.new(8) { |y| Array.new(8) { |x| x.between?(2, 5) && y.between?(2, 5) ? [250, 250, 80] : [0, 255, 0] } }
key_bmp = bmp(keyed)
File.binwrite(File.join(OUT, 'arc.nsa'),
              nsa([['IMAGE\\STAND.BMP', 1, spb(figure), 0],
                   ['IMAGE\\KEY.BMP', 2, lzss(key_bmp), key_bmp.bytesize]]))
puts "wrote #{OUT}"
