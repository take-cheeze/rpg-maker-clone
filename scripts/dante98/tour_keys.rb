#!/usr/bin/env ruby
# frozen_string_literal: true

# Prints the --dante98_keys that play a scripts/gen/dante98-tour.rb game from
# its title to its end. The engine seeds its random numbers, so the same keys
# always meet the same battles; a change to a game shifts what follows it.
# Usage: ruby scripts/dante98/tour_keys.rb d1|d2

# A run of keys: a small letter is a key and a short wait, a capital the same
# with a wait for a message or an effect.
def press(keys)
  keys.delete(' ').each_char.map { |key| key == key.upcase ? "#{key.downcase} 150" : "#{key} 24" }.join(' ')
end

# Which target a Dante98 spell asks for: 1 one of the party, 2 an enemy, else none.
D1_TARGETS = '11100011222222111222222444222444'

def d1_cast(magic)
  list = [*['r 24'] * (magic / 4), *['d 24'] * (magic % 4)]
  ['d 24 z 24', *list, 'z 40', *('z 24' if '12'.include?(D1_TARGETS[magic]))]
end

def d1_fight
  whole_round = 'zq*1100 24' # q skips the key waits of a battle's messages
  item = ->(keys) { press("ddz#{keys}") }
  [
    *%w[rddzz dzz rz uuzz].map(&item), whole_round,
    *%w[uuzz dzz ddz llz].map(&item), whole_round,
    press('zz x zx zz dzx zz zz zz'), whole_round, # attacks, with every way back
    (0..31).each_slice(4).map { |spells| [spells.map { |magic| d1_cast(magic) }, whole_round] }
  ]
end

def d1_keys
  auto_round = 'u 24 z 24 zq*30 q*700 24'
  walk = 'r*150 24 l*150 24 r*150 100'
  warp_back = "#{press('x zzz')} 300"
  [
    '60 z 60 z 400', ['z 100'] * 4, 'z 100 d 24 z 900 z 100 z 100', # talk
    press('Zd zzx dZ rrll Z ZdZ Z ZZdz xx'), '150', # shop
    press('ZZ'), 'z 700 d 24 z 200 300', # inns
    d1_fight, [auto_round] * 36,
    press('xZ uzzZZ dddddddzzZZ rdzzZZ dzzZZ dzzZ ddzzZ luuzdzuzZ zzZ zdzz xd'), # items
    press('zzzZZ zdddzZ zddddddzzZ zdddddddzdzZ zrzZ zllxx d'), # magic
    press('zzzz uzz ddzz dzz dzz dz uuuuzz x dzzz ddzz xxx d'), # equipment
    press('zz dzdzuzxzdzdzdz'), # status, order
    press('dzzZ dzz'), '300 x 60 u 24 zc*30 24 u 24 z 100', press('Zx'), '60', # save, load, switches
    press('dz r zz'), '300', # the warp item
    walk, press('dddz'), 'zq*30 q*200 24', warp_back, # an encounter fled
    walk, [auto_round] * 3, ['z 150'] * 4, warp_back, # and one won
    'l*60 24 z 100 300 z 300 d 24 z 60 z 300' # the door, the ending, load
  ]
end

def d2_keys
  mash = 'z 9 z 9 d 9 z 9 d 9 z 9 z 9 r 9 z 9 d 9 d 9 z 9 z 9 d 9 z 9 x 9 d 9 z 9 z 9'
  [
    '60 z 60 z 1500 z 60 z 400 z 100 z 100 u 60 z 60 d 30 z 60 z 60 d 30 z 60 x 60', # talk
    'z 60 z 60 z 60 d 30 z 60 z 60 x 60 x 60 z 60 z 60 x 60 z 60 z 60 z 60 x 60 d 20 z 60 z 60 z 60', # shops
    [mash] * 50, ['z 30'] * 160, # battles, then what is left of the events
    press('xzzzZZ zdddzzZZ zdzZZ zdrzzZZ zdzZZ'), # items
    press('xzrrdzZ'), '200', press('Z'), '200', press('zzdz zzddzuz x'),
    press('dzzdzZZ zzdzZ'), '200', press('Z zzrzZZ zzuzZZ'), # magic
    press('xddzz zduzdzdzdzddzz xz zuzxx'), # equipment
    press('dzdzzuzxddzdzz'), # order
    press('dzddz zrdluz xdddddz qqprlduxdzzx'), # switches and variables
    press('zzZ zdzZ'), # save, load
    press('xzruzz z'), '200', ['l*60 z 40 z 40 z 40'] * 12, # the warp item, the wilds
    ['d*60 d 20 d 20 z 60 z 40'] * 8, ['z 40'] * 40,
    press('xzrrzZ'), '200', # the escape item
    'u*140 l*140 20 z 90 d 30 z 30 z 200' # the title, load
  ]
end

puts({ 'd1' => method(:d1_keys), 'd2' => method(:d2_keys) }.fetch(ARGV.fetch(0)).call.flatten.join(' '))
