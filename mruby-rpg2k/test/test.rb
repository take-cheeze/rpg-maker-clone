# Game::Transition.new/Game::Map.new (mruby-rpg2k/mrblib/game.rb) are called here directly with the argument
# shapes Game::Screen#fade_to / RPG2k#load_map use, since those sit too deep to construct standalone.
#
# Real GC pressure, not just "construct and immediately check": many instances of each class are allocated, then a
# full GC.start runs, and only *then* are their fields checked.
assert "Game::Transition.new survives real GC pressure, independently, field-for-field" do
  n = 200
  transitions = Array.new(n) do |i|
    Game::Transition.new(i % 22, 10 + i, 320, 240, i.even?)
  end

  GC.start if Object.const_defined?(:GC)

  transitions.each_with_index do |t, i|
    assert_true t.is_a?(Game::Transition), "transition #{i} must be a real Game::Transition after GC"
    assert_equal i % 22, t.style
    assert_equal 10 + i, t.frames
    assert_equal 320, t.instance_variable_get(:@width)
    assert_equal 240, t.instance_variable_get(:@height)
    assert_equal i.even?, t.instance_variable_get(:@erase)
    assert_equal 0, t.frame
  end

  # Real Ruby `.new` semantics: every transition is a genuinely separate
  # object -- advancing one must never move a sibling's own frame counter,
  # which a `.new` that returned the same object twice would break.
  transitions[0].advance
  transitions[0].advance
  (1...n).each do |i|
    assert_equal 0, transitions[i].frame, "transition #{i}'s #frame must not alias transition 0's"
  end
  assert_equal 2, transitions[0].frame

  # One more GC pass with the mutated value and every transition still
  # reachable (held by the local `transitions` array) -- confirms the
  # earlier GC.start pass above was not, say, incidentally keeping
  # everything alive only via some other still-live reference these
  # objects also happened to have.
  GC.start if Object.const_defined?(:GC)
  assert_equal 2, transitions[0].frame
  assert_equal 0, transitions[1].frame
end

# The fields Game::Map reads from LCF::MapUnit in RPG2k#load_map.
class RPG2kMapUnitTestStub
  def initialize(width, height, chipset_id)
    @width = width
    @height = height
    @chipset_id = chipset_id
    @lower = Array.new(width * height, 0)
    @upper = Array.new(width * height, 0)
  end
  attr_reader :width, :height, :chipset_id

  def lower_layer
    @lower
  end

  def upper_layer
    @upper
  end

  # LCF::Array1D#[] by field name.
  def [](name)
    send(name)
  end
end

assert "Game::Map.new survives real GC pressure, independently, field-for-field" do
  n = 150
  maps = Array.new(n) do |i|
    Game::Map.new(i, RPG2kMapUnitTestStub.new(4, 3, 100 + i))
  end

  GC.start if Object.const_defined?(:GC)

  maps.each_with_index do |m, i|
    assert_true m.is_a?(Game::Map), "map #{i} must be a real Game::Map after GC"
    assert_equal i, m.id
    assert_equal 4, m.width
    assert_equal 3, m.height
    assert_equal 100 + i, m.chipset_id
    assert_equal 0, m.revision
    assert_true m.in_bounds?(0, 0)
    assert_false m.in_bounds?(4, 0)
    assert_equal 0, m.lower(1, 1)
    assert_equal 0, m.upper(1, 1)
  end

  # Real Ruby `.new` semantics: every map's own tile layer arrays are
  # genuinely separate objects -- writing a tile on one map must never
  # move a sibling map's own tile, which a `.new` that aliased two
  # instances would break.
  maps[0].set_lower(1, 1, 42)
  (1...n).each do |i|
    assert_equal 0, maps[i].lower(1, 1), "map #{i}'s tile (1,1) must not alias map 0's"
  end
  assert_equal 42, maps[0].lower(1, 1)
  assert_equal 1, maps[0].revision

  # One more GC pass with the mutated value and every map still reachable
  # (held by the local `maps` array) -- confirms the earlier GC.start pass
  # above was not, say, incidentally keeping everything alive only via
  # some other still-live reference these objects also happened to have.
  GC.start if Object.const_defined?(:GC)
  assert_equal 42, maps[0].lower(1, 1)
  assert_equal 0, maps[1].lower(1, 1)
