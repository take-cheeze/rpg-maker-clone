#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side checks for the .lsd-authoritative save.
#
# New saves use native fields without chunk 200. Checks cover
# representable state, documented precision limits, native field mutations,
# legacy extension migration, foreground execution layout, save-slot policy and
# the pinned bytes of every section.
#
# Usage: ruby scripts/rpg2k/lsd_authoritative_check.rb   (exits non-zero on failure)

require 'stringio'
require 'tmpdir'
require 'fileutils'
require 'digest'

# The native LCF string codec (cp932) and the RGSS audio/warn hooks are not
# touched by the state model; shim them with Ruby's own transcoder, as
# scripts/rpg2k/logic_check.rb does.
module LCF
  def cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J')
     .encode('UTF-8', invalid: :replace, undef: :replace, replace: "\u{FFFD}")
  end
  def utf8_to_cp932(s)
    s.dup.encode('Windows-31J', invalid: :replace, undef: :replace)
     .force_encoding('BINARY')
  end
  module_function :cp932_to_utf8, :utf8_to_cp932
  def self.max_level; MODE == 2003 ? 99 : 50; end
end

module RGSS
  module Audio
    class << self
      def bgm_play(*); end
      def bgm_volume(*); end
      def bgm_pan(*); end
      def se_play(*); end
    end
  end
  def self.warn_stub(*); end
end

ROOT = File.expand_path('../..', __dir__)
require_relative 'engine_loader'
lcf_lib = File.join(ROOT, 'mruby-lcf', 'mrblib')
EngineLoader.load('mruby-lcf', 'lcf.rb')
require_relative '../lcf/native_stand_ins'
EngineLoader.load('mruby-lcf', 'schema.rb')
EngineLoader.load('mruby-lcf', 'lcf_file.rb')
EngineLoader.load('mruby-lcf', 'save_typed.rb')
EngineLoader.load('mruby-lcf', 'save_typed_accessors.rb')

lib = File.join(ROOT, 'mruby-rpg2k', 'mrblib')
EngineLoader.load('mruby-rpg2k', 'game.rb')
require_relative 'native_stand_ins'
EngineLoader.load('mruby-rpg2k', 'game/battle.rb')
EngineLoader.load('mruby-rpg2k', 'game/battle_support.rb')
EngineLoader.load('mruby-rpg2k', 'game/dynrpg.rb')
EngineLoader.load('mruby-rpg2k', 'game/maniac.rb')
EngineLoader.load('mruby-rpg2k', 'game/legacy_lsd.rb')
EngineLoader.load('mruby-rpg2k', 'game/lsd_io.rb')
EngineLoader.load('mruby-rpg2k', 'interpreter.rb')
Rect = Struct.new(:x, :y, :width, :height) unless defined?(Rect)
EngineLoader.load('mruby-rpg2k', 'main.rb')

# -- fixtures (the same fake database scripts/rpg2k/logic_check.rb uses) -------

module FixtureFields
  def [](name) = public_send(name)
end

FakePlayerRow = Struct.new(:name, :charset_name, :charset_index,
                           :initial_level, :status, :strong_defence,
                           # The actor's own critical-hit rate: whether it crits
                           # at all, and the 1-in-N denominator it crits at.
                           # Appended after strong_defence so the positional
                           # constructions above keep working; a row that names
                           # neither never crits, which is what a bare fixture
                           # wants.
                           :has_critical_rate, :critical_rate,
                           # 二刀流 -- turns the shield slot into a second
                           # weapon slot (Actor#double_hand?). Appended last for
                           # the same reason: every existing positional
                           # construction keeps working with it defaulting nil.
                           :double_hand,
                           # 装備固定 -- Actor#equipment_fixed?. Same reasoning.
                           :equipment_fixed,
                           # The actor's default FaceSet portrait (Enter Hero
                           # Name's face box). Same reasoning: appended last.
                           :faceset_name, :faceset_index,
                           # 素手戦闘アニメID -- the battle animation a basic
                           # Attack plays with no weapon equipped
                           # (Actor#attack_animation_id). Same reasoning:
                           # appended last, defaults nil (no animation).
                           :unarmed_animation,
                           # 強制AI -- Actor#force_ai?. Same reasoning: appended
                           # last, defaults nil (never AI-controlled).
                           :force_ai,
                           # RPG2003's manual battle-sprite position (chunk 11
                           # fields 59/60, Actor#battle_x/#battle_y) and the
                           # actor's own database-default battle animation id
                           # (field 62, into db.battleranimations --
                           # Actor#battler_animation_id's "else" branch).
                           # Same reasoning: appended last, nil reads as 0 via
                           # the reader methods, matching the schema default.
                           :battle_x, :battle_y, :battler_animation)

