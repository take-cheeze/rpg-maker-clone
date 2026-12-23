# frozen_string_literal: true

# The Dante98 half of dante98-tour.rb. The layouts, event commands and their
# numbers are 3rd/opendt/docs/cleanroom/spec/10 and 11. Commands cannot test
# anything here, so the tour is a chain of events, each started by the switch
# the one before it turns on, and events whose page has a condition witness what
# the commands left behind.

D1_FIRST_CHECK = 100
D1_ITEMS = ['HERB', 'SWORD', 'ARMOR', 'SHIELD', 'HELMET', 'RING', 'KEY', 'POTION', 'ETHER', 'ANTIDOTE', 'BALM',
            'WAND', 'WING', 'RELIC', 'STAFF'].freeze
# price, kind, value, who can wear it
D1_ITEM_DATA = [[10, 7, 20, 0], [30, 1, 10, 15], [30, 2, 9, 15], [30, 3, 5, 15], [30, 4, 3, 15], [30, 5, 9, 15],
                [1, 6, 0, 0], [10, 7, 50, 0], [10, 8, 30, 0], [10, 9, 4, 0], [10, 10, 4, 0], [10, 11, 20, 0],
                [10, 11, 5, 0], [0, 0, 0, 0], [10, 11, 3, 0]].freeze
def d1_item(name) = D1_ITEMS.index(name)

D1_NO_PAGE = { item: 0x80, members: 0, switch: 200, gold: 10_000, gfx: 0x63, move: 0, trigger: 0, script: ''.b }.freeze
AUTO = 2

# Collects the events of one screen and the chain of the tour.
class D1Tour
  attr_reader :events, :checks

  def initialize
    @events = []
    @checks = []
    @step = 0
  end

  def self.event(screen, x, y, page, *others)
    first = D1_NO_PAGE.merge(page)
    pages = (others + ([{}] * 3)).first(3).map { |other| D1_NO_PAGE.merge(other) }
    head = [screen, (y * 20) + x, 0, first[:gfx], first[:move], first[:trigger]].pack('vCvCCC')
    ["\xFF\xFF".b, head, first[:script],
     *pages.flat_map do |other|
       ["\xFF\xFF".b, other.values_at(:item, :members, :switch, :gold, :gfx, :move, :trigger).pack('CCCvCCC'),
        other[:script]]
     end].join
  end

  # The next event of the chain, over once it has turned the next switch on.
  def step
    from = @step
    @step += 1
    run = { trigger: AUTO, script: "#{yield}#{on(@step)}".b }
    pages = from.zero? ? [run] : [{}, run.merge(switch: from)]
    @events << D1Tour.event(0, from, 0, *pages, { switch: @step })
  end

  # Turns a check's switch on, now or, given a condition, from an event that
  # only runs while it holds.
  def check(label, condition = nil)
    number = D1_FIRST_CHECK + @checks.size
    @checks << label
    return on(number) unless condition

    @events << D1Tour.event(0, 19 - (@checks.size % 8), 0, {}, { trigger: AUTO, script: on(number) }.merge(condition),
                            { switch: number })
    ''.b
  end

  def on(number) = d1_signed(0x66, number)
  def done_switch = @step
end

def d1_text(text)
  body = text.encode('Shift_JIS').b
  [0x2A, body.bytesize].pack('CC') + body
end

def d1_talk(tour)
  tour.step do
    [d1_text('HELLO;#あいう、漢字。@NEXT PAGE_'), d1_text('ながいぶんしょう、' * 9),
     [0x62, 1].pack('CC'), [0x62, 101].pack('CC')].join
  end
  # Yes first, then no. The branch taken runs to the end of the page.
  [['yes', 'never: no after yes'], ['never: yes after no', 'no']].each do |yes, no|
    tour.step { "?#{tour.check(yes)}#{tour.on(tour.done_switch)}:#{tour.check(no)}" }
  end
end

def d1_values(tour)
  tour.step do
    colours = (1..6).map { |n| "e#{n}" }.join
    ["e0#{colours}e7e8", d1_signed(0x67, 5000), d1_signed(0x67, -300), d1_signed(0x69, d1_item('RELIC')),
     d1_signed(0x69, d1_item('ANTIDOTE')), d1_signed(0x69, -d1_item('ANTIDOTE'))].join
  end
  tour.check('item gained', { item: d1_item('RELIC') })
  tour.check('gold', { gold: 4800 })
  tour.step do
    [d1_signed(0x63, 1), d1_signed(0x63, 2), d1_signed(0x63, 3), d1_signed(0x63, -1), d1_signed(0x63, 1),
     d1_signed(0x78, 3000), d1_signed(0x68, -9), d1_signed(0x68, 5), d1_signed(0x6D, -20),
     d1_signed(0x6D, 9)].join
  end
  tour.check('party of four', { members: 0b1111 })
end

def d1_moves(tour)
  tour.step do
    [*(0..7).map { |n| "w#{n}" }, *(0..7).map { |n| "v#{n}" }, [0x74, 1, (6 * 20) + 6].pack('CvC'),
     [0x6A, 1, (5 * 20) + 5].pack('CvC'), 'w5', [0x6A, 8, (5 * 20) + 5].pack('CvC'),
     [0x6A, 0, (5 * 20) + 5].pack('CvC')].join
  end
  # Off the right edge and back.
  tour.step do
    [[0x6A, 0, (5 * 20) + 19].pack('CvC'), 'w5w7', [0x6A, 0, (5 * 20) + 5].pack('CvC')].join
  end