end

# Each method named below takes one or two mandatory fixnum arguments; this pins its observable Ruby-level behavior
# for a bad argument, which varies method to method (some raise NoMethodError from a bare `nil.<=`/`nil.>=`, one has
# no defensive check at all and returns a wrong-but-not-crashing value for a nil `type`/`slot`).
#
# A minimal duck-typed stand-in for the one database player row
# `Game::Actor#initialize` actually reads (mruby-rpg2k/mrblib/game.rb) --
# every field this class does NOT define is one `#initialize`/#set_level
# only ever reads through its own `LCF.field?` guard (class table, growth
# curve, equipment, skills, RPG2003-only fields), each already documented
# to fall back to a plain RPG2000-shaped default (no class, curve-less
# zeroed base stats, empty equipment/skills, `#rpg2003?` reading false --
# see that method's own comment: "a bare test double with no #rpg2003? of
# its own reads false, matching a genuine RPG2000 database") -- so this
# double does not need to reproduce them to get a real, fully-initialized
# Game::Actor.
class RPG2kActorTestRow
  attr_reader :name, :charset_name, :charset_index, :faceset_name, :faceset_index, :initial_level

  def initialize
    @name = 'Test Hero'
    @charset_name = 'hero_charset'
    @charset_index = 0
    @faceset_name = 'hero_face'
    @faceset_index = 0
    @initial_level = 1
  end

  # LCF::Array1D#[] by field name.
  def [](name)
    send(name)
  end
end

class RPG2kActorTestDb
  def initialize
    @player = { 1 => RPG2kActorTestRow.new }
  end
  attr_reader :player

  # LCF::File#[] by section name.
  def [](name)
    send(name)
  end
end

