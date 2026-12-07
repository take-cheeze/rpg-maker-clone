#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes a synthetic RPG Maker 2000 game that can be walked: a title, a one-hero party, and one 20x15 map of grass
# inside a wall. Small enough for a board whose flash holds the game next to the engine (app/sl6806). Every image is
# drawn here; nothing comes from a real game.
#
#   ruby scripts/gen/walk-game.rb OUT_DIR

require 'stringio'
require 'zlib'
require 'fileutils'

# The LCF writer is loaded as scripts/gen/wio-sd-game.rb loads it (ASCII-only strings here).
module LCF
  def cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J').encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
  end

  def utf8_to_cp932(s)
    s.encode('Windows-31J', invalid: :replace, undef: :replace, replace: '?').b
  end
  module_function :cp932_to_utf8, :utf8_to_cp932

  def self.max_level = 50
end

mrblib = File.expand_path('../../mruby-lcf/mrblib', __dir__)
load File.join(mrblib, 'lcf.rb')
require_relative '../lcf/native_stand_ins'
%w[schema lcf_file save_typed save_typed_accessors].each { |f| load File.join(mrblib, "#{f}.rb") }

out = ARGV[0] or abort 'usage: walk-game.rb OUT_DIR'
%w[Title System ChipSet CharSet].each { |d| FileUtils.mkdir_p(File.join(out, d)) }

MAP_W = 20
MAP_H = 15
# Lower-layer tiles 5000.. sit in the chipset from cell (12, 8); upper-layer tiles 10000.. from cell (24, 0).
GRASS = 5000
WALL = 5001
EMPTY_UPPER = 10_000
# Passability bits: down, left, right, up. The lower table's ordinary tiles start at index 18.
PASS_ALL = 0x0F

db = LCF::Database.new
schema = LCF::Schema::DATABASE[:elements]

hero = LCF::Array1D.new('', schema[11])
hero[1] = 'Hero'
hero[3] = 'hero'
hero[4] = 0
hero[7] = 1
heroes = LCF::Array2D.new('', schema[11])
heroes[1] = hero
db[11] = heroes

chip = LCF::Array1D.new('', schema[20])
chip[1] = 'Field'
chip[2] = 'field'
lower = Array.new(162, PASS_ALL)
lower[18 + (WALL - GRASS)] = 0
chip[4] = lower
chip[5] = Array.new(144, PASS_ALL)
chips = LCF::Array2D.new('', schema[20])
chips[1] = chip
db[20] = chips

terms = LCF::Array1D.new('', schema[21])
terms[:new_game] = 'New Game'
terms[:continue] = 'Continue'
terms[:shutdown] = 'Shutdown'
db[21] = terms

sys = LCF::Array1D.new('', schema[22])
sys[:title] = 'walk'
sys[:system_graphic] = 'walk'
sys[:party_size] = 1
sys[:party] = [1]
db[22] = sys
File.binwrite(File.join(out, 'RPG_RT.ldb'), db.to_lcf)

map = LCF::MapUnit.new
map[1] = 1
map[2] = MAP_W
map[3] = MAP_H
map[71] = Array.new(MAP_W * MAP_H) do |i|
  x = i % MAP_W
  y = i / MAP_W
  x.zero? || y.zero? || x == MAP_W - 1 || y == MAP_H - 1 ? WALL : GRASS
end
map[72] = Array.new(MAP_W * MAP_H, EMPTY_UPPER)
File.binwrite(File.join(out, 'Map0001.lmu'), map.to_lcf)

# Header, an empty property table and tree, then the start position (scripts/gen/wio-sd-game.rb builds it alike).
start = LCF::Array1D.new('', { elements: {
                             1 => { name: :initial_map_id, type: :int },
                             2 => { name: :initial_x, type: :int },
                             3 => { name: :initial_y, type: :int },
                           } })
start[1] = 1
start[2] = MAP_W / 2
start[3] = MAP_H / 2
File.binwrite(File.join(out, 'RPG_RT.lmt'),
              LCF.write_ber(10) + 'LcfMapTree' + LCF.write_ber(0) * 3 + start.to_lcf(false))

def png_chunk(type, data)
  [data.bytesize, type, data, Zlib.crc32(type + data)].pack('NA4A*N')
end

# An 8-bit palette PNG of +w+ x +h+ whose pixel (x, y) is palette index yield(x, y); index 0 is the colour key.
def palette_png(path, w, h, palette)
  raw = +''.b
  h.times do |y|
    raw << "\0"
    w.times { |x| raw << yield(x, y) }
  end
  File.binwrite(path, "\x89PNG\r\n\x1A\n".b + png_chunk('IHDR', [w, h, 8, 3, 0, 0, 0].pack('NNC5')) +
                      png_chunk('PLTE', palette.flatten.pack('C*')) + png_chunk('IDAT', Zlib::Deflate.deflate(raw)) +
                      png_chunk('IEND', ''))
end

colours = [[255, 0, 255], [0, 128, 128], [255, 255, 255], [32, 32, 160], [200, 160, 40],
           [40, 150, 60], [60, 120, 50], [120, 80, 40], [90, 60, 30], [220, 60, 60], [250, 220, 180]]
palette_png(File.join(out, 'Title', 'walk.png'), 320, 240, colours) do |x, y|
  if x < 2 || y < 2 || x >= 318 || y >= 238 then 2
  elsif y.between?(100, 139) then 4
  else 1
  end
end
palette_png(File.join(out, 'System', 'walk.png'), 160, 80, colours) do |x, y|
  if x < 32 && y < 32 then 3
  elsif x < 64 then ((x + y) % 8).zero? ? 2 : 0
  else (x / 16 + y / 16) % 4 + 1
  end
end
# Chipset: speckled grass everywhere on the lower side, a brick wall in WALL's cell, the upper side transparent.
wall_cell = [12 + (WALL - GRASS), 8]
palette_png(File.join(out, 'ChipSet', 'field.png'), 480, 256, colours) do |x, y|
  if x >= 384 then 0
  elsif [x / 16, y / 16] == wall_cell then (y % 8).zero? || ((x + (y / 8 * 4)) % 8).zero? ? 8 : 7
  else ((x * 7 + y * 13) % 11).zero? ? 6 : 5
  end
end
# CharSet: character 0 of the 288x256 sheet, 24x32 frames; rows face up, right, down, left. A body, a head, and eyes
# on the side the hero faces.
palette_png(File.join(out, 'CharSet', 'hero.png'), 288, 256, colours) do |x, y|
  next 0 if x >= 72 || y >= 128

  fx = x % 24
  fy = y % 32
  dir = y / 32
  step = (x / 24) == 1 ? 0 : 1
  if fy.between?(6, 15) && fx.between?(7, 16)
    eye_y = 10
    eyes = case dir
           when 0 then []
           when 1 then [14]
           when 2 then [9, 14]
           else [9]
           end
    fy == eye_y && eyes.include?(fx) ? 3 : 10
  elsif fy.between?(16, 27) && fx.between?(6, 17) then 9
  elsif fy.between?(28, 31) && (fx.between?(7, 10) || fx.between?(13, 16)) && (fy < 31 || step.zero?) then 3
  else 0
  end
end

puts "wrote #{out}"
