# frozen_string_literal: true

# The Dante98 II half of dante98-tour.rb. The layouts, event commands and their
# numbers are 3rd/opendt/docs/cleanroom/spec/20 and 22.

HERO_ID = 0
FRIEND = 1 # in the party from the start, with MAGE and TANK
MAGE = 2
TANK = 3
RECRUIT = 4 # joins and leaves
PARTY = 0x0D
ANYONE = 0x0C
SELF = 0xFF

# Items after the sample's herb (0) and sword (1).
D2_ITEMS = { potion: 2, revive: 3, scroll: 4, book: 5, bell: 6, armor: 7, shield: 8, helmet: 9, ring: 10,
             warp_wing: 11, rope: 12, elixir: 13, relic: 14, tonic: 15 }.freeze
FIRST_CHECK = 100 # switch of the first check
BELL_SWITCH = 20
MAGIC_SWITCH = 21
DONE_SWITCH = 22

# Magic: name => [target, effect bits, power, attack %, spirit %, success %, cost, failure message]
ALLY, ALLIES, ENEMY_ONE, ENEMIES, WARP, ESCAPE, SWITCH = (0..6).to_a
D2_MAGIC = {
  'FIRE' => [ENEMY_ONE, [0, 14], 20, 0, 5, 100, 1, 0],
  'HEAL' => [ALLY, [0], 40, 0, 5, 100, 1, 0],
  'HEAL ALL' => [ALLIES, [0, *2..7], 40, 0, 5, 100, 2, 2],
  'CURSE' => [ENEMIES, [*2..7], 0, 0, 0, 100, 2, 2],
  'WARP' => [WARP, [], 0, 0, 0, 100, 1, 0],
  'ESCAPE' => [ESCAPE, [], 0, 0, 0, 100, 1, 0],
  'SIGNAL' => [SWITCH, [], 0, 0, 0, 100, 1, 0],
  'RAISE' => [ALLY, [8], 60, 0, 0, 100, 1, 1],
  'BOOST' => [ALLIES, [*10..13], 5, 0, 0, 100, 1, 0],
  'SAP' => [ENEMIES, [*10..13], 5, 0, 0, 100, 1, 0],
  'DRAIN' => [ENEMY_ONE, [0, 1, 9], 15, 0, 0, 100, 1, 3],
  'LAST' => [ENEMIES, [0, 20], 0, 2, 0, 100, 1, 0],
  'DEATH' => [ENEMY_ONE, [8], 0, 0, 0, 100, 1, 2],
  'PIERCE' => [ENEMIES, [0, 15, 21], 10, 5, 0, 100, 1, 3],
  'MISS' => [ENEMY_ONE, [0], 10, 0, 0, 0, 1, 3],
  'POSE' => [ENEMIES, [], 0, 0, 0, 100, 1, 0],
  'EMPTY' => [ENEMY_ONE, [1], 5, 0, 0, 100, 200, 0],
  'DOOM' => [ENEMIES, [8], 0, 0, 0, 100, 1, 2]
}.freeze
def magic_no(name) = D2_MAGIC.keys.index(name)

# Enemy actions and traits, spec 20 section 5.1.
ATTACK, CAST, DEFEND, FLEE, TWICE, CHARGE, POISON, SELFISH, REVIVES, LEADER, CRITICAL, CLUMSY, TWO, THREE,
  COUNTER, COUNTER_FIRE = (0..15).to_a
D2_ENEMIES = {
  slime: { hp: 30, escape: 100, actions: [[ATTACK]] },
  mage: { hp: 800, actions: %w[DRAIN CURSE SAP EMPTY].map { |m| [CAST, magic_no(m)] } + [[CLUMSY]] },
  brute: { hp: 700, actions: [[TWICE], [CHARGE], [POISON], [DEFEND], [CRITICAL]], transform: [350, :slime] },
  runner: { hp: 900, actions: [[FLEE], [ATTACK], [THREE]], large: true },
  leader: { hp: 900, actions: [[ATTACK], [LEADER], [TWO], [COUNTER, magic_no('FIRE')],
                               [COUNTER_FIRE, magic_no('PIERCE')]], drop: true, transform: [400, :mage] },
  healer: { hp: 500, actions: %w[HEAL BOOST RAISE HEAL\ ALL].map { |m| [CAST, magic_no(m)] } + [[SELFISH], [REVIVES]] },
  caster: { hp: 800, actions: %w[POSE MISS DEATH LAST HEAL RAISE].map { |m| [CAST, magic_no(m)] } },
  reaper: { hp: 9999, atk: 999, actions: [[CAST, magic_no('DOOM')], [THREE]] }
}.freeze
D2_GROUPS = [
  %i[slime slime], %i[mage brute], %i[runner leader slime], %i[healer slime slime healer], %i[caster healer slime slime],
  %i[reaper], []
].freeze
GROUP_REAPER = 5
GROUP_EMPTY = 6