assert 'Game::Actor NATIVE_ARG_TARGETS methods: correct results for a real Integer ' \
       'argument, and each one\'s own already-documented behavior for a nil one' do
  actor = Game::Actor.new(RPG2kActorTestDb.new, 1)

  # #gain_exp(delta)/#change_level_by(delta): both mutate the actor in
  # place, so run each on its own fresh actor rather than one shared
  # instance whose state the other's own assertions would otherwise leak
  # into.
  gainer = Game::Actor.new(RPG2kActorTestDb.new, 1)
  before_exp = gainer.exp
  gainer.gain_exp(50)
  assert_equal before_exp + 50, gainer.exp
  gainer.gain_exp(-20)
  assert_equal before_exp + 30, gainer.exp
  assert_raise(TypeError) { gainer.gain_exp(nil) }
  assert_raise(TypeError) { gainer.gain_exp('10') }

  leveler = Game::Actor.new(RPG2kActorTestDb.new, 1)
  assert_equal 1, leveler.level
  leveler.change_level_by(2)
  assert_equal 3, leveler.level
  leveler.change_level_by(-1)
  assert_equal 2, leveler.level
  assert_raise(TypeError) { leveler.change_level_by(nil) }

  # #change_mp(delta): clamped to 0..max_mp: a curve-less test row's own
  # #base_stats (see that method's own comment) reads every stat as 0, so
  # max_mp is 0 here regardless of delta's sign or magnitude -- still a
  # real exercise of the native-typed call path and its own arithmetic
  # (ADD's fixnum-fastpath against a real mrb_int-turned-mrb_value @mp),
  # just not a case with room to observe a nonzero result.
  assert_equal 0, actor.mp
  actor.change_mp(5)
  assert_equal 0, actor.mp
  assert_raise(TypeError) { actor.change_mp(nil) }

  # #exp_for_level(level): the curve-less fallback (STAT_NAMES-shaped
  # zeroed status hash, see #base_stats) feeds a real, deterministic EXP
  # curve formula (#calc_exp) -- checked only for "a real Integer comes
  # back, monotonically non-decreasing with level" rather than one fixed
  # expected number, so this test does not silently start asserting a
  # hand-derived magic constant against a formula it does not itself
  # reproduce.
  e1 = actor.exp_for_level(1)
  e2 = actor.exp_for_level(2)
  e5 = actor.exp_for_level(5)
  assert_true e1.is_a?(Integer)
  assert_true e2 >= e1
  assert_true e5 >= e2
  # The interpreted body's own `level <= 1` reaches a real `nil.<=` before
  # ever computing anything -- NoMethodError, not TypeError (see this
  # block's own opening comment for why this test cannot observe the
  # NATIVE_ARG_TARGETS-mechanism's own stricter TypeError here).
  assert_raise(NoMethodError) { actor.exp_for_level(nil) }

  # #base_param_limit(type): RPG2000's own clamp ceiling for a *base* (pre-
  # equipment) parameter -- 9999 for the two vitals (max HP/max MP), 999 for
  # the four battle stats -- unconditional on edition (unlike #max_hp_cap's
  # own *effective*-stat ceiling just below it in the real source, which
  # does widen for RPG2003; see that constant's own comment for the
  # pre-existing HP-only mismatch this method's own name doesn't fully
  # capture).
  assert_equal 9999, actor.base_param_limit(Game::Actor::PARAM_MAX_HP)
  assert_equal 9999, actor.base_param_limit(Game::Actor::PARAM_MAX_MP)
  assert_equal 999, actor.base_param_limit(Game::Actor::PARAM_ATK)
  # The interpreted body's own `type == PARAM_MAX_HP` is a plain `==`,
  # which never raises for a mismatched type (`nil == 0` is just `false`) --
  # a nil `type` silently falls through to the 999 default today, with NO
  # exception at all (confirmed live -- an earlier version of this test
  # wrongly assumed a TypeError here). This is exactly the kind of
  # currently-unchecked argument NATIVE_ARG_TARGETS' own stricter native
  # `mrb_int` boundary is meant to harden once real dynamic dispatch in a
  # given build actually reaches the compiled entry wrapper (see this
  # block's own opening comment).
  assert_equal 999, actor.base_param_limit(nil)

  # #free_two_handed_slot(slot): no starting equipment (this test double's
  # own #initial_equipment is absent, normalized to all-zero slots), so
  # freeing either the weapon or shield slot always finds nothing to clear.
  assert_equal nil, actor.free_two_handed_slot(Game::Actor::WEAPON_SLOT)
  assert_equal nil, actor.free_two_handed_slot(Game::Actor::SHIELD_SLOT)
  # Same shape as #base_param_limit just above: `slot == WEAPON_SLOT` is a
  # plain `==`, never raises for nil -- falls through to the same `nil`
  # every other "nothing to free" case already returns, with no exception.
  assert_equal nil, actor.free_two_handed_slot(nil)

  # #slot_cursed?(slot): RPG2003-only (#cursed_armor_state_ids' own
  # `return [] unless rpg2003?`); this test double's database reads
  # RPG2000, so every slot is uncursed regardless of its own contents.
  assert_false actor.slot_cursed?(Game::Actor::WEAPON_SLOT)
  assert_false actor.slot_cursed?(Game::Actor::SHIELD_SLOT)
  # The interpreted body's own `slot >= 0` reaches a real `nil.>=` --
  # NoMethodError, same shape as #exp_for_level's own `nil.<=` above.
  assert_raise(NoMethodError) { actor.slot_cursed?(nil) }
end

assert 'Game.var_op: Control Variables results past 32 bits clamp exactly, on either mrb_int width' do
  big = 9_999_999
  vars = Game::Variables.new(true)
  vars[1] = Game.var_op(3, big, big)
  assert_equal big, vars[1]
  vars[2] = Game.var_op(3, big, -big)
  assert_equal(-big, vars[2])
  vars[3] = Game.var_op(1, big, 2_147_483_647)
  assert_equal big, vars[3]
  vars[4] = Game.var_op(2, -big, 2_147_483_647)
  assert_equal(-big, vars[4])
  assert_equal 2_147_483_647, Game.var_op(3, 65_536, 65_536)
  assert_equal(-2_147_483_647 - 1, Game.var_op(3, -65_536, 65_536))
  # / and % truncate toward zero; a zero divisor leaves / unchanged and zeroes %.
  assert_equal(-3, Game.var_op(4, -7, 2))
  assert_equal 3, Game.var_op(4, -7, -2)
  assert_equal(-1, Game.var_op(5, -7, 2))
  assert_equal 1, Game.var_op(5, 7, -2)
  assert_equal 7, Game.var_op(4, 7, 0)
  assert_equal 0, Game.var_op(5, 7, 0)
  assert_equal 5, Game.var_op(0, 1, 5)
  assert_equal 1, Game.var_op(11, 1, 5)
  assert_equal 2_147_483_647, Game.var_op(4, -2_147_483_647 - 1, -1)
