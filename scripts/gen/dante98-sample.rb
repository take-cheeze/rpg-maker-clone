#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes a minimal RPG Tsukuru Dante98 or Dante98 II game with no content of a
# real one, for scripts/dante98: one party member on a chequered map. East of the
# start, on the same row, stand someone to examine, whose event is a shop, an inn
# and a battle, then a ship and an airship. The layouts and event commands are
# 3rd/opendt/docs/cleanroom/spec/10, 11, 20 and 22.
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

# Item 0 is sold by the shop, item 1 is a weapon it sells.
GOLD = 100
HERB_PRICE = 10
SWORD_PRICE = 30
INN_PRICE = 20
DAMAGE = 20 # taken before the inn, which heals it
ENEMY = { hp: 30, exp: 7, gold: 50 }.freeze
EVENT_X = 8
EVENT_SWITCH = 5 # on once the battle is won
# The ship is on a pond under the hero's stop at the event, the airship further
# along the same row: in Dante98 it blocks the way, in Dante98 II the map ends.
VEHICLE_Y = 9
POND = (7..12)
D1_AIRSHIP_X = 17
D2_AIRSHIP_X = 31

def map_cells(width, height, land, water)
  Array.new(height) do |y|
    Array.new(width) { |x| (y == VEHICLE_Y && POND.cover?(x) ? water : land) + ((x + y) % 2) }
  end.flatten.pack('C*')
end

# A command with a sign-and-magnitude argument (spec 10, 9.5).
def d1_signed(code, value) = [code, value.abs | (value.negative? ? 0x8000 : 0)].pack('Cv')

def d1_event(screen, position, commands)
  no_page = [0x80, 0, 200, 10_000, 0x63, 0, 0].pack('CCCvCCC')
  ["\xFF\xFF".b, [screen, position, 0, 0, 0, 0].pack('vCvCCC'), commands,
   ("\xFF\xFF".b + no_page) * 3].join
end

def d1_ivent
  commands = [d1_signed(0x68, -DAMAGE), [0x73, 0, 1, 0x80, 0x80].pack('C*'), d1_signed(0x6E, INN_PRICE),
              [0x79, 0].pack('CC'), d1_signed(0x66, EVENT_SWITCH), 'e9'].join # e9: the event erases itself
  d1_event(0, (5 * 20) + EVENT_X, commands) + ("\xFF".b * 4)
end

def d1_files
  player = "\0".b * 470
  put player, 0, 'HERO'.ljust(16)
  put player, 0x11, [1, 5, 5, 5, 5, 5].pack('C*')
  # start: screen 0, cell (5, 5), gold, no BGM change, one party member
  put player, 0x1C0, [0, (5 * 20) + 5, GOLD, 0, 0, 0xFF, 0xFF, 0xFF].pack('vCvCC4')
  put player, 0x1CA, [0, (VEHICLE_Y * 20) + POND.first, 0, 0, (VEHICLE_Y * 20) + D1_AIRSHIP_X, 0].pack('vCCvCC')
  put player, 0x18, "\x63".b * 32 # magic learnt at level 99
  put player, 0x18 + 20, "\x01"
  items = "\0".b * 3328
  put items, 0, ['HERB', HERB_PRICE, 7, 20, 0].pack('a17vCvC')
  put items, 26, ['SWORD', SWORD_PRICE, 1, 10, 1].pack('a17vCvC')
  magic = "\0".b * 640
  put magic, 20 * 20, ['FIRE', 3, 20].pack('a17Cv')
  enemy = "\0".b * 6400
  put enemy, 0, ['SLIME', 0, ENEMY[:hp], 8, 1, 1, ENEMY[:exp], ENEMY[:gold], 0xFFFF_FFFF, 0x80].pack('a17Cv6VC')
  chips = MAP_COLORS.map { |c| planes(c, 16, 16) }.join.ljust(65_536, "\0")
  # patterns 0 and 1 are chip 0 and 1 four times and land, 2 and 3 the same as water
  patterns = ([0, 0, 0, 0, 1, 1, 1, 1] * 2).pack('v*').ljust(0x800, "\0")
  patterns += "\xCF".b + ("\xFF".b * 31) + ("\0" * 32)
  {
    'PLAYER.DAT' => player,
    'ITEM.DAT' => items,
    'MAGIC.DAT' => magic,
    'ENEMY.DAT' => enemy,
    'ENEMY00.DAT' => planes(HERO_COLOR, 80, 96),
    'ENEMYMAP.DAT' => "\x20" * 1024, # no random encounters
    'IVENT00.DAT' => d1_ivent,
    'MAPCHIP.DAT' => chips,
    'MAPPATN.DAT' => patterns,
    'MAP00.DAT' => map_cells(20, 12, 0, 2) * 64,
    'CHR00.DAT' => planes(HERO_COLOR, 32, 32) * 8,
    'PALET.DAT' => palette,
    'PALET2.DAT' => palette
  }
end

# mask (all opaque), then the four planes
def d2_pattern(color) = ("\xFF".b * 128) + planes(color, 32, 32)

# A command at the top level of an event (spec 22, 2).
def d2_command(code, args = '') = [code, args.bytesize, 0].pack('C3') + args.b