# Builds an event script; blocks nest the way the editor nests branches.
class D2Script
  attr_reader :checks

  def initialize(checks)
    @checks = checks
    @depth = 0
    @code = +''.b
  end

  def command(code, args = '')
    @code << [code, args.bytesize, @depth].pack('C3') << args.b
  end

  def bytes(code, *args) = command(code, args.pack('C*'))
  def switch(number, value) = command(value ? 0x02 : 0x03, [number].pack('v'))
  def variable(op, number, value) = bytes({ set: 0x04, add: 0x05, sub: 0x06, random: 0x07 }.fetch(op), number, value)
  def gold(op, amount) = command({ add: 0x16, sub: 0x17 }.fetch(op), [amount].pack('V'))
  def member32(code, who, amount) = command(code, [who, amount].pack('CV'))
  def member16(code, who, amount) = command(code, [who, amount].pack('Cv'))

  def text(*lines)
    lines.each_with_index { |line, i| command(i.zero? ? 0x01 : 0x65, line.encode('Shift_JIS')) }
  end

  def nested
    @depth += 1
    yield
    @depth -= 1
  end

  def condition(kind, *args, &)
    command 0x5A, [kind, *args].pack('C*').ljust(5, "\0")
    nested(&)
    command 0x6F
  end

  # One heading per branch, then the end of the branches.
  def branches(headings, finish)
    headings.each do |code|
      command code
      nested { yield code }
    end
    command finish
  end

  # Turns the check's own switch on if the condition holds (or does not).
  def check(label, kind, *args, holds: true)
    number = FIRST_CHECK + @checks.size
    @checks << label
    switch number, true unless holds
    condition(kind, *args) { switch number, holds }
  end

  def reached(label)
    switch FIRST_CHECK + @checks.size, true
    @checks << label
  end

  def to_s = @code
end

def word(value) = [value & 0xFF, value >> 8]

IF_SWITCH, IF_NOT_SWITCH, IF_VAR, IF_VAR_MIN, IF_VAR_MAX, IF_DIR, IF_EVENT_DIR, IF_AT, IF_EVENT_AT, IF_ITEM,
  IF_GOLD, IF_EQUIPPED, IF_LEARNED, IF_PARTY_SIZE, IF_IN_PARTY, IF_LEVEL, IF_HP, IF_HP_FULL, IF_MP, IF_MP_FULL,
  IF_POISONED, IF_PARALYSED, IF_DEAD, IF_SHOPPED = (0..23).to_a
AT_X, AT_X_MIN, AT_X_MAX, AT_Y, AT_Y_MIN, AT_Y_MAX = (0..5).to_a

# Hero and event moves: a direction (2, 4, 6, 8 as on a keypad), turned to or walked.
def turn(dir) = (dir / 2) * 3
def walk(dir) = turn(dir) + 1
def run(dir) = turn(dir) + 2