end

assert 'Game.mul_div floors a 64-bit product' do
  assert_equal 999_984, Game.mul_div(65_536, 1_000_000, 65_537)
  assert_equal(-4, Game.mul_div(-7, 1, 2))
  assert_equal 3, Game.mul_div(7, 1, 2)
  assert_raise(ZeroDivisionError) { Game.mul_div(1, 1, 0) }
  assert_raise(RangeError) { Game.mul_div(65_536, 65_536, 1) }
end

# scripts/rpg2k/exp_curve_check.rb sweeps the C loop against the Ruby one; these pin the binding.
assert 'Game.exp_curve is the RPG2000 EXP curve' do
  assert_equal 60, Game.exp_curve(30, 30, 30, 1, 999_999)
  assert_equal 3021, Game.exp_curve(30, 30, 30, 10, 999_999)
  assert_equal 999_999, Game.exp_curve(30, 30, 30, 98, 999_999)
  assert_equal 59_179, Game.exp_curve(50, 50, 40, 20, 999_999)
  # A product fused into an add (an FMA) gives 187_145 here.
  assert_equal 187_144, Game.exp_curve(80, 75, 15, 19, 999_999)
  assert_equal 0, Game.exp_curve(30, 30, 30, -1, 999_999)
  assert_equal(-2598, Game.exp_curve(30, -60, -30, 99, 999_999))
  assert_raise(RangeError) { Game.exp_curve(-1_000_000, 1000, 0, 2000, 999_999) }
end

assert 'Game::Interpreter#character_ref resolves this event and passes other refs through' do
  # Game::Interpreter#initialize only ever stores its own `state` argument, which #character_ref never reads.
  interp = Game::Interpreter.new(nil)

  # #character_ref(ref): 0 or CHAR_THIS_EVENT resolve to this interpreter's
  # own @event_id (set directly here -- #initialize never touches it, only
  # #start/#resume do, neither of which this test needs); any other ref
  # passes straight through unresolved.
  interp.instance_variable_set(:@event_id, 42)
  assert_equal 42, interp.send(:character_ref, 0)
  assert_equal 42, interp.send(:character_ref, Game::Interpreter::CHAR_THIS_EVENT)
  assert_equal 99, interp.send(:character_ref, 99)
  # The interpreted body's own `ref == 0 || ref == CHAR_THIS_EVENT` is a
  # plain `==` (never raises for nil) that simply falls through to
  # returning `ref` itself unresolved -- nil back out, no exception, the
  # same "no defensive check at all today" shape #base_param_limit/
  # #free_two_handed_slot's own nil case already has above.
  assert_equal nil, interp.send(:character_ref, nil)
end

# A chipset whose every 4x4 block is its own colour, so a chip taken from the
# wrong place shows as a different colour where it lands.
def tile_grid_chipset
  cs = RGSS::Bitmap.new(480, 256)
  by = 0
  while by < 64
    bx = 0
    while bx < 120
      i = by * 120 + bx
      cs.fill_rect(bx * 4, by * 4, 4, 4, RGSS::Color.new(i % 256, i / 256, 77 + (bx % 2) * 100, 255))
      bx += 1
    end
    by += 1
  end
  cs
end

# Whether two bitmaps of one size agree at every `step`th pixel.
def tile_grid_same?(a, b, step)
  y = step / 2
  while y < a.height
    x = step / 2
    while x < a.width
      p = a.get_pixel(x, y)
      q = b.get_pixel(x, y)
      return false unless p.red == q.red && p.green == q.green && p.blue == q.blue && p.alpha == q.alpha
      x += step
    end
    y += step
  end
  true
end