def d2_event(x, y, script)
  page = [0, 0, 0, 0, 0, 0x100, 0, 0, 0, 0, 0].pack('CvCvVvC5')
  empty = "\0".b
  scripts = [script + empty, empty, empty, empty]
  at = 2 + 0x62 + 2
  pages = scripts.each_with_index.map do |s, i|
    offset = at
    at += s.bytesize + 2
    (i.zero? ? page : "\0".b * 17) + [offset].pack('v')
  end
  record = [x, y].pack('CC').ljust(0x16, "\0") + pages.join
  [record, *scripts].map { |s| [s.bytesize].pack('v') + s }.join
end

def d2_script
  [d2_command(0x23, [0x0D, DAMAGE].pack('Cv')),
   d2_command(0x3C), d2_command(0x70, "\0"), d2_command(0x70, "\x01"),
   d2_command(0x3F, [INN_PRICE].pack('v')),
   d2_command(0x43, [0, 0].pack('Cv')),
   d2_command(0x02, [EVENT_SWITCH].pack('v')),
   d2_command(0x0A, "\xFF")].join # the event erases itself
end

def d2_files
  member = "\0".b * 200
  put member, 0, [1, 1].pack('CC')
  put member, 0x10, [50, 50, 10, 10].pack('v4')
  put member, 0x28, "\xFF" * 35 # no equipment, no magic
  put member, 0x2D, "\0"
  put member, 0x50, 'HERO'
  put member, 0x64, [99, 1, 50, 99, 10, 10, 0].pack('C7')
  put member, 0x6B, ([50, 10, 10, 5, 5, 5] + ([10] * 6)).pack('v12')
  put member, 0x83, [1].pack('C').ljust(30, "\x63")
  put member, 0xA1, "\0".ljust(30, "\xFF".b)
  player = (member * 12) + ("\0".b * 0x2A8)
  state = 0x960
  put player, state + 0x05, [5, 5].pack('CC')
  put player, state + 0x1B, [0, POND.first, VEHICLE_Y].pack('vCC')
  put player, state + 0x22, [0, D2_AIRSHIP_X, VEHICLE_Y].pack('vCC')
  put player, state + 0x64, [GOLD].pack('V')
  items = "\0".b * 10_240
  put items, 0, ['HERB', 0, 6, HERB_PRICE, 0, 1, 0xFF, 20].pack('a16CCVC3v')
  put items, 40, ['SWORD', 0, 1, SWORD_PRICE, 0, 0xFFFF, 0, 10].pack('a16CCVCvCv')
  put items, 40 + 0x22, [95].pack('C')
  put items, (255 * 40) + 0x22, [95].pack('C')
  magic = "\0".b * 20_480
  put magic, 0, ['FIRE', 2, 0, 0x80, 0, 0, 20, 0, 0, 0, 100, 3].pack('a17CvC3vC5')
  enemy = "\0".b * 26_112
  put enemy, 0, ['SLIME', 0, ENEMY[:exp], ENEMY[:gold], ENEMY[:hp], 0, 8, 1, 1, 1].pack('a17CV3v5')
  put enemy, 0x2F, [0, 0xFF, 0, 0xFF].pack('CCVC')
  put enemy, 0x36, "\0\0" + ("\x15\0" * 7)
  put enemy, 0x5000, ['SLIME', 0, 0xFF, 0xFF, 0xFF, 0xFF].pack('a17C5')
  put player, state + 0x27, [0, 0, 0, 0].pack('v4')
  put player, state + 0x5E, [1, 0].pack('CC')
  map = [32, 0, 0, 0, 0, 0, 0, 0].pack('CCvv4C').ljust(0x2C, "\0")
  map += map_cells(32, 32, 4, 0) # chips 0 to 3 are the ones a ship sails
  map += "\xFF".b * 0x960 # no encounter zones
  event = d2_event(EVENT_X, 5, d2_script)
  map += [0, event.bytesize, 2].pack('v3') + ("\xFF".b * 498) + event # version, one event
  {
    'DAT_RPG/PLAYER.DAT' => player,
    'DAT_RPG/GAIJI.DAT' => "\0" * 8224,
    'DAT_RPG/ITEM.DAT' => items,
    'DAT_RPG/MAGIC.DAT' => magic,
    'DAT_RPG/WORD.DAT' => "\0" * 0x792,
    'DAT_RPG/ENEMY.DAT' => enemy,
    'EGD_ENS/ENS000.EGD' => palette + "\0\0" + ("\xFF".b * 960) + planes(HERO_COLOR, 80, 96),
    'DAT_MAP/MAP000.DAT' => map,
    'ECD_MCP/MCP000.ECD' => palette + (MAP_COLORS.map { |c| d2_pattern(c) }.join * 3),
    'ECD_CHR/CHR000.ECD' => palette + (d2_pattern(HERO_COLOR) * 64)
  }
end

def write_files(files, dir)
  files.each do |name, data|
    path = File.join(dir, name)
    FileUtils.mkdir_p File.dirname(path)
    File.binwrite path, data
  end
end

if $PROGRAM_NAME == __FILE__
  kind, dir = ARGV
  files = { 'd1' => method(:d1_files), 'd2' => method(:d2_files) }[kind]
  abort "usage: #{$PROGRAM_NAME} d1|d2 DIR" unless files && dir
  write_files files.call, dir
end