def d2_values(s)
  s.instance_eval do
    switch 1, true
    check 'switch on', IF_SWITCH, 1, 0
    switch 1, false
    check 'switch off', IF_NOT_SWITCH, 1, 0
    check 'an off switch is not on', IF_SWITCH, 1, 0, holds: false
    variable :set, 3, 40
    variable :add, 3, 5
    check 'variable add', IF_VAR, 3, 45
    variable :add, 3, 90
    check 'variable at most 99', IF_VAR, 3, 99
    variable :sub, 3, 9
    check 'variable subtract', IF_VAR_MIN, 3, 90
    check 'variable not above', IF_VAR_MIN, 3, 91, holds: false
    variable :random, 4, 9
    check 'variable random', IF_VAR_MAX, 4, 9
    # A label is a jump back; a variable ends the loop.
    variable :set, 5, 0
    bytes 0x0C, 1
    variable :add, 5, 1
    condition(IF_VAR_MAX, 5, 3) { bytes 0x0D, 1 }
    check 'label and jump', IF_VAR, 5, 4

    bytes 0x14, D2_ITEMS[:relic]
    check 'item gained', IF_ITEM, D2_ITEMS[:relic]
    bytes 0x15, D2_ITEMS[:relic]
    check 'item lost', IF_ITEM, D2_ITEMS[:relic], holds: false
    gold :add, 100_000
    gold :sub, 99_000
    check 'gold', IF_GOLD, *[1100].pack('V').bytes
    check 'gold not above', IF_GOLD, *[1101].pack('V').bytes, holds: false
    bytes 0x13, 1
  end
end

def d2_members(s)
  s.instance_eval do
    bytes 0x18, HERO_ID, 1
    check 'equipped', IF_EQUIPPED, HERO_ID, 1
    check 'someone equipped', IF_EQUIPPED, ANYONE, 1
    check 'not all equipped', IF_EQUIPPED, PARTY, 1, holds: false
    bytes 0x19, HERO_ID, 0
    check 'unequipped', IF_ITEM, 1
    bytes 0x1A, HERO_ID, magic_no('HEAL')
    check 'magic learnt', IF_LEARNED, HERO_ID, magic_no('HEAL')
    bytes 0x1B, HERO_ID, magic_no('HEAL')
    check 'magic forgotten', IF_LEARNED, HERO_ID, magic_no('HEAL'), holds: false
    bytes 0x1C, RECRUIT
    check 'joined', IF_IN_PARTY, RECRUIT
    check 'party of five', IF_PARTY_SIZE, 5
    bytes 0x1D, RECRUIT
    check 'left', IF_IN_PARTY, RECRUIT, holds: false
    member32 0x1E, PARTY, 5000
    check 'experience raises the level', IF_LEVEL, PARTY, *word(5)
    member32 0x1F, FRIEND, 5000
    check 'experience lowers the level', IF_LEVEL, FRIEND, *word(2), holds: false
    bytes 0x20, FRIEND, 9
    check 'level up', IF_LEVEL, FRIEND, *word(10)
    bytes 0x21, FRIEND, 5
    check 'level down', IF_LEVEL, FRIEND, *word(6), holds: false
    bytes 0x20, PARTY, 20
    bytes 0x2C, PARTY
    check 'healed', IF_HP_FULL, PARTY
    check 'magic points full', IF_MP_FULL, PARTY
    member16 0x23, HERO_ID, 9999
    check 'damage leaves one', IF_HP, HERO_ID, *word(2), holds: false
    member16 0x22, HERO_ID, 10
    check 'hit points back', IF_HP, HERO_ID, *word(11)
    member16 0x25, HERO_ID, 999
    check 'magic points gone', IF_MP, HERO_ID, *word(1), holds: false
    member16 0x24, HERO_ID, 7
    check 'magic points back', IF_MP, HERO_ID, *word(7)
    bytes 0x26, HERO_ID
    check 'poisoned', IF_POISONED, HERO_ID
    bytes 0x27, HERO_ID
    check 'poison cured', IF_POISONED, ANYONE, holds: false
    bytes 0x28, HERO_ID
    check 'paralysed', IF_PARALYSED, HERO_ID
    bytes 0x29, HERO_ID
    check 'paralysis cured', IF_PARALYSED, HERO_ID, holds: false
    bytes 0x2A, FRIEND
    check 'dead', IF_DEAD, FRIEND
    bytes 0x2B, FRIEND
    check 'revived', IF_DEAD, ANYONE, holds: false
    bytes 0x2C, PARTY
  end
end

MOVER = 1 # the event the tour moves about
BYSTANDER = 2