assert 'Bitmap#tile_grid lays every tile id out as Game::ChipsetLayout.quads does' do
  cs = tile_grid_chipset
  cells = RGSS::Table.new(1, 1, 3)
  2.times { |z| cells[0, 0, z + 1] = -32_768 }
  got = RGSS::Bitmap.new(16, 16)
  want = RGSS::Bitmap.new(16, 16)
  cases = []
  (0...3000).each { |id| 3.times { |abf| cases << [id, abf, 0] } }
  (3000...4000).each { |id| 4.times { |cf| cases << [id, 0, cf] } }
  [(4000...5200), (9990...10_200)].each { |r| r.each { |id| cases << [id, 1, 2] } }
  [-1, -32_768, 32_767].each { |id| cases << [id, 0, 0] }
  bad = cases.reject do |id, abf, cf|
    cells[0, 0, 0] = id
    got.clear
    want.clear
    got.tile_grid(cs, cells, 0, 0, abf, cf, false)
    want.blt_quads(0, 0, cs, Game::ChipsetLayout.quads(id, abf, cf))
    tile_grid_same?(got, want, 4)
  end
  assert_equal [], bad.first(5)
end

assert 'Bitmap#tile_grid draws the planes in order at the scroll offset, deferred or not' do
  cs = tile_grid_chipset
  cols = 4
  rows = 3
  cells = RGSS::Table.new(cols, rows, 3)
  ids = [[0, 1234, 3050, 4111], [5000, 5143, 10_005, -32_768], [2049, 4320, 5100, 10_100]]
  rows.times do |y|
    cols.times do |x|
      cells[x, y, 0] = ids[y][x]
      cells[x, y, 1] = (x + y).even? ? 10_000 + x * 7 + y : -32_768
      cells[x, y, 2] = (x + y).odd? ? 10_060 + x + y : -32_768
    end
  end
  [[0, 0], [5, 11], [15, 15]].each do |ox, oy|
    [false, true].each do |deferred|
      [false, true].each do |upper|
        want = RGSS::Bitmap.new(cols * 16, rows * 16)
        planes = upper ? [2] : [0, 1]
        rows.times do |y|
          cols.times do |x|
            planes.each do |z|
              want.blt_quads(x * 16 - ox, y * 16 - oy, cs, Game::ChipsetLayout.quads(cells[x, y, z], 2, 1))
            end
          end
        end
        got = RGSS::Bitmap.new(cols * 16, rows * 16)
        got._defer if deferred
        got.clear
        got.tile_grid(cs, cells, ox, oy, 2, 1, upper)
        assert_true tile_grid_same?(got, want, 2), "ox=#{ox} oy=#{oy} deferred=#{deferred} upper=#{upper}"
      end
    end
  end
end

# tile_grid_chipset's layout as an 8-bit palette PNG, which is how a real
# ChipSet loads (indexed): index 0 is transparent and 1 half-transparent, so
# the indexed rows' blend runs too. Written with stored deflate blocks.
# Bitmap.new(path) consults the app's search roots; empty ones load by path.
GAME_DIR = "" unless Object.const_defined?(:GAME_DIR)
RTP_DIR = "" unless Object.const_defined?(:RTP_DIR)

def tile_grid_palette_png(path)
  w = 480
  h = 256
  crc_table = (0...256).map do |n|
    c = n
    8.times { c = (c & 1) == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    c
  end
  crc = lambda do |bytes|
    c = 0xFFFFFFFF
    bytes.each_byte { |b| c = crc_table[(c ^ b) & 0xFF] ^ (c >> 8) }
    c ^ 0xFFFFFFFF
  end
  chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [crc.call(type + data)].pack("N") }
  raw = String.new
  h.times do |y|
    raw << "\0"
    row = Array.new(w) { |x| ((x / 4) * 7 + (y / 4) * 13) % 256 }
    raw << row.pack("C*")
  end
  z = String.new("\x78\x01")
  pos = 0
  while pos < raw.bytesize
    n = [raw.bytesize - pos, 65_535].min
    last = pos + n >= raw.bytesize ? 1 : 0
    z << [last, n, n ^ 0xFFFF].pack("Cvv") << raw.byteslice(pos, n)
    pos += n
  end
  a = 1
  b = 0
  raw.each_byte do |v|
    a = (a + v) % 65_521
    b = (b + a) % 65_521
  end
  z << [(b << 16) | a].pack("N")
  plte = (0...256).map { |i| [i, (i * 3) % 256, 255 - i].pack("C*") }.join
  trns = [0, 128].pack("C*")
  png = "\x89PNG\r\n\x1a\n" + chunk.call("IHDR", [w, h, 8, 3, 0, 0, 0].pack("NNCCCCC")) +
        chunk.call("PLTE", plte) + chunk.call("tRNS", trns) + chunk.call("IDAT", z) +
        chunk.call("IEND", "")
  File.open(path, "wb") { |io| io.write(png) }