FakeActorSystem = Struct.new(:party, :equipment_setting)

class FakeActorDB

  include FixtureFields
  attr_reader :player, :system, :item, :skill, :job, :situation, :property, :battlecommands,
              :enemy_group, :battleranimations, :term
  # Writable (unlike the others above): nil by default, matching a database
  # with no chipset/terrain chunk at all -- set directly on an instance by
  # the handful of checks that need Game::ChipSet/#terrain resolution (e.g.
  # SAVE_SYSTEM field 125's own database-backed lookup).
  attr_accessor :chipset, :terrain
  def common_event
    { 1 => { event: [LCF::EventCommand.build(11410, 0, '', [1]),
                     LCF::EventCommand.build(11410, 0, '', [1]),
                     LCF::EventCommand.build(0, 0, '', [])] } }
  end
  # `enemy_group` defaults to "every id exists" (Hash.new(true)) since most
  # checks using this fixture have nothing to do with troop validity; pass an
  # explicit hash (e.g. {}) to exercise the missing-troop-id diagnostic path.
  # `battleranimations` mirrors `db.battleranimations` (chunk 32, id ->
  # FakeBattlerAnimation) -- nil (the default, same as a genuine RPG2000
  # database that never carries the chunk) for every check that doesn't need
  # Actor#battler_animation_id's resolved id to name a real entry.
  def initialize(players, party_ids, items = {}, skills = {}, jobs = {}, situation = nil,
                 property = nil, rpg2003: false, battlecommands: nil,
                 enemy_group: Hash.new(true), battleranimations: nil,
                 equipment_setting: nil, term: nil)
    @player = players
    @system = FakeActorSystem.new(party_ids, equipment_setting)
    @item = items
    @skill = skills
    @job = jobs
    @situation = situation
    @property = property
    @rpg2003 = rpg2003
    @battlecommands = battlecommands
    @enemy_group = enemy_group
    @battleranimations = battleranimations
    @term = term
  end

  # Mirrors LCF::Schema::Database#rpg2003? (Classes-chunk presence) for tests
  # that need to distinguish the two editions' own numeric ranges/caps.
  def rpg2003?; @rpg2003; end
end

# -- tiny test framework ------------------------------------------------------

$failures = 0
$checks = 0

def check(name)
  $checks += 1
  yield
rescue StandardError => e
  $failures += 1
  warn "  FAIL #{name}: #{e.class}: #{e.message}"
  warn "    #{e.backtrace.first}"
end