def d2_moves(s)
  s.instance_eval do
    bytes 0x4A, turn(8)
    check 'hero turned', IF_DIR, 3
    bytes 0x4A, walk(6)
    bytes 0x4A, run(2)
    check 'hero walked right', IF_AT, AT_X, 6
    check 'hero walked down', IF_AT, AT_Y, 6
    bytes 0x4A, 1 # keeps facing one way
    bytes 0x4A, walk(4)
    bytes 0x4A, 2
    [15, 16, 17].each { |spin| bytes 0x4A, spin }
    check 'hero position not below', IF_AT, AT_Y_MIN, 7, holds: false
    check 'hero position not above', IF_AT, AT_X_MAX, 4, holds: false
    bytes 0x4B, MOVER, turn(4)
    check 'event turned', IF_EVENT_DIR, MOVER, 1
    bytes 0x4B, MOVER, walk(2)
    bytes 0x4B, MOVER, run(6)
    check 'event walked', IF_EVENT_AT, MOVER, AT_X, 13
    [1, 2, 15, 16, 17].each { |spin| bytes 0x4B, MOVER, spin }
    bytes 0x50, MOVER, 0, 20, 4
    check 'event placed', IF_EVENT_AT, MOVER, AT_X_MIN, 20
    bytes 0x51, MOVER, BYSTANDER
    check 'events swapped', IF_EVENT_AT, BYSTANDER, AT_X, 20
    # Both walk while the script goes on.
    bytes 0x55, walk(8)
    bytes 0x56, BYSTANDER, 0, walk(2)
    bytes 0x57, 3
    bytes 0x58
    bytes 0x59
    check 'hero walked by himself', IF_AT, AT_Y_MAX, 5
    check 'event walked by itself', IF_EVENT_AT, BYSTANDER, AT_Y_MIN, 5
    bytes 0x52
    bytes 0x4F
    bytes 0x53
    command 0x4C, [HERO_ID, 0, 32].pack('CvC')
    command 0x4D, [0, 0].pack('vC')
    command 0x4E, [0, 0].pack('vC')
    command 0x11, [0, 9, VEHICLE_Y].pack('vCC')
    command 0x12, [0, 25, VEHICLE_Y].pack('vCC')
  end
end

def d2_screen(s)
  s.instance_eval do
    bytes 0x32
    bytes 0x33
    [[0x34, 0], [0x35, 0], [0x34, 1], [0x35, 1], [0x38, 0], [0x39, 0], [0x38, 1], [0x39, 1]].each { |c| bytes(*c) }
    12.times { |tone| bytes 0x36, tone, tone % 3 }
    bytes 0x37, 1
    command 0x3A, [1].pack('v') # two pictures in a row
    command 0x3A, [2].pack('v')
    command 0x46, 'FIELD'.ljust(8, "\0")
    [1, 2, 3, 4].each { |sound| bytes 0x48, sound }
    bytes 0x13, 20
    command 0x47
  end
end

def d2_talk(s)
  s.instance_eval do
    text 'HELLO\\.\\!', '\\>あいう 漢字', '\\$', 'アイウ\\\\'
    text '\\@\\^'
    bytes 0x0E # until a direction key
    command 0x08
    branches([0x66, 0x67], 0x68) { |code| variable :set, 10, code }
    check 'yes', IF_VAR, 10, 0x66
    command 0x08
    branches([0x66, 0x67], 0x68) { |code| variable :set, 10, code }
    check 'no', IF_VAR, 10, 0x67
    3.times do |i|
      command 0x09
      ['FIRST', 'SECOND', '.CANCEL'].each { |item| command 0x69, item }
      branches([0x6A, 0x6B, 0x6C], 0x6E) { |code| variable :set, 11 + i, code }
    end
    check 'first choice', IF_VAR, 11, 0x6A
    check 'second choice', IF_VAR, 12, 0x6B
    check 'cancelled choice', IF_VAR, 13, 0x6C
  end
end

def d2_trade(s)
  s.instance_eval do
    command 0x3C # buys and sells
    D2_ITEMS.values_at(:potion, :armor, :shield).each { |item| bytes 0x70, item }
    check 'bought', IF_SHOPPED
    command 0x3D
    D2_ITEMS.values_at(:helmet, :ring).each { |item| bytes 0x70, item }
    command 0x3E # sells
    command 0x3F, [INN_PRICE].pack('v') # turned down
    check 'inn turned down', IF_SHOPPED, holds: false
    gold :sub, 999_999
    command 0x3F, [INN_PRICE].pack('v') # too dear
    gold :add, 5000
  end