end

def d1_trade(tour)
  tour.step do
    [[0x73, d1_item('SWORD'), d1_item('ARMOR'), d1_item('KEY'), 0x80].pack('C*'),
     d1_signed(0x6E, 9999), d1_signed(0x6E, INN_PRICE), d1_signed(0x6E, INN_PRICE)].join
  end
  tour.step do
    [d1_signed(0x6E, 0),
     *D1_ITEMS.each_index.flat_map { |item| [d1_signed(0x69, item)] * 5 }].join
  end
  tour.check('items to use', { item: d1_item('STAFF') })
end

D1_GROUPS = 6

def d1_battles(tour)
  (1...D1_GROUPS).each { |group| tour.step { [0x79, group].pack('CC') + tour.check("battle #{group} won") } }
  tour.step { "#{d1_signed(0x6E, 0)}dp#{tour.check('the end of the tour')}" }
end

def d1_actions(*numbers) = [numbers.sum { |n| 1 << (39 - n) }].pack('Q>')[3..]

def d1_tour_enemies
  spell = ->(*magic) { magic.map { |m| m + 8 } }
  groups = [
    [[0, 30, 0x80, [0]]],
    [[0, 400, 0, [1, 7]], [0, 400, 0, [7]], [0, 400, 0, [2, 7]], [0, 400, 0x10, [7]]], # stands still for a spell each
    [[0, 110, 0x10, [0, 1, 2]], [0, 110, 0x02, [4, 6, 7]], [0, 110, 0, [3, 0]], [0, 110, 0, [5, 1]]],
    [[0, 110, 0x80, spell.call(0, 1, 2, 3)], [0, 110, 0x40, spell.call(4, 6, 7)], [0, 110, 0x20, spell.call(8, 9, 10)],
     [0, 110, 0x01, spell.call(5) + [0]]],
    [[0, 110, 0x20, spell.call(11, 12, 13)], [0, 110, 0x10, spell.call(14, 15, 16)],
     [0, 110, 0x40, spell.call(17, 18, 19)],
     [0, 110, 0x04, [0]]],
    [[0, 110, 0x20, spell.call(20, 21, 22)], [0, 110, 0x08, spell.call(23, 24, 25)],
     [0, 110, 0x01, spell.call(26, 27, 28)],
     [0, 110, 0x80, spell.call(29, 30, 31)]]
  ]
  records = groups.each_with_index.map do |enemies, g|
    enemies.each_with_index.map do |(image, hp, flags, actions), i|
      ["ENEMY#{g}#{i}", image, hp, 100, 20, 60, 2000, 20, 0xFFFF_FFFF, d1_actions(*actions), flags].pack('a17Cv6Va5C')
    end.join.ljust(200, "\0")
  end
  records.join.ljust(6400, "\0")
end

def d1_tour_player(player)
  4.times do |i|
    put player, i * 56, "HERO#{i}".ljust(16, "\0")
    put player, (i * 56) + 0x11, [20, 1, 8, 8, 3, 2, 0].pack('C*')
    put player, (i * 56) + 0x18, "\x01" * 32
  end
  put player, 0x1C0 + 5, "\0" # field song
  put player, 0x1C0 + 0x12, "\x02"
  put player, 0x1C0 + 0x14, "\x03\x04"
  player
end

def d1_tour_events
  tour = D1Tour.new
  d1_talk(tour)
  d1_values(tour)
  d1_moves(tour)
  d1_trade(tour)
  d1_battles(tour)
  bump = "#{d1_text('BUMP')}e9".b
  movers = (1..5).map do |move|
    D1Tour.event(0, 2 + (3 * move), 7, { gfx: move == 1 ? 0x40 : 0, move:, trigger: move == 4 ? 1 : 0, script: bump })
  end
  scenery = [
    D1Tour.event(1, 5, 6, { gfx: 0x3A, trigger: 1, script: ''.b }), # a door the key opens
    D1Tour.event(1, 4, 6, { gfx: 0, script: 'q'.b }) # the ending
  ]
  [(tour.events + movers + scenery).join + ("\xFF".b * 4), tour.checks]
end

D1_SONGS = [0, 1, 2, 3, 4, 36].freeze # 36 is the inn's

def d1_tour_files
  files = d1_files
  events, checks = d1_tour_events
  names = D1_ITEMS.each_with_index.map do |name, i|
    price, kind, value, mask = D1_ITEM_DATA[i]
    [name, price, kind, value, mask].pack('a17vCvC').ljust(26, "\0")
  end
  magic = (0..31).map { |m| ["MAGIC#{m}", 1, m < 14 ? 20 : 10].pack('a17Cv') }
  encounters = "\x20".b * 1024
  put encounters, 1, "\0" # the slime right of the first screen
  songs = D1_SONGS.each_with_index.to_h { |n, i| [format('BGM/BGM%02d.MML', n), tour_song(i % LFO_WAVES)] }
  files.merge(
    songs,
    'SOUND.DAT' => tour_sounds,
    'PLAYER.DAT' => d1_tour_player(files['PLAYER.DAT']),
    'ITEM.DAT' => names.join.ljust(3328, "\0"),
    'MAGIC.DAT' => magic.join,
    'ENEMY.DAT' => d1_tour_enemies,
    'ENEMYMAP.DAT' => encounters,
    'IVENT00.DAT' => events,
    'checks.txt' => checks.join("\n")
  )
end