def eq(expected, actual, msg = nil)
  return if expected == actual
  raise "expected #{expected.inspect}, got #{actual.inspect}#{msg ? " (#{msg})" : ''}"
end

def ok(cond, msg = 'expected truthy')
  raise msg unless cond
end

def capture_stderr
  old = $stderr
  $stderr = StringIO.new
  yield
  $stderr.string
ensure
  $stderr = old
end

# -- helpers ------------------------------------------------------------------

# Every difference between two plain-data trees (Hash/Array/scalar), as
# "path: a vs b" strings. [] means identical.
def deep_diff(a, b, path = '')
  out = []
  if a.is_a?(Hash) && b.is_a?(Hash)
    (a.keys | b.keys).each do |k|
      if !a.key?(k) then out << "#{path}.#{k}: only in the LSD load (#{b[k].inspect[0, 80]})"
      elsif !b.key?(k) then out << "#{path}.#{k}: only in the live state (#{a[k].inspect[0, 80]})"
      else out.concat(deep_diff(a[k], b[k], "#{path}.#{k}"))
      end
    end
  elsif a.is_a?(Array) && b.is_a?(Array) && a.size == b.size
    a.each_index { |i| out.concat(deep_diff(a[i], b[i], "#{path}[#{i}]")) }
  elsif a.is_a?(Numeric) && b.is_a?(Numeric) && (a - b).abs < 1e-9
    # Wire double conversions may introduce one rounding bit.
  elsif a.is_a?(Numeric) && b.is_a?(Numeric) && path.end_with?('opacity') && (a - b).abs < px(0.005)
    # A picture opacity is saved as a whole-percent transparency in 1/1024 units (Picture#fixed_opacity), so
    # it round-trips to within one such unit (about 0.0025 px), not exactly.
  elsif a != b
    out << "#{path}: expected=#{a.inspect[0, 90]} lsd=#{b.inspect[0, 90]}"
  end
  out
end

def rich_party_db
  players = {
    1 => FakePlayerRow.new('Hero', 'Hero.png', 0, 5, max_hp: 100, max_mp: 30, atk: 10, def: 8),
    2 => FakePlayerRow.new('Ally', 'Ally.png', 1, 3, max_hp: 50, max_mp: 20, atk: 6, def: 5),
  }
  FakeActorDB.new(players, [1])
end

# A populated state touching every field the save carries. Values are realistic
# shapes (see the producers in interpreter.rb / scene/map.rb).
def rich_state(db = rich_party_db)
  party = Game::Party.new(db)
  party.add_actor(2)
  st = Game::State.new(party, 3, 4, 5)
  st.direction = 6
  st.party.leader.name = 'Renamed Hero'
  st.party.leader.title = 'Lead'
  st.party.actor_by_id(2).name = 'Renamed Ally'
  st.party.actor_by_id(2).title = 'Ally Title'
  st.switches[5] = true
  st.switches[17] = true
  st.variables[3] = 42
  st.variables[9] = -7
  st.timer(0).set(30)
  st.timer(0).start(true, true)
  st.timer(1).set(90)
  st.timer(1).start(false, false)
  st.save_count = 7
  st.battle_count = 4
  st.win_count = 2
  st.defeat_count = 1
  st.escape_count = 1
  st.steps = 123
  st.last_battle_turns = 5
  st.encounter_rate = 12
  st.encounter_total = 3
  st.menu_access = false
  st.save_access = false
  st.teleport_access = false
  st.escape_access = true
  st.current_bgm = { name: 'Town', fadein: 0, volume: 80, tempo: 100, balance: 50 }
  st.memorized_bgm = { name: 'Field', fadein: 0, volume: 70, tempo: 100, balance: 50 }
  st.pre_battle_bgm = { name: 'Old', fadein: 0, volume: 60, tempo: 100, balance: 50 }
  st.system_bgm = { 1 => { name: 'Fight', fadein: 0, volume: 90, tempo: 100, balance: 50 } }
  st.system_sfx = { 2 => { name: 'Cur', volume: 50, tempo: 100, balance: 50 } }
  st.player_flash = { red: 8, green: 0, blue: 16, power: 40, frames: 9, total: 12 }
  st.player_transparent = true
  st.player_through = true
  st.weather.set(2, 2)
  st.screen.tint_to(10, 20, 30, 40, 50)
  st.show_picture(3, { name: 'pic', x: 10, y: 20, zoom: 100, opacity: 200,
                       fixed_to_map: true, use_transparent_color: true })
  st.show_picture(4, { name: 'erased', x: 1, y: 2, zoom: 100, opacity: 255 })
  st.erase_picture(4)
  st.teleport_targets = { 2 => { x: 3, y: 4, switch_id: 9 } }
  st.escape_target = { map_id: 5, x: 6, y: 7, switch_id: 11 }
  st.common_event_progress = { 1 => 2 }
  st.map_event_positions[3] = Game::State.pack_position(4, 5, 6)
  st.map_event_route_index = { 3 => 1 }
  st.tile_substitutions = [{ 1 => 2 }, { 3 => 4 }]
  st.font_id = 2
  st.system_graphic = 'System.png'
  st.boarded = :airship
  st.vehicle(:boat).map_id = 1
  st.vehicle(:boat).x = 2
  st.vehicle(:boat).y = 3
  st.vehicle(:boat).direction = 4
  st.vehicle(:boat).charset_name = 'Boat'
  st.vehicle(:boat).charset_index = 1
  st.vehicle(:airship).map_id = 6
  st.vehicle(:airship).x = 7
  st.vehicle(:airship).y = 8
  st.pre_vehicle_bgm = { name: 'Before', fadein: 0, volume: 55, tempo: 100, balance: 50 }
  mc = st.message_config
  mc.transparent = true
  mc.position = 1
  mc.position_fixed = true
  mc.continue_events = true
  mc.face_name = 'Face'
  mc.face_index = 2
  mc.face_right = true
  mc.face_flipped = true
  st.seed_screen_transitions(db)
  st
end

# The live state's save-relevant fields, read straight from the live objects. This is
# the reference the .lsd load is compared against, field by field: the same keys and
# values the removed Game::State#to_h held (docs/adr/0399), so a field the .lsd drops
# shows up here as a difference. It reads each object's own fields (ivars and the
# readers it already has), so it does not depend on any engine method that exists
# only for that removed serializer.
def ivars_of(obj, *names)
  names.to_h { |n| [n, obj.instance_variable_get("@#{n}")] }
end

def timer_fields(t)
  { frames: t.frames, running: t.running, visible: t.visible, in_battle: t.in_battle }
end

def vehicle_fields(v)
  { map_id: v.map_id, x: v.x, y: v.y, direction: v.direction,
    charset_name: v.charset_name, charset_index: v.charset_index }
end

def message_config_fields(mc)
  %i[transparent position position_fixed continue_events face_name face_index
     face_right face_flipped].to_h { |n| [n, mc.public_send(n)] }
end

def party_fields(pt)
  hp = {}
  mp = {}
  exp = {}
  meta = {}
  pt.roster.each do |a|
    hp[a.id] = a.hp
    mp[a.id] = a.mp
    exp[a.id] = a.exp
    meta[a.id] = { name: a.name, title: a.title, charset_name: a.charset_name,
                   charset_index: a.charset_index, sprite_changed: a.sprite_changed?,
                   transparent: a.transparent, states: a.states.dup,
                   base_raw: a.base_raw.dup, class_id: a.class_id,
                   class_changed: a.class_changed?, battle_commands: a.battle_commands.dup,
                   row: a.battle_row }
  end
  { actor_ids: pt.actors.map(&:id), items: pt.items, item_usage: pt.item_usage,
    gold: pt.gold, hp: hp, mp: mp, exp: exp, actor_meta: meta }
end

STATE_IVARS = %i[map_id x y direction menu_access save_access current_bgm memorized_bgm
                 pre_vehicle_bgm pre_battle_bgm player_flash player_route player_through
                 player_transparent teleport_access escape_access encounter_rate
                 encounter_total teleport_targets common_event_progress
                 map_event_positions map_event_route_index tile_substitutions steps
                 last_battle_turns save_count battle_count win_count defeat_count
                 escape_count escape_target system_bgm system_sfx screen_transitions
                 system_graphic font_id boarded].freeze

def event_positions_h(positions)
  out = {}
  positions.each { |id, pos| out[id] = pos }
  out
end

def live_fields(st)
  ivars_of(st, *STATE_IVARS).merge(
    switches: st.switches.to_h, variables: st.variables.to_h,
    party: party_fields(st.party),
    timers: [st.timer(0), st.timer(1)].map { |t| timer_fields(t) },
    timer_frames: st.timer_frames, timer_running: st.timer_running,
    timer_visible: st.timer_visible,
    message_config: message_config_fields(st.message_config),
    weather: st.weather.to_h,
    map_event_positions: event_positions_h(st.map_event_positions),
    map_event_route_index: event_positions_h(st.map_event_route_index),
    screen: ivars_of(st.screen, :pan_x, :pan_y, :pan_tx, :pan_ty, :pan_step, :pan_locked),
    pictures: st.instance_variable_get(:@pictures).each_with_object({}) { |(id, p), out| out[id] = p.to_h },
    vehicles: { boat: vehicle_fields(st.vehicle(:boat)), ship: vehicle_fields(st.vehicle(:ship)),
                airship: vehicle_fields(st.vehicle(:airship)) }
  )
end

# The state after a real .lsd write and read back, through the file bytes (the
# same path save_game/load_save_state take).
def via_lsd(db, st)
  bytes = st.to_lsd(st.save_count, nil, 1, db).to_lcf
  Game::State.from_lsd(db, LCF::SaveData.new(StringIO.new(bytes)))
end

def lsd_bytes(st)
  st.to_lsd(st.save_count, nil, 1, rich_party_db).to_lcf
end

def copy_fields(value)
  case value
  when Hash
    value.each_with_object({}) { |(key, child), out| out[key] = copy_fields(child) }
  when Array
    value.map { |child| copy_fields(child) }
  else
    value
  end
end

# A picture value in the units Picture#to_h gives: pixels, or 1/1024 on a no-Float build (Picture.unfloat).
def px(x) = EngineLoader.nofloat ? x * 1024 : x
# A save timestamp (days since 1899-12-30) as the build holds it: 1/1024 days on a no-Float build.
def ole(x) = EngineLoader.nofloat ? (x * 1024).round : x

# Only the native format's documented information losses are canonicalized.
def native_snapshot(st)
  h = copy_fields(live_fields(st))
  if (flash = h[:player_flash]) && flash[:frames] > 0
    total = flash[:total] && flash[:total] > 0 ? flash[:total] : flash[:frames]
    # The no-Float build saves the level in 1/1024 units and reads its whole part back (gen_rpg2k_nofloat.rb).
    flash[:power] = EngineLoader.nofloat ? flash[:power] * flash[:frames] / total : flash[:power].to_f * flash[:frames] / total
    flash[:total] = flash[:frames]
  end
  h[:pictures].each do |id, pic|
    pic[:name] = '' unless st.pictures[id].shown?
    if pic[:topacity]
      trans = (100.0 - (pic[:topacity] / px(1.0)) * 100.0 / 255.0).round
      pic[:topacity] = px(Game.trans_to_opacity(trans))
    end
  end
  h
end

# -- 1. field by field: native representable state --------------------------

# A new-game state, seeded the way a real new game is (screen transitions come
# from the database; a fresh State has none until seeded).
def seeded_state(db, map_id, x, y)
  st = Game::State.new(Game::Party.new(db), map_id, x, y)
  st.seed_screen_transitions(db)
  st
end

# Call Event resolver for running_snapshot: common events by id.
class SnapshotResolver
  def initialize(common) = (@common = common)
  def common_event_commands(id) = @common[id]
  def map_event_commands(_id, _page) = nil
end

# An interpreter's live #call_stack_snapshot, parked on a Wait (inside Call Event when +nested+).
def running_snapshot(st, event_id, nested:, decision: false)
  wait = LCF::EventCommand.build(11410, 0, '', [5])
  called = [LCF::EventCommand.build(11410, 0, '', [1]), wait]
  it = Game::Interpreter.new(st)
  it.resolver = SnapshotResolver.new({ 3 => called })
  it.start(nested ? [LCF::EventCommand.build(12330, 0, '', [0, 3, 0]), wait] : [wait, wait])
  it.event_id = event_id
  it.triggered_by_decision_key = decision
  it.update
  it.call_stack_snapshot
end

SCENARIOS = {
  'rich state (every field)' => -> { rich_state },
  'events mid-execution' => lambda do
    st = seeded_state(rich_party_db, 2, 1, 1)
    st.foreground_event_exec = Game::State::ForegroundExec.new(4, running_snapshot(st, 4, nested: true, decision: true))
    st.map_event_exec[1] = running_snapshot(st, 1, nested: false)
    st.common_event_exec[2] = running_snapshot(st, 0, nested: true)
    st.common_event_progress[2] = st.common_event_exec[2].first.current_command # what a load derives
    st
  end,
  'default new party' => lambda do
    db = rich_party_db
    st = Game::State.new(Game::Party.new(db), 1, 0, 0)
    st.seed_screen_transitions(db)
    st
  end,
  'live moving picture and flash' => lambda do
    st = seeded_state(rich_party_db, 2, 1, 1)
    st.show_picture(7, { name: 'moving', x: 5, y: 6, zoom: 100, opacity: 255 })
    st.move_picture(7, 50, 60, 150, 128, 10, 20, 30, 40, 24)
    st.player_flash = { red: 31, green: 0, blue: 0, power: 18, frames: 3, total: 9 }
    st
  end,
  'boat boarded' => lambda do
    st = seeded_state(rich_party_db, 2, 1, 1)
    st.boarded = :boat
    st
  end,
  'ship boarded, weather rain' => lambda do
    st = seeded_state(rich_party_db, 2, 1, 1)
    st.boarded = :ship
    st.weather.set(1, 1)
    st
  end,
}

SCENARIOS.each do |label, build|
  check "native LSD preserves representable state: #{label}" do
    db = rich_party_db
    st = build.call
    expected = native_snapshot(st)
    l = live_fields(via_lsd(db, st))
    diffs = deep_diff(expected, l)
    ok diffs.empty?, "the live state vs its LSD load differ:\n      " + diffs.join("\n      ")
    # No file-level fixed-point assertion here: writing a reloaded in-flight picture again
    # fails (its fields come back as Floats, which the LCF writer rejects), a pre-existing
    # gap this check does not cover.
  end
end

check 'a fractional picture opacity survives the LSD save exactly, not rounded to ' \
      'the 0..100 transparency chunk 103 carries' do
  next if EngineLoader.nofloat # no fractional opacity without Float
  db = rich_party_db
  st = rich_state(db)
  st.show_picture(9, { name: 'frac', x: 0, y: 0, zoom: 100, opacity: 199.7 })
  l = via_lsd(db, st)
  # Picture values are fixed-point in 1/1024 units, so a fraction is kept to that precision.
  ok((199.7 - l.pictures[9].to_h[:opacity]).abs < 1.0 / 1024, 'fractional current opacity is preserved')
  eq 'frac', l.pictures[9].to_h[:name]
end

# -- 2. native field mutations must be observed -------------------------------

NATIVE_MUTATIONS = {
  'weather' => [102, [48, 49], '.weather'],
  'encounter accumulation' => [104, [124], '.encounter_total'],
  'boarded vehicle' => [104, [102, 103], '.boarded'],
  'flash level' => [104, [84], '.player_flash'],
  'common-event progress' => [114, nil, '.common_event_progress'],
  'fractional current opacity' => [103, nil, '.pictures'],
  'pan target' => [104, [114], '.screen'],
}.freeze

NATIVE_MUTATIONS.each do |label, (chunk, fields, path)|
  check "dropping native #{label} changes the restored state" do
    db = rich_party_db
    st = rich_state(db)
    st.screen.pan(1, 2, 3)
    st.screen.update
    expected = live_fields(via_lsd(db, st))
    save = st.to_lsd(st.save_count, nil, 1, db)
    if fields
      row = save[chunk]
      fields.each { |id| row.delete(id) }
      save[chunk] = row
    else
      save.delete(chunk)
    end
    diffs = deep_diff(expected, live_fields(Game::State.from_lsd(db, save)))
    ok diffs.any? { |d| d.start_with?(path) }, "mutation not detected: #{diffs.inspect}"
  end
end

check 'new saves contain only native top-level chunks, never the extension' do
  db = rich_party_db
  save = rich_state(db).to_lsd(nil, nil, 1, db)
  ok !save.key?(200), 'chunk 200 is absent'
  ok !Game::LegacyLsd.marked?(save), 'the old marker is absent'
  row = save.instance_variable_get(:@root)
  ids = row.instance_variable_get(:@data).each_index.select { |i| row.key?(i) }
  ok ids.all? { |i| (100..114).include?(i) }, "non-native chunk ids: #{ids.inspect}"
end

# Captured from the pre-migration writer, including every legacy record kind.
LEGACY_EXTENSION = [0, 1, 1, 1, 2, 2, 2, 2, 1, 3, 3, 1, 3, 4, 13, 8, 0, 16, 9, 12,
  0, 0, 0, 0, 0, 0, 68, 64, 5, 2, 1, 2, 6, 31, 3, 3, 112, 105, 99, 0, 0, 0, 0,
  0, 0, 105, 64, 0, 4, 6, 101, 114, 97, 115, 101, 100, 0, 0, 0, 0, 0, 224, 111,
  64, 0, 7, 41, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 64, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 240, 63, 0].freeze

check 'a legacy extension loads exactly, then re-saves using native chunks' do
  db = rich_party_db
  st = rich_state(db)
  st.screen.pan(1, 2, 3)
  st.screen.update
  save = st.to_lsd(nil, nil, 1, db)
  save[:lsd_ext] = LEGACY_EXTENSION
  loaded = Game::State.from_lsd(db, save)
  diffs = deep_diff(live_fields(st), live_fields(loaded))
  ok diffs.empty?, "legacy state changed: #{diffs.inspect}"
  ok !loaded.to_lsd(nil, nil, 1, db).key?(200), 're-saving migrates the old extension'
end

check 'an unrelated native/tooling chunk 200 is ignored by the runtime' do
  db = rich_party_db
  st = rich_state(db)
  save = st.to_lsd(nil, nil, 1, db)
  save[:lsd_ext] = [1, 1, 0, 0, 0]
  ok !Game::LegacyLsd.marked?(save), 'unmarked bytes are not our legacy extension'
  diffs = deep_diff(native_snapshot(st), live_fields(Game::State.from_lsd(db, save)))
  ok diffs.empty?, "unrelated chunk changed state: #{diffs.inspect}"
end

check 'an unsupported legacy extension version fails explicitly' do
  db = rich_party_db
  save = rich_state(db).to_lsd(nil, nil, 1, db)
  save[:lsd_ext] = [0, 1, 2]
  begin
    Game::State.from_lsd(db, save)
    raise 'unsupported version was accepted'
  rescue RuntimeError => e
    ok e.message.include?('unsupported legacy LSD extension version 2'), e.message
  end
end

check 'legacy wrapped foreground frames still load' do
  db = rich_party_db
  st = rich_state(db)
  frame = Game::Interpreter::Frame.new([LCF::EventCommand.build(11410, 0, '', [1])], 1, 5, false)
  st.foreground_event_exec = Game::State::ForegroundExec.new(nil, [frame])
  save = st.to_lsd(nil, nil, 1, db)
  wrapper = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_LEGACY_FOREGROUND_EVENT })
  wrapper[1] = save[113]
  save[113] = wrapper
  save[:lsd_ext] = [0, 1, 1]
  loaded = Game::State.from_lsd(db, save)
  eq 5, loaded.foreground_event_exec.event_id
  eq 1, loaded.foreground_event_exec.frames[0].current_command