end

def d2_battles(s)
  s.instance_eval do
    D2_ITEMS.each_value { |item| 9.times { bytes 0x14, item } }
    (D2_MAGIC.keys - ['DOOM']).each { |name| [HERO_ID, FRIEND, MAGE, TANK].each { |who| bytes 0x1A, who, magic_no(name) } }
    (1..4).each do |group|
      bytes 0x2C, PARTY
      command 0x44, [group, 0xFFFF].pack('Cv')
      branches([0x71, 0x72], 0x73) { |code| variable :set, 20 + group, code }
      check "battle #{group} came to an end", IF_VAR_MIN, 20 + group, 0x71
    end
    command 0x44, [GROUP_EMPTY, 0].pack('Cv')
    branches([0x71, 0x72], 0x73) { |code| variable :set, 20, code }
    check 'nobody to fight is a win', IF_VAR, 20, 0x71
    command 0x44, [GROUP_REAPER, 1].pack('Cv')
    branches([0x71, 0x72], 0x73) { |code| variable :set, 20, code }
    check 'lost', IF_VAR, 20, 0x72
    check 'the leader gets up', IF_DEAD, HERO_ID, holds: false
    bytes 0x2B, PARTY
    bytes 0x2C, PARTY
  end
end

def d2_travel(s)
  s.instance_eval do
    command 0x2D, [1, 4, 4].pack('vCC')
    command 0x2D, [2, 4, 4].pack('vCC')
    command 0x2D, [1, 6, 6].pack('vCC') # moves the point it has
    command 0x2E, [2].pack('v')
    bytes 0x2F, 0
    bytes 0x2F, 1
    command 0x30, [0, 5, 5].pack('vCC')
    bytes 0x31, 0
    bytes 0x31, 1
    bytes 0x3B, 0
    bytes 0x3B, 1
    command 0x10, [1, 3, 3].pack('vCC')
    check 'on another map', IF_AT, AT_X, 3
    command 0x10, [0, 5, 5].pack('vCC')
    reached 'the end of the tour'
    switch DONE_SWITCH, true
  end
end

PAGE = { cond: 0, switch: 0, item: 0, member: 0, gold: 0, gfx: 0x100, move: 0, dir: 0, anim: 0, priority: 0,
         trigger: 0, script: '' }.freeze

# An event at an offset of the map's event data; up to four pages.
def d2_paged_event(base, x, y, pages)
  empty = [0].pack('C')
  pages = pages.map { |page| PAGE.merge(page) }
  pages << PAGE.merge(cond: 1, switch: 1001) while pages.size < 4
  at = base + 2 + 0x62 + 2
  records = pages.map do |page|
    head = page.values_at(:cond, :switch, :item, :member, :gold, :gfx, :move, :dir, :anim, :priority, :trigger)
    record = (head + [at]).pack('CvCvVvC5v')
    at += page[:script].bytesize + 1 + 2
    record
  end
  [[x, y].pack('CC').ljust(0x16, "\0") + records.join, *pages.map { |page| page[:script] + empty }]
    .map { |part| [part.bytesize].pack('v') + part }.join
end

def d2_map(events, header: {}, cells: map_cells(32, 32, 4, 0), zones: "\xFF".b * 0x960)
  data = +''.b
  at = events.map do |x, y, *pages|
    base = data.bytesize
    data << d2_paged_event(base, x, y, pages)
    base + 2
  end
  head = { size: 32, edge: 0, chips: 0, chr: [0] * 4, rate: 0, bgm: 'BATTLE', name: 'FIELD', loop: 0 }.merge(header)
  [head[:size], head[:edge], head[:chips], *head[:chr], head[:rate], head[:bgm], head[:name], 0, head[:loop]]
    .pack('CCvv4Ca9a16CC').ljust(0x2C, "\0") + cells + zones +
    [0, data.bytesize, *at].pack('v*').ljust(4 + 500, "\xFF".b) + data
end

