#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks the save scripts/dante98/play_check.bash made by playing a
# scripts/gen/dante98-sample.rb game through: what the shop, the inn, the
# battle, the herb and the vehicles each left behind. The layouts are
# 3rd/opendt/docs/cleanroom/spec/10 (section 10) and 20 (section 9).
# Usage: ruby scripts/dante98/save_check.rb d1|d2 GAME_DIR

# What dante98-sample.rb's prices, enemy and map come to.
WANT = {
  gold: 100 - 10 - 30 - 20 + 50, # herb, sword, inn, battle
  experience: 7,
  items: [1], # the herb is used, the sword is left
  switch: 1, # set after the battle
  ship: [12, 9], # sailed to the end of its pond
  airship_moved: true,
  vehicle: 0 # back on foot
}.freeze

def d1(dir)
  save = File.binread(File.join(dir, 'SAVEDATA.1'))
  {
    gold: save[0x7B, 4].unpack1('V'),
    experience: save[6, 4].unpack1('V'),
    items: save[0x9D, 50].bytes - [0x80],
    switch: save.getbyte(0x84)[7 - 5],
    ship: save.getbyte(0x103).divmod(20).reverse,
    airship_moved: save.getbyte(0x106).divmod(20).reverse != [17, 9],
    vehicle: save.getbyte(0x10A)
  }
end

def d2(dir)
  save = File.binread(File.join(dir, 'SAVE1.DAT'))
  state = 0x3C0
  {
    gold: save[state + 0x64, 4].unpack1('V'),
    experience: save[8, 4].unpack1('V'),
    items: save[0x668, 0x208].bytes.each_slice(2).reject { |_, count| count.zero? }.map(&:first),
    switch: save.getbyte(0x870 + 5),
    ship: save[state + 0x1D, 2].bytes,
    airship_moved: save[state + 0x24, 2].bytes != [31, 9],
    vehicle: save.getbyte(state + 0x11)
  }
end

kind, dir = ARGV
got = { 'd1' => method(:d1), 'd2' => method(:d2) }.fetch(kind).call(dir)
wrong = WANT.reject { |name, value| got[name] == value }
abort wrong.map { |name, value| "#{name}: #{got[name].inspect}, expected #{value.inspect}" }.join("\n") if wrong.any?