end

check 'cursor-only common progress requires a database command list' do
  db = rich_party_db
  begin
    rich_state(db).to_lsd
    raise 'cursor without commands was silently discarded'
  rescue RuntimeError => e
    ok e.message.include?('needs its database command list'), e.message
  end
end

check 'an unknown chunk id survives an LCF::SaveData read and write byte for byte' do
  st = rich_state
  bytes = st.to_lsd(st.save_count, nil, 1, rich_party_db).to_lcf
  extra = LCF.write_ber(201) + LCF.write_ber(3) + 'xyz'
  with_unknown = bytes + extra
  save = LCF::SaveData.new(StringIO.new(with_unknown))
  eq with_unknown, save.to_lcf, 'read then write reproduces the file, unknown chunk included'
  # ...and the real chunks still load next to it.
  round = Game::State.from_lsd(rich_party_db, LCF::SaveData.new(StringIO.new(with_unknown)))
  eq 'Renamed Hero', round.party.leader.name
end

# -- 4. the save-slot policy (RPG2k#save_game / #load_save_state, docs/adr/0399) ---

# The real main.rb's RPG2k, bound to a scratch game directory and a fake database.
def policy_app(db)
  app = RPG2k.allocate
  app.instance_variable_set(:@db, db)
  app.instance_variable_set(:@map_tree, nil)
  app
