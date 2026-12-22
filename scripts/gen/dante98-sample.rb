#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes a minimal RPG Tsukuru Dante98 or Dante98 II game with no content of a
# real one, for scripts/dante98/boot_check.bash: one party member on a
# chequered map. The layouts are 3rd/opendt/docs/cleanroom/spec/10 and 20.
#
# Usage: ruby scripts/gen/dante98-sample.rb d1|d2 DIR

require 'fileutils'

# Palette index => 4-bit R, G, B. MAP_COLORS are the two chips of the map.
PALETTE = Array.new(16) { |i| [i, i, i] }
PALETTE[1] = [2, 9, 2]
PALETTE[2] = [3, 12, 3]
PALETTE[4] = [15, 4, 4]
PALETTE[14] = [0, 0, 0]
PALETTE[15] = [15, 15, 15]
MAP_COLORS = [1, 2].freeze
HERO_COLOR = 4

# A w x h image of one colour, as four bit planes one after another.
def planes(color, width, height)
  (0..3).map { |plane| (color[plane] == 1 ? "\xFF" : "\0").b * (width / 8 * height) }.join
end

def palette = PALETTE.flatten.pack('C*')

# Overwrites bytes of a record.
def put(record, offset, bytes) = record[offset, bytes.bytesize] = bytes.b

def d1_files
  player = "\0".b * 470
  put player, 0, 'HERO'.ljust(16)
  put player, 0x11, [1, 5, 5, 5, 5, 5].pack('C*')
  # start: screen 0, cell (5, 5), gold, no BGM change, one party member
  put player, 0x1C0, [0, 5 * 16 + 5, 100, 0, 0, 0xFF, 0xFF, 0xFF].pack('vCvCC4')
  chips = MAP_COLORS.map { |c| planes(c, 16, 16) }.join.ljust(65_536, "\0")
  # patterns 0 and 1 are chip 0 and 1 four times; every pattern is land
  patterns = [0, 0, 0, 0, 1, 1, 1, 1].pack('v*').ljust(0x800, "\0") + ("\xFF".b * 32) + ("\0" * 32)
  cells = Array.new(12) { |y| Array.new(20) { |x| (x + y) % 2 } }.flatten.pack('C*')
  {
    'PLAYER.DAT' => player,
    'ITEM.DAT' => "\0" * 3328,
    'MAGIC.DAT' => "\0" * 640,
    'ENEMY.DAT' => "\0" * 6400,
    'ENEMYMAP.DAT' => "\0" * 1024,
    'MAPCHIP.DAT' => chips,
    'MAPPATN.DAT' => patterns,
    'MAP00.DAT' => cells * 64,
    'CHR00.DAT' => planes(HERO_COLOR, 32, 32) * 8,
    'PALET.DAT' => palette,
    'PALET2.DAT' => palette
  }
end

# mask (all opaque), then the four planes
def d2_pattern(color) = ("\xFF".b * 128) + planes(color, 32, 32)

def d2_files
  member = "\0".b * 200
  player = (member * 12) + ("\0".b * 0x2A8)
  state = 0x960
  put player, state + 0x05, [5, 5].pack('CC')
  put player, state + 0x27, [0, 0, 0, 0].pack('v4')
  put player, state + 0x5E, [1, 0].pack('CC')
  map = [32, 0, 0, 0, 0, 0, 0, 0].pack('CCvv4C').ljust(0x2C, "\0")
  map += Array.new(32) { |y| Array.new(32) { |x| (x + y) % 2 } }.flatten.pack('C*')
  map += "\xFF".b * 0x960 # no encounter zones
  map += [0, 0].pack('v2') + ("\xFF".b * 500) # version, no events
  {
    'DAT_RPG/PLAYER.DAT' => player,
    'DAT_RPG/GAIJI.DAT' => "\0" * 8224,
    'DAT_RPG/ITEM.DAT' => "\0" * 10_240,
    'DAT_RPG/MAGIC.DAT' => "\0" * 20_480,
    'DAT_RPG/WORD.DAT' => "\0" * 0x792,
    'DAT_RPG/ENEMY.DAT' => "\0" * 26_112,
    'DAT_MAP/MAP000.DAT' => map,
    'ECD_MCP/MCP000.ECD' => palette + MAP_COLORS.map { |c| d2_pattern(c) }.join,
    'ECD_CHR/CHR000.ECD' => palette + (d2_pattern(HERO_COLOR) * 64)
  }
end

kind, dir = ARGV
files = { 'd1' => method(:d1_files), 'd2' => method(:d2_files) }[kind]
abort "usage: #{$PROGRAM_NAME} d1|d2 DIR" unless files && dir
files.call.each do |name, data|
  path = File.join(dir, name)
  FileUtils.mkdir_p File.dirname(path)
  File.binwrite path, data
end