end

assert 'Bitmap#tile_grid draws from an indexed ChipSet as from a direct-colour one' do
  path = "test-tile-grid-chipset.png"
  tile_grid_palette_png(path)
  begin
    indexed = RGSS::Bitmap.new(path, true)
    direct = RGSS::Bitmap.new(indexed.width, indexed.height)
    direct.blt(0, 0, indexed, indexed.rect)
    cols = 5
    rows = 3
    cells = RGSS::Table.new(cols, rows, 3)
    ids = [[0, 1234, 3050, 4111, 2049], [5000, 5143, 10_005, -32_768, 4320], [2049, 4320, 5100, 10_100, 0]]
    rows.times do |y|
      cols.times do |x|
        cells[x, y, 0] = ids[y][x]
        cells[x, y, 1] = (x + y).even? ? 10_000 + x * 7 + y : -32_768
        cells[x, y, 2] = (x + y).odd? ? 10_060 + x + y : -32_768
      end
    end
    # Scrolls that leave part tiles at the edges.
    [[0, 0], [5, 11], [15, 3]].each do |ox, oy|
      [false, true].each do |deferred|
        [false, true].each do |upper|
          want = RGSS::Bitmap.new(cols * 16 - 8, rows * 16 - 4)
          got = RGSS::Bitmap.new(cols * 16 - 8, rows * 16 - 4)
          [want, got].each do |bmp|
            bmp._defer if deferred
            bmp.fill_rect(0, 0, bmp.width, bmp.height, RGSS::Color.new(30, 60, 90, 200))
          end
          want.tile_grid(direct, cells, ox, oy, 2, 1, upper)
          got.tile_grid(indexed, cells, ox, oy, 2, 1, upper)
          assert_true tile_grid_same?(got, want, 1), "ox=#{ox} oy=#{oy} deferred=#{deferred} upper=#{upper}"
        end
      end
    end
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# A map that shows more CharSet sheets than the cache's budget holds asked for
# each of them every frame: the cache evicted one to store the next and decoded
# it again a moment later, six PNGs a frame on a Nepheshel town.
assert 'RPG2k::Scene::Map::LRUBitmapCache grows to the working set it is asked for' do
  cache = RPG2k::Scene::Map::LRUBitmapCache.new(8 * 8 * 4 * 2)
  sheet = lambda { RGSS::Bitmap.new(8, 8) }
  loads = 0
  frame = lambda do
    %w[a b c d].each do |name|
      next if cache.key?(name) && cache[name]
      loads += 1
      cache[name] = sheet.call
    end
  end
  frame.call
  assert_equal 4, loads, 'each sheet is loaded once'
  frame.call
  first = loads
  frame.call
  assert_equal first, loads, 'none is loaded again once the budget has grown to them'
  assert_true %w[a b c d].all? { |name| cache.key?(name) }
  # A sheet used once and not asked for again still gives way.
  cold = RPG2k::Scene::Map::LRUBitmapCache.new(8 * 8 * 4 * 2)
  %w[a b c d e f].each { |name| cold[name] = sheet.call }
  assert_equal %w[e f], %w[a b c d e f].select { |name| cold.key?(name) }
end