def d2_tour_maps(checks)
  tour = %i[d2_values d2_members d2_moves d2_screen d2_talk d2_trade d2_battles d2_travel].map { |part| method(part) }
  script = D2Script.new(checks)
  tour.each { |part| part.call(script) }
  bump = D2Script.new(checks)
  bump.text 'BUMP'
  bump.bytes 0x0A, SELF
  quit = D2Script.new(checks)
  quit.command 0x61
  # Moves 5 and 6 chase the hero, from near enough to reach him.
  wanderers = [[6, 20], [10, 20], [14, 20], [18, 20], [9, 7], [8, 2]].each_with_index.map do |(x, y), i|
    move = i + 1
    [x, y, { move:, anim: move % 4, dir: move % 3, priority: move % 3, trigger: move > 4 ? 1 : 0,
                           script: move > 4 ? bump.to_s : '' }]
  end
  field = d2_map([
                   [0, 0, { gfx: 0, trigger: 4, script: script.to_s }, { cond: 1, switch: DONE_SWITCH, gfx: 0 }],
                   [12, 3, { dir: 2 }],
                   [16, 3, {}, { cond: 2, item: 200 }, { cond: 3, member: 11 }, { cond: 4, gold: 999_999 }],
                   [1, 1, { script: quit.to_s }],
                   *wanderers
                 ])
  zone = ([0xFFFF, 1000] + ([1001] * 6)).pack('v8') + [0, 1].pack('CC').ljust(8, "\xFF".b)
  { 'DAT_MAP/MAP000.DAT' => field,
    'DAT_MAP/MAP001.DAT' => d2_map([], header: { rate: 8, loop: 1, name: 'WILDS' }, zones: zone * 100) }
end

def d2_tour_items
  items = +''.b
  gear = ->(name, kind, element, stats) { [name, 0, kind, 30, 0, 0xFFFF, element, *stats, 95, 0x1F, 50] }
  kinds = {
    herb: ['HERB', 0, 6, HERB_PRICE, 0, 1, 0xFF, 20, 0, 0],
    potion: ['POTION', 0, 6, 10, 0, 1, 0xFF, 50, 10, 0x3F],
    revive: ['PHOENIX', 0, 6, 10, 0, 1, 0xFF, 30, 0, 0x40],
    elixir: ['ELIXIR', 0, 7, 10, 0, 1, 0xFF, 9999, 999, 0x3F],
    tonic: ['TONIC', 0, 6, 10, 0, 1, 0xFF, 0, 0, 1],
    scroll: ['SCROLL', 0, 8, 10, 0, 1, magic_no('FIRE'), 0, 0, 0],
    warp_wing: ['WING', 0, 8, 10, 0, 1, magic_no('WARP'), 0, 0, 0],
    rope: ['ROPE', 0, 8, 10, 0, 1, magic_no('ESCAPE'), 0, 0, 0],
    book: ['BOOK', 0, 9, 10, 0, 1, magic_no('BOOST'), 0, 0, 0],
    bell: ['BELL', 0, 10, 10, 0, 1, 0xFF, 0, 0, 0, BELL_SWITCH],
    relic: ['RELIC', 0, 0, 0, 1, 0, 0, 0, 0, 0]
  }
  equipment = {
    1 => gear.call('SWORD', 1, 1, [10, 0, 0, 0]),
    D2_ITEMS[:armor] => gear.call('ARMOR', 2, 0, [0, 9, 0, 0]),
    D2_ITEMS[:shield] => gear.call('SHIELD', 3, 1, [0, 5, 0, 0]),
    D2_ITEMS[:helmet] => gear.call('HELMET', 4, 0, [0, 3, 5, 0]),
    D2_ITEMS[:ring] => gear.call('RING', 5, 0, [0, 0, 0, 9])
  }
  by_number = { herb: 0 }.merge(D2_ITEMS).to_h { |name, number| [number, kinds[name]] }
  256.times do |i|
    record =
      if equipment[i] then equipment[i].pack('a16CCVCvCs<4C3')
      elsif by_number[i]
        values = by_number[i]
        values.first(10).pack('a16CCVCCCs<2C') + [values[10] || 0].pack('v')
      else ''.b
      end
    items << record.ljust(40, "\0")
  end
  put items, (255 * 40) + 0x22, [95].pack('C')
  items