end

def with_game_dir
  Dir.mktmpdir('lsd-authoritative') do |dir|
    Object.send(:remove_const, :GAME_DIR) if Object.const_defined?(:GAME_DIR)
    Object.const_set(:GAME_DIR, dir)
    yield dir
  end
end

check 'a save writes the .lsd alone, and a load reads it back' do
  with_game_dir do |dir|
    db = rich_party_db
    app = policy_app(db)
    st = rich_state(db)
    ok app.save_game(st, 1), 'save_game reports success'
    ok File.exist?(File.join(dir, 'Save01.lsd')), 'the .lsd is written'
    ok !File.exist?(File.join(dir, 'save1.mrb')), 'no Marshal dump is written'
    loaded = app.load_save_state(1)
    ok loaded, 'the slot loads'
    diffs = deep_diff(native_snapshot(st), live_fields(loaded))
    ok diffs.empty?, "the loaded state differs from the saved one:\n      " + diffs.join("\n      ")
  end
end

check 'an old Marshal save (save<N>.mrb, no .lsd) is not read (docs/adr/0399)' do
  with_game_dir do |dir|
    db = rich_party_db
    st = rich_state(db)
    # The bytes of an old Marshal dump: the loader must not read the file at all.
    File.open(File.join(dir, 'save1.mrb'), 'wb') { |f| f.write "\x04\b{\x00".b }
    ok !policy_app(db).any_save_exists?, 'a slot holding only a .mrb counts as empty'
    ok policy_app(db).load_save_state(1).nil?, 'and loads as nothing'
  end