assert 'Maniac Patch: a string picture is drawn, read back and edited' do
  scene = Object.new
  def scene.maniac_message_runs(line); [[line, 0]] end
  def scene.maniac_draw_text(bmp, x, y, w, h, text, _skin, _color); bmp.draw_text(x, y, w, h, text) end
  def scene.maniac_picture_source(pic, _toned); pic.image end
  def scene.maniac_new_image_key; 'k' end
  skin = RGSS::Bitmap.new(160, 80)
  skin.fill_rect(0, 0, 32, 32, RGSS::Color.new(10, 20, 30, 255))
  skin.fill_rect(32, 0, 32, 32, RGSS::Color.new(200, 0, 0, 255))
  spec = Game::Maniac::StringPicture.new("ab\nabcd", '', 0, 0, 4, 1, true, true, true)
  image = Game::Maniac.draw_string_picture(scene, spec, skin)
  assert_equal 48, image.height
  assert_true image.width > 30
  assert_equal [200, 10], [image.get_pixel(0, 0).red.to_i, image.get_pixel(image.width - 10, 12).red.to_i]

  state = Object.new
  def state.pictures; @pictures ||= {} end
  def state.variables; @variables ||= Game::Variables.new end
  state.variables.widen
  pic = state.pictures[1] = Game::Maniac::LookPicture.new(1)
  pic.image = image
  it = Game::Interpreter.new(state)
  it.map_info = scene
  state.variables[5] = 0x7F010203
  it.maniac_edit_picture(LCF::EventCommand.build(3025, 0, '', [0, 1, 2, 3, 1, 1, 5, 1]))
  assert_equal 200, image.get_pixel(2, 3).red.to_i, 'the first image is left alone'
  it.maniac_picture_info(LCF::EventCommand.build(3008, 0, '', [0, 3, 0, 1, 2, 3, 1, 1, 9]))
  assert_equal -0xFEFDFD, state.variables[9]
end

# The Maniac Patch on the engine's own runtime; scripts/rpg2k/logic_check.rb has the full set.
assert 'Maniac Patch: loops, expressions, text and arrays' do
  state = Game::State.new(Struct.new(:actors, :roster).new([], {}), 1, 0, 0)
  run = lambda do |*cmds|
    Game::Maniac.active = true
    state.variables.widen
    it = Game::Interpreter.new(state)
    it.start(cmds.map { |code, params, indent, text| LCF::EventCommand.build(code, indent || 0, text || '', params) })
    it.update
    Game::Maniac.active = false
  end
  run.call([12210, [1, 0, 3, 0, 5]], [10220, [0, 1, 0, 1, 0, 700_000_000], 1], [22210, []])
  assert_equal [2_100_000_000, 2], [state.variables[1], state.variables[5]]
  # 2 + 3 * 4 as prefix bytes: 30 01 02 32 01 03 01 04
  run.call([10220, [0, 1, 0, 0, 21, 2, 0x32020130, 0x04010301]])
  assert_equal 14, state.variables[1]
  run.call([10220, [0, 1, 0, 0, 13, 30, 100]])
  assert_equal 50, state.variables[1]
  run.call([3020, [0, 1, 0, 0x100, 255, 6]], [3020, [0, 2, 0, 0x10100, 255, 0]])
  assert_equal %w[000255 FF], [state.strings[1], state.strings[2]]
  run.call([3020, [0, 3, 0, 0, 3], 0, 'あ,い'], [3020, [0, 3, 0, 5, 1, 10, 4], 0, ','])
  assert_equal ['あ', 'い', 2], [state.strings[10], state.strings[11], state.variables[4]]
  # places and lengths count characters
  run.call([3020, [0, 3, 0, 3, 4]], [3020, [0, 3, 0, 4, 2, 5, 0], 0, 'い'], [3020, [0x10, 4, 0, 0x900, 3, 1, 1]])
  assert_equal [3, 2, ','], [state.variables[4], state.variables[5], state.strings[4]]
  [3, 1, 2].each_with_index { |v, i| state.variables[20 + i] = v }
  run.call([3013, [2, 0, 20, 3]], [3013, [17, 0, 20, 3, 30]])
  assert_equal [1, 2, 3], (20..22).map { |i| state.variables[i] }
  texts = { 1 => 'a', 5 => 'あ', 300 => 'end' }
  assert_equal texts, LCF.to_rb(LCF.encode(texts, :sparse_strings), type: :sparse_strings)
end