end

def d2_tour_magic
  D2_MAGIC.map do |name, (target, bits, power, attack, spirit, success, cost, failure)|
    effects = [bits.sum { |bit| 0x800000 >> bit }].pack('N')[1..]
    flash = target == ENEMIES ? 1 : 0
    [name, target, MAGIC_SWITCH, effects, power, attack, spirit, 5, success, cost, flash, 15, 15, 0, failure, 1, ' CASTS']
      .pack('a17Cva3vC11x5a39')
  end.join.ljust(20_480, "\0")
end

def d2_tour_enemies
  records = D2_ENEMIES.map do |name, enemy|
    list = enemy[:actions].flat_map { |kind, arg| [kind, arg || 0] }
    hp, into = enemy[:transform]
    # resistances cycle through normal, strong, immune and weak
    [name.to_s.upcase, enemy[:large] ? 1 : 0, 100, 50, enemy[:hp], 300, enemy[:atk] || 12, 4, 8, 8,
     "\x1B\x00\x1B\x00\x00", enemy[:escape] || 0, enemy[:drop] ? 100 : 0, enemy[:drop] ? 0 : 0xFF, hp || 0,
     into ? D2_ENEMIES.keys.index(into) : 0xFF, *list.first(16), enemy[:large] ? 1 : 0]
      .pack("a17CV3v5a5xC3VCC#{list.size}@70C").ljust(0x50, "\0")
  end
  groups = D2_GROUPS.map do |group|
    [group.first.to_s, *group.map { |name| D2_ENEMIES.keys.index(name) }, *([0xFF] * (5 - group.size))].pack('a17C5')
  end
  records.join.ljust(0x5000, "\0") + groups.join.ljust(0x1600, "\xFF".b)
end

def d2_tour_player(player)
  5.times do |i|
    at = i * 200
    put player, at + 0x50, "MEMBER#{i}"
    put player, at + 0x10, [200, 200, 100, 100].pack('v4')
    put player, at + 0x6B, ([200, 100, 12, 5, 10, 10 + i] + ([30, 20, 10, 5, 5, 5])).pack('v12')
    put player, at + 0xA1, [*0...D2_MAGIC.size].pack('C*')
    put player, at + 0x83, "\x63".b * 30
    put player, at + 0x2D, "\xFF".b * 30
  end
  state = 0x960
  put player, state + 0x31, %w[SHIP AIRSHIP BATTLE TOUR].pack('a9a9a9a9')
  put player, state + 0x5E, [4, 0, 1, 2, 3, 0xFF].pack('C*')
  player
end

D2_SONGS = %w[TOUR FIELD BATTLE SHIP AIRSHIP INN].freeze

def d2_tour_files
  checks = []
  files = d2_files
  bar = ->(color) { planes(color, 640, 400) }
  songs = D2_SONGS.each_with_index.to_h { |name, i| ["DAT_BGM/#{name}.MML", tour_song(i % LFO_WAVES)] }
  files.merge(
    d2_tour_maps(checks), songs,
    'SOUND.DAT' => tour_sounds,
    'MUSIC.COM' => 'Ver 2.21', # the driver version is all the player reads
    'DAT_RPG/PLAYER.DAT' => d2_tour_player(files['DAT_RPG/PLAYER.DAT']),
    'DAT_RPG/ITEM.DAT' => d2_tour_items,
    'DAT_RPG/MAGIC.DAT' => d2_tour_magic,
    'DAT_RPG/ENEMY.DAT' => d2_tour_enemies,
    'EGD_ENL/ENL001.EGD' => palette + "\x01\0".b + ("\xFF".b * 2560) + planes(HERO_COLOR, 160, 128),
    'EBD_BKG/BKG000.EBD' => palette + planes(2, 640, 128),
    'EBD_PCT/PCT001.EBD' => PALETTE.flatten.map { |v| v * 17 }.pack('C*') + bar.call(5),
    'DAT_RPG/MAPNAME.DAT' => %w[FIELD WILDS].map { |name| name.ljust(16, "\0") }.join,
    'checks.txt' => checks.join("\n")
  )
end