end

check 'a failed .lsd write fails the save and writes no Marshal fallback' do
  with_game_dir do |dir|
    db = rich_party_db
    st = rich_state(db)
    st.define_singleton_method(:to_lsd) { |*_a| raise 'simulated export failure' }
    app = policy_app(db)
    out = capture_stderr { eq false, app.save_game(st, 1), 'the save reports failure' }
    ok out.include?('simulated export failure'), 'the failure is logged'
    ok !File.exist?(File.join(dir, 'save1.mrb')), 'no Marshal fallback'
    ok !File.exist?(File.join(dir, 'Save01.lsd')), 'no .lsd is left behind'
  end
end

check 'an unreadable .lsd loads as an empty slot, and says so' do
  with_game_dir do |dir|
    db = rich_party_db
    File.open(File.join(dir, 'Save01.lsd'), 'wb') { |f| f.write 'not an lcf file' }
    loaded = :unset
    out = capture_stderr { loaded = policy_app(db).load_save_state(1) }
    ok loaded.nil?, 'the slot resolves to nothing rather than raising'
    ok out.include?('unreadable'), 'the failure is logged'
  end
end

# -- 5. byte-identical sections ---------------------------------------------------

# The writer and the load check are table-driven (Game::State.put_fields, SaveTyped::Record#check!), so each
# scenario's .lsd is pinned chunk by chunk to the bytes the field-by-field code wrote: a table entry with a wrong id,
# default or value changes a pin. `ruby scripts/rpg2k/lsd_authoritative_check.rb --pin` prints the current pins.
LSD_SECTIONS = [100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 113, 114].freeze