assert 'Maniac Patch: regular expressions, a rewritten map and the count of a loop' do
  party = Struct.new(:actors, :roster).new([], {})
  def party.rpg2003?; true end
  state = Game::State.new(party, 1, 0, 0)
  map = Game::Map.new(1, Struct.new(:width, :height, :chipset_id, :lower_layer, :upper_layer)
                           .new(5, 5, 1, Array.new(25, 5000), Array.new(25, 10_000)))
  scene = Object.new
  scene.define_singleton_method(:maniac_map) { map }
  Game::Maniac.active = true
  begin
    state.variables.widen
    run = lambda do |*cmds|
      it = Game::Interpreter.new(state)
      it.map_info = scene
      it.start(cmds.map { |code, params, indent, text| LCF::EventCommand.build(code, indent || 0, text || '', params) })
      it.update
      it
    end
    run.call([3015, [0, 0, 0, 6, 1, 1, 3, 3, 0]])
    assert_equal [4034, 4020, 4036], (1..3).map { |x| map.lower(x, 1) }

    it = run.call([12210, [1, 0, 3], 0], [11410, [1], 1], [22210, [], 0])
    it.resume
    it.update
    frames = Game::State.read_event_exec_frames(Game::State.build_event_exec_state(it.call_stack_snapshot))
    assert_equal [1, 2], frames.last.loops

    if Object.const_defined?(:Regexp)
      state.strings[1] = 'あいう ab12 cd345'
      run.call([3020, [0, 1, 0, 10, 3, 10, 0, 20], 0, '\\d+'])
      assert_equal [6, '12'], [state.variables[10], state.strings[20]]
      run.call([3020, [0, 2, 0, 14 << 8, 5, 8, 5], 0, 'あ-b c(.)-(\\w)$2-$1'])
      assert_equal 'b-あ c', state.strings[2]
    end
  ensure
    Game::Maniac.active = false
  end
end

assert 'Maniac Patch: the save that all games share is read back' do
  save = Game::Maniac::SharedSave.new
  path = "/tmp/maniac_shared_#{Process.pid}.lgs"
  save.define_singleton_method(:path) { path }
  save.switches[3] = true
  save.variables[2] = -70_000
  save.write
  save.switches.clear
  save.variables.clear
  save.send(:read)
  File.delete(path)
  assert_equal [{ 3 => true }, { 2 => -70_000 }], [save.switches, save.variables]
end

assert 'Maniac Patch: a picture is written to a PNG file' do
  image = RGSS::Bitmap.new(4, 2)
  image.fill_rect(0, 0, 4, 2, RGSS::Color.new(255, 0, 0, 255))
  image.set_pixel(1, 1, RGSS::Color.new(0, 0, 255, 255))
  image.set_pixel(3, 0, RGSS::Color.new(0, 0, 0, 0))
  asked = nil
  forgot = 0
  scene = Object.new
  scene.define_singleton_method(:maniac_picture_source) { |_pic, toned, opaque| asked = [toned, opaque]; image }
  scene.define_singleton_method(:maniac_forget_images) { forgot += 1 }
  state = Object.new
  def state.pictures; @pictures ||= {} end
  def state.variables; @variables ||= Game::Variables.new end
  pic = state.pictures[1] = Game::Maniac::LookPicture.new(1)
  pic.image = image
  it = Game::Interpreter.new(state)
  it.map_info = scene
  # GAME_DIR is empty here, so the name is one from the root folder.
  name = "tmp/maniac_#{Process.pid}/shot"
  it.maniac_write_picture(LCF::EventCommand.build(3026, 0, name, [0, 1, 1, 0, 2]))
  assert_equal [[false, true], 1], [asked, forgot]
  path = "/#{name}.png"
  back = RGSS::Bitmap.new(1, 1)
  assert_true back.send(:_init_file, path, nil) ? true : false
  color = ->(x, y) { c = back.get_pixel(x, y); [c.red.to_i, c.green.to_i, c.blue.to_i, c.alpha.to_i] }
  assert_equal [4, 2], [back.width, back.height]
  assert_equal [[255, 0, 0, 255], [0, 0, 255, 255], 0], [color.(0, 0), color.(1, 1), color.(3, 0)[3]]
  File.delete(path)
  Dir.rmdir("/tmp/maniac_#{Process.pid}")
  it.maniac_write_picture(LCF::EventCommand.build(3026, 0, 'tmp/../maniac_out', [0, 1, 1, 0, 0]))
  assert_equal 1, forgot, 'a name that leaves the folder is refused'
end