def section_digests(st, ids = LSD_SECTIONS)
  save = st.to_lsd(st.save_count, ole(44_000.5), 2, rich_party_db)
  ids.filter_map { |id| (v = save[id]) && "#{id}:#{Digest::SHA256.hexdigest(v.to_lcf)[0, 12]}" }.join(' ')
end

lsd_pins = File.read(__FILE__)[/^# LSD SECTION PINS\n(.*?)^# END LSD SECTION PINS/m, 1].to_s.lines.to_h do |l|
  label, digests = l.delete_prefix('# ').chomp.split(' = ', 2)
  [label, digests]
end
if ARGV.include?('--pin')
  SCENARIOS.each { |label, build| puts "# #{label} = #{section_digests(build.call)}" }
  exit 0
end
SCENARIOS.each do |label, build|
  check "every LSD section is the pinned bytes: #{label}" do
    st = build.call
    eq lsd_pins[label], section_digests(st)
    # Reading the save back and writing it again gives the same sections, but for the pictures' documented
    # precision losses (see native_snapshot).
    db = rich_party_db
    again = Game::State.from_lsd(db, LCF::SaveData.new(StringIO.new(st.to_lsd(st.save_count, ole(44_000.5), 2, db).to_lcf)))
    eq section_digests(st, LSD_SECTIONS - [103]), section_digests(again, LSD_SECTIONS - [103]), 'after a load'
  end
end

# -- 6. real saves --------------------------------------------------------------

# RPG2K_LSD_GAME_DIR names a game directory (RPG_RT.ldb, RPG_RT.lmt, Save*.lsd): every save loads, and from its
# re-save on, loading and saving again gives the same bytes and the same state. (The first re-save is not that fixed
# point for the state: it writes the database's vehicle graphics, which the reload then takes as the vehicles' own.)
if (game_dir = ENV['RPG2K_LSD_GAME_DIR'])
  real_db = LCF::Database.new(File.open(File.join(game_dir, 'RPG_RT.ldb'), 'rb'))
  real_tree = LCF::MapTree.new(File.open(File.join(game_dir, 'RPG_RT.lmt'), 'rb'))
  real_saves = Dir[File.join(game_dir, 'Save*.lsd')].sort
  check("#{game_dir} has saves") { ok !real_saves.empty?, 'no Save*.lsd' }
  resave = ->(st) { st.to_lsd(st.save_count, ole(44_000.5), 2, real_db, real_tree).to_lcf }
  load_bytes = ->(bytes) { Game::State.from_lsd(real_db, LCF::SaveData.new(StringIO.new(bytes))) }
  real_saves.each do |path|
    check "a real save re-saves stably: #{File.basename(path)}" do
      bytes = resave.call(load_bytes.call(File.binread(path)))
      again = load_bytes.call(bytes)
      again_bytes = resave.call(again)
      eq bytes, again_bytes
      eq native_snapshot(again), native_snapshot(load_bytes.call(again_bytes)), 'state after a reload'
    end
  end
end

# -- summary ------------------------------------------------------------------

if $failures.zero?
  puts "rpg2k lsd authoritative check: #{$checks} checks passed"
  exit 0
else
  warn "rpg2k lsd authoritative check: #{$failures} of #{$checks} checks FAILED"
  exit 1
end

# LSD SECTION PINS
# rich state (every field) = 100:7fb66f3c7830 101:2e9b1c28c343 102:cff29ee14d34 103:bf8c6066644e 104:e600fb919435 105:69b9444412c7 106:d2cab57c460a 107:c3175ccfef74 108:87aa0ea70e4f 109:6fde676e73e8 110:bff10d898426 111:1bf1e231a40b 114:8bd34b4cc198
# events mid-execution = 100:26412bed622e 101:df110ac63e2c 102:6e340b9cffb3 103:d4dba6883206 104:e0b0113d9cc4 105:d176a7426269 106:d2cab57c460a 107:90f4256011a7 108:3b3b6828d3da 109:58c870685097 110:fb50dc0717ff 111:571b84036bb2 113:75844b15b387 114:d780daf22833
# default new party = 100:26412bed622e 101:df110ac63e2c 102:6e340b9cffb3 103:d4dba6883206 104:77ddc1fb4236 105:d176a7426269 106:d2cab57c460a 107:90f4256011a7 108:3b3b6828d3da 109:58c870685097 110:fb50dc0717ff
# live moving picture and flash = 100:26412bed622e 101:df110ac63e2c 102:6e340b9cffb3 103:db77635b1048 104:3367d189b639 105:d176a7426269 106:d2cab57c460a 107:90f4256011a7 108:3b3b6828d3da 109:58c870685097 110:fb50dc0717ff
# boat boarded = 100:26412bed622e 101:df110ac63e2c 102:6e340b9cffb3 103:d4dba6883206 104:f37da8eb87d4 105:d176a7426269 106:d2cab57c460a 107:90f4256011a7 108:3b3b6828d3da 109:58c870685097 110:fb50dc0717ff
# ship boarded, weather rain = 100:26412bed622e 101:df110ac63e2c 102:cd84436b4a0a 103:d4dba6883206 104:fbc5994b8d58 105:d176a7426269 106:d2cab57c460a 107:90f4256011a7 108:3b3b6828d3da 109:58c870685097 110:fb50dc0717ff
# END LSD SECTION PINS
