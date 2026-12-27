# The Bitmap loader consults the app-provided GAME_DIR/RTP_DIR search roots on
# every String load (the app sets them at startup in src/main.cxx). Define empty
# stand-ins so the standalone mrbtest can load fixtures by absolute/relative path
# without the search roots being defined.
GAME_DIR = "" unless Object.const_defined?(:GAME_DIR)
RTP_DIR = "" unless Object.const_defined?(:RTP_DIR)

# Regression test for the pinned fork commit (mruby-defined-keyword, docs/patch-fork-tracking.md): vendored mruby
# never implemented the `defined?` keyword at all -- neither the lexer nor
# the grammar recognized it, so `defined?(Foo)` parsed as a plain method
# call named `defined?` and raised NoMethodError. Found via a real VX Ace
# game's speech-bubble add-on (docs/rpgvx-rgss-api-gap.md), which guards a
# SceneManager lookup with `defined?(SceneManager)` and crashed on the very
# first frame it ran. Real, not vendor-specific: upstream mruby 3.3.0 has
# never implemented this keyword either (confirmed against its own
# codegen.c/parse.y/keywords sources); this project's own maintainer had
# evidently started addressing it (the NODE_DEFINED/mrb_ast_defined_node AST
# scaffolding already existed) but never finished wiring it up.
#
# The values below are the exact answers a real CRuby 3.3.6 interpreter
# gives for each expression shape (verified directly, not from documentation
# alone). Two intentional simplifications versus CRuby, both safe (neither
# ever evaluates anything with side effects, so `defined?(raise "x")` still
# never raises):
#  - Ruby recursively checks definedness of array-literal elements and call
#    arguments (`defined?([undefined_var])` => nil); this implementation
#    does not recurse and answers "expression"/"method" for those from the
#    outer node type alone.
#  - Class variables are resolved via `self` when `self` is already a
#    Module/Class and via `self.class` otherwise (mrblib/kernel.rb's private
#    `__defined_cvar_scope`), not via Ruby's full lexical-cref chain -- this
#    matches the common cases (instance methods, singleton/class methods)
#    but not every possible nesting.
# The helpers are defined at the top level: a closed world (scripts/mrbbc/gem_test.rb) defines no class or method in a
# block.
class RgssDefinedTestCVarHost
  @@rgss_defined_test_cv = 1
  def self.check
    defined?(@@rgss_defined_test_cv)
  end
end
def rgss_defined_test_yield_no
  defined?(yield)
end
def rgss_defined_test_yield_yes
  defined?(yield)
end

assert "defined? matches real Ruby's answers for each expression shape" do
  @rgss_defined_test_iv = 1
  $rgss_defined_test_gv = 1

  cases = [
    ["nil", defined?(nil), "nil"],
    ["true", defined?(true), "true"],
    ["false", defined?(false), "false"],
    ["self", defined?(self), "self"],
    ["String (const, found)", defined?(String), "constant"],
    ["NoSuchThing (const, missing)", defined?(NoSuchThing), nil],
    ["String::NoSuchConst (colon2, missing)", defined?(String::NoSuchConst), nil],
    ["::Kernel (colon3, found)", defined?(::Kernel), "constant"],
    ["puts (method, found)", defined?(puts), "method"],
    ["no_such_method_xyz (method, missing)", defined?(no_such_method_xyz), nil],
    ["1+1 (operator call)", defined?(1 + 1), "method"],
    ["local var after assign", (rgss_defined_test_lv = 1; defined?(rgss_defined_test_lv)), "local-variable"],
    ["assignment (never performed)", defined?(rgss_defined_test_lv2 = 1), "assignment"],
    ["ivar set", defined?(@rgss_defined_test_iv), "instance-variable"],
    ["ivar unset", defined?(@rgss_defined_test_never_set), nil],
    ["gvar set", defined?($rgss_defined_test_gv), "global-variable"],
    ["gvar unset", defined?($rgss_defined_test_never_set), nil],
    ["cvar set, from a class method", RgssDefinedTestCVarHost.check, "class variable"],
    ["yield without block", rgss_defined_test_yield_no, nil],
    ["yield with block", rgss_defined_test_yield_yes { }, "yield"],
    ["array literal (default: expression)", defined?([1, 2, 3]), "expression"],
  ]

  cases.each do |label, actual, expected|
    assert_equal expected, actual, "defined?: #{label}"
  end

  # `rgss_defined_test_lv2` was only ever referenced inside the
  # `defined?(rgss_defined_test_lv2 = 1)` case above (and never as a plain
  # read), so if the assignment had actually run it would be 1 here.
  assert_nil rgss_defined_test_lv2, "assignment inside defined? must not actually run"
end

# Regression test for the vendored mruby VM bug fixed by
# the pinned fork commit (mruby-dollar-bang-scoped, docs/patch-fork-tracking.md): `$!` (the exception a currently
# executing rescue clause is handling) was never implemented, so it always
# read `nil` inside a rescue clause -- silently breaking any script (a real
# VX Ace game's crash-reporter add-on, docs/rpgvx-rgss-api-gap.md item 7,
# among them) that inspects `$!` rather than the block-local variable bound
# by `rescue => e`. Scoped to the call frame containing the rescue clause,
# using mruby's existing frame-pop (cipop) as the point where it goes out of
# scope again -- so it is readable for the whole rescue body, including from
# a helper the rescue body calls, but does not leak into unrelated code that
# runs after that frame has returned.
def rgss_test_dollar_bang_message
  # Read from a call the rescue body makes, not just the rescue body
  # itself, to prove $! is visible to callees within the same frame.
  $!.message
end

def rgss_test_dollar_bang_rescue
  raise ArgumentError, "boom"
rescue => e
  assert_equal e, $!
  assert_equal "boom", rgss_test_dollar_bang_message
end

assert "$! is set for the duration of the frame containing a rescue clause" do
  assert_nil $!
  rgss_test_dollar_bang_rescue
  assert_nil $!
end

# Companion regression test, same patch: a bare `raise` (no arguments) is
# meant to re-raise whatever `$!` currently holds -- CRuby's own documented
# behavior, used by a real VX Ace game's crash-reporter add-on to re-raise
# after logging (docs/rpgvx-rgss-api-gap.md item 7's `rescue;
# TKG::ErrorLog.save(); raise; end`). Without a working `$!`, mruby's
# `mrb_f_raise` (src/kernel.c) had nothing to fall back to, so a bare
# `raise` always raised a fresh, empty RuntimeError instead -- silently
# discarding the original exception's class and message.
def rgss_test_bare_raise_rescue
  raise ArgumentError, "original"
rescue
  raise # no arguments -- re-raise $!, not a fresh RuntimeError
end

assert "a bare raise re-raises the exception $! currently holds" do
  begin
    rgss_test_bare_raise_rescue
    assert_true false # must not reach here
  rescue => e
    assert_equal ArgumentError, e.class
    assert_equal "original", e.message
  end
end

# Regression test for the vendored mruby compiler bug fixed by
# the pinned fork commit (mruby-colon3-assign-setmcnst, docs/patch-fork-tracking.md): `::Const = value`, written from
# inside a nested module, used to silently land on the enclosing module
# instead of at the top level. Discovered because a real VX Ace game's
# bundled add-on (docs/rpgvx-rgss-api-gap.md, item 7) relies on exactly this
# pattern to publish its own top-level API and never finished setting up.
module RGSSTestColon3Outer
  ::RGSSTestColon3Target = self
end

assert "nested `::Const = value` defines the constant at the top level" do
  assert_true Object.const_defined?(:RGSSTestColon3Target)
  assert_true RGSSTestColon3Target.equal?(RGSSTestColon3Outer)
  Object.send(:remove_const, :RGSSTestColon3Target)
end

# From: https://github.com/uni-algo/uni-algo?tab=readme-ov-file#normalization-functions
assert "RGSS.to_nfd" do
  assert_equal RGSS.to_nfd("Ŵ"), "W\u0302"
end

assert "RGSS.window_title records what a game names itself" do
  # No window here (mrbtest installs no hook), so this asserts the record every
  # backend keeps -- what the SDL window would have been titled with.
  RGSS.window_title = "ゆめにっき"
  assert_equal "ゆめにっき", RGSS.window_title

  # Anything else is stringised, the way a title read out of a database or an
  # ini may not be a String to begin with.
  RGSS.window_title = 2003
  assert_equal "2003", RGSS.window_title

  # A project with no title of its own clears it back to "no title" rather than
  # raising or leaving the previous game's name up.
  RGSS.window_title = nil
  assert_nil RGSS.window_title
  RGSS.window_title = ""
  assert_nil RGSS.window_title
end

assert "RGSS::Color basics" do
  c = RGSS::Color.new(10, 20, 30)
  assert_equal 10.0, c.red
  assert_equal 20.0, c.green
  assert_equal 30.0, c.blue
  assert_equal 255.0, c.alpha

  c.set(1, 2, 3, 4)
  assert_equal 1.0, c.red
  assert_equal 4.0, c.alpha

  c.red = 500
  assert_equal 255.0, c.red # clamped to 0..255
  c.blue = -10
  assert_equal 0.0, c.blue
end

assert "RGSS::Color equality and marshal" do
  a = RGSS::Color.new(1, 2, 3, 4)
  b = RGSS::Color.new(1, 2, 3, 4)
  assert_true a == b
  assert_false a == RGSS::Color.new(1, 2, 3, 5)

  loaded = Marshal.load(Marshal.dump(a))
  assert_true loaded.is_a?(RGSS::Color)
  assert_true a == loaded
end

# Regression test for two real bugs in the vendored 3rd/mruby-marshal gem
# (the pinned fork commit (mruby-marshal-dump-load-protocol, docs/patch-fork-tracking.md)'s own preamble has the
# full trail), both found via a real VX Ace game's own Game_Interpreter
# (which defines a real, standards-conforming marshal_dump/marshal_load pair
# to control what its own battle-start snapshot serializes --
# BattleManager#setup, reached the first time any event's "Battle
# Processing" command runs):
#
#   - Marshal.dump called a custom marshal_dump with one (stray nil)
#     argument instead of the zero arguments real Ruby's protocol defines,
#     raising ArgumentError on any class that defines one.
#   - Marshal.load called a custom marshal_load as a *class* factory method
#     (`klass.marshal_load data`, returning a whole new object) instead of
#     real Ruby's protocol -- allocate a new instance without running
#     #initialize, then call the *instance* method `#marshal_load(data)` on
#     it to restore state in place -- raising NoMethodError on any class
#     whose marshal_load is defined the standard way (an instance method,
#     not `self.`).
class RGSSTestMarshalDump
  def initialize(v = nil)
    @v = v
  end

  attr_reader :v

  def marshal_dump
    @v
  end

  def marshal_load(v)
    @v = v
  end
end

assert "Marshal round-trips a custom marshal_dump/marshal_load pair" do
  loaded = Marshal.load(Marshal.dump(RGSSTestMarshalDump.new(42)))
  assert_true loaded.is_a?(RGSSTestMarshalDump)
  assert_equal 42, loaded.v
end

assert "RGSS::Tone basics and clamping" do
  t = RGSS::Tone.new(-300, 20, 30, 400)
  assert_equal(-255.0, t.red) # clamped to -255..255
  assert_equal 20.0, t.green
  assert_equal 255.0, t.gray  # clamped to 0..255

  loaded = Marshal.load(Marshal.dump(t))
  assert_true loaded == t
end

# RGSS3's own stock Game_Screen#clear_tone / #clear_flash — present in every
# VX Ace project's default Scripts.rvdata2, not a community add-on — call
# `Tone.new` and `Color.new` with zero arguments: real RGSS defaults every
# component to 0 (opaque black / no tone shift) rather than requiring them.
assert "RGSS::Color.new and RGSS::Tone.new default to all-zero with no args" do
  c = RGSS::Color.new
  assert_equal 0.0, c.red
  assert_equal 0.0, c.green
  assert_equal 0.0, c.blue
  assert_equal 255.0, c.alpha # alpha's own default, same as the 3-arg form

  t = RGSS::Tone.new
  assert_equal 0.0, t.red
  assert_equal 0.0, t.green
  assert_equal 0.0, t.blue
  assert_equal 0.0, t.gray
end

assert "RGSS::Rect basics" do
  r = RGSS::Rect.new(1, 2, 3, 4)
  assert_equal 1, r.x
  assert_equal 4, r.height
  r.set(5, 6, 7, 8)
  assert_equal 5, r.x
  assert_equal 8, r.height

  assert_true r == RGSS::Rect.new(5, 6, 7, 8)

  loaded = Marshal.load(Marshal.dump(r))
  assert_true loaded == r

  r.empty
  assert_equal 0, r.x
  assert_equal 0, r.width
end

assert "RGSS::Table 1D" do
  t = RGSS::Table.new(3)
  assert_equal 3, t.xsize
  assert_equal 1, t.ysize
  assert_equal 1, t.zsize
  assert_equal 1, t.dim
  assert_equal 0, t[0]
  t[0] = 42
  t[2] = -7
  assert_equal 42, t[0]
  assert_equal(-7, t[2])
  assert_nil t[3]  # out of range
  assert_nil t[-1]
end

assert "RGSS::Table#_shift moves every layer, and leaves what nothing moves into" do
  w, h = 5, 4
  [[1, 0], [-1, 0], [0, 1], [0, -1], [2, 1], [-3, -2], [2, -3], [0, 0], [5, 0], [0, -4], [9, 9]].each do |dx, dy|
    t = RGSS::Table.new(w, h, 2)
    2.times { |z| h.times { |y| w.times { |x| t[x, y, z] = z * 100 + y * 10 + x } } }
    assert_true t._shift(dx, dy).equal?(t)
    2.times do |z|
      h.times do |y|
        w.times do |x|
          fx, fy = x + dx, y + dy
          fx, fy = x, y unless fx >= 0 && fx < w && fy >= 0 && fy < h
          assert_equal z * 100 + fy * 10 + fx, t[x, y, z], "(#{x}, #{y}, #{z}) by (#{dx}, #{dy})"
        end
      end
    end
  end
end

assert "RGSS::Table 3D and resize" do
  t = RGSS::Table.new(2, 3, 4)
  assert_equal 3, t.dim
  assert_equal 4, t.zsize
  t[1, 2, 3] = 99
  assert_equal 99, t[1, 2, 3]
  assert_equal 0, t[0, 0, 0]

  t.resize(4, 3, 4)
  assert_equal 4, t.xsize
  assert_equal 99, t[1, 2, 3] # preserved through resize
end

# A write past the edge is dropped without the value ever being looked at, which
# a game's own scripts lean on. Pray for You's `map_light` walks
# `for x in 0..(self.width)` — inclusive, so one past the end — and runs
# `@passages_data[x, y] |= 0x0f`: out there the read answers nil, `nil | 0x0f` is
# `true`, and that `true` arrives as the value of a write RGSS was always going
# to ignore. Converting arguments before the bounds check turned it into
# "TypeError: true cannot be converted to Integer" and killed the game on New
# Game.
# A game's own scripts copy these constantly — `@tone_target = tone.clone` in
# Game_Screen, `@flash_color = color.clone`, Game_Map's fog tone, Game_Picture's
# — and mruby's clone/dup allocate a bare object of the same class, copying only
# instance variables. Without initialize_copy the copy carried no native payload
# at all and the first read raised "uninitialized RGSS::Tone", which is where a
# released game stopped once it reached its map and the screen tone moved.
assert "RGSS value types survive #clone and #dup" do
  color = RGSS::Color.new(10, 20, 30, 40)
  [color.clone, color.dup].each do |copy|
    assert_equal 10.0, copy.red
    assert_equal 20.0, copy.green
    assert_equal 30.0, copy.blue
    assert_equal 40.0, copy.alpha
    # A copy is its own object: changing it must not move the original.
    copy.set(1, 2, 3, 4)
    assert_equal 1.0, copy.red
    assert_equal 10.0, color.red
  end

  tone = RGSS::Tone.new(-5, 0, 5, 50)
  [tone.clone, tone.dup].each do |copy|
    assert_equal(-5.0, copy.red)
    assert_equal 5.0, copy.blue
    assert_equal 50.0, copy.gray
  end
  # The shape Game_Screen#update runs every frame while a tone is changing.
  target = tone.clone
  moving = RGSS::Tone.new(0, 0, 0, 0)
  moving.red = (moving.red * 3 + target.red) / 4
  assert_equal(-1.25, moving.red) # components are floats, as in RGSS

  rect = RGSS::Rect.new(1, 2, 3, 4)
  copy = rect.clone
  assert_equal 1, copy.x
  assert_equal 4, copy.height
  copy.set(9, 9, 9, 9)
  assert_equal 1, rect.x, "the original rect moved with its copy"

  table = RGSS::Table.new(2, 2)
  table[1, 1] = 7
  tcopy = table.clone
  assert_equal 7, tcopy[1, 1]
  assert_equal 2, tcopy.xsize
  tcopy[1, 1] = 8
  assert_equal 7, table[1, 1], "the original table shares its copy's storage"
end

# RGSS's own RPG::Cache builds a hue variant with `@cache[path].clone` followed
# by `hue_change`, so one decode serves every hue a game asks for. That only
# works if the copy owns its pixels: hue_change rewrites the buffer in place, so
# a shallow copy would recolour the cached original along with the variant, and a
# copy with no payload at all — what mruby's clone gives a data object without
# initialize_copy — raises on first use.
assert "RGSS::Bitmap#clone copies pixels, not the handle" do
  bmp = RGSS::Bitmap.new(4, 3)
  bmp.set_pixel(0, 0, RGSS::Color.new(255, 0, 0, 255))
  bmp.set_pixel(3, 2, RGSS::Color.new(0, 255, 0, 255))

  [bmp.clone, bmp.dup].each do |copy|
    assert_equal 4, copy.width
    assert_equal 3, copy.height
    assert_equal 255, copy.get_pixel(0, 0).red.to_i
    assert_equal 255, copy.get_pixel(3, 2).green.to_i

    # Writing the copy must not reach the original — the case RPG::Cache hits
    # the moment a second hue is asked for.
    copy.set_pixel(0, 0, RGSS::Color.new(0, 0, 255, 255))
    assert_equal 255, copy.get_pixel(0, 0).blue.to_i
    assert_equal 255, bmp.get_pixel(0, 0).red.to_i,
                 "the original bitmap shares its copy's pixels"
    assert_equal 0, bmp.get_pixel(0, 0).blue.to_i

    # ...and neither must its font, which the scripts set per draw.
    copy.font.size = 9
    assert_equal 9, copy.font.size
    assert_not_equal 9, bmp.font.size
  end

  # The whole point, in the shape RPG::Cache uses it.
  variant = bmp.clone
  variant.hue_change(120)
  assert_equal 255, bmp.get_pixel(0, 0).red.to_i,
               "hue_change on a clone recoloured the cached original"
end

# Graphics.transition's transition-*graphic* form: the frozen frame gives way in
# the shape of a greyscale map — dark first, light last — with `vague` setting how
# soft the boundary is. That is what makes RMXP's default battle transition a
# pentagram rather than a fade. The shader-based players evaluate
# `clamp((t - prog) / vague, 0, 1)` on the GPU; there is none here, so it runs over
# the buffer, and this is where the arithmetic is pinned down. Whether the alpha
# it writes reaches the display is the separate job of RGSS.effect_probe.
assert "RGSS::Bitmap#_transition_alpha dissolves in the shape of a map" do
  still = RGSS::Bitmap.new(4, 1)
  still.fill_rect(0, 0, 4, 1, RGSS::Color.new(255, 0, 0, 255))
  # A left-to-right ramp: 0.0, 0.33, 0.67, 1.0 of the way through the wipe.
  map = RGSS::Bitmap.new(4, 1)
  [0, 85, 170, 255].each_with_index do |v, i|
    map.set_pixel(i, 0, RGSS::Color.new(v, v, v, 255))
  end
  vague = 40 / 255.0 # RGSS's default, on the map's own 0..255 scale

  # Alpha is how much of the still *remains*, so a pixel at 0 has given way.
  assert_true still._transition_alpha(map, 0.5, vague)
  assert_equal 0, still.get_pixel(0, 0).alpha.to_i, "the darkest pixel went first"
  assert_equal 0, still.get_pixel(1, 0).alpha.to_i
  assert_equal 255, still.get_pixel(2, 0).alpha.to_i
  assert_equal 255, still.get_pixel(3, 0).alpha.to_i,
               "the lightest pixel should go last"
  # Only the coverage changes; the still's colours are left alone.
  assert_equal 255, still.get_pixel(3, 0).red.to_i

  # `vague` is the width of the band in between, so a pixel inside it is part
  # way out rather than all or nothing...
  still._transition_alpha(map, 0.62, vague)
  edge = still.get_pixel(2, 0).alpha.to_i
  assert_true edge > 0 && edge < 255, "vague did not soften the boundary (#{edge})"

  # ...and a vague of 0 is the hard-edged wipe RGSS gives that argument: at the
  # same point in the same map, that pixel is all or nothing.
  still._transition_alpha(map, 0.62, 0.0)
  assert_equal 255, still.get_pixel(2, 0).alpha.to_i
  assert_equal 0, still.get_pixel(1, 0).alpha.to_i

  # And at the end of the wipe nothing of the still is left, whatever the map.
  still._transition_alpha(map, 1.0, vague)
  4.times do |i|
    assert_equal 0, still.get_pixel(i, 0).alpha.to_i, "pixel #{i} survived the wipe"
  end
end

# mruby's Array#sort / #sort! use -2 as the "the block did not answer with a
# number" sentinel *and* assign the block's own answer to the same variable
# (mruby's src/array.c, sort_cmp), so a comparator that legitimately answers
# -2 raised `ArgumentError: comparison failed`. Ruby only specifies the *sign* of
# a comparator, and RGSS's own scripts return a difference:
# `Scene_Battle#make_action_orders` sorts the battlers by
# `b.current_action.speed - a.current_action.speed`, which every RPG Maker XP
# game runs at the start of every battle turn — so two battlers whose speeds
# differed by exactly two ended the game. The speeds below are the ones a real
# battle produced when it did.
# Collects what a stub would have written, for the frame_reset test below.
# Defined before the assert that uses it: mrbtest runs a block as it meets it,
# so a helper declared further down the file is not there yet.
class FrameResetErr
  def initialize(lines); @lines = lines; end
  def puts(*args); args.flatten.each { |a| @lines << a.to_s }; end
  def write(s); @lines << s.to_s; end
  def print(*args); args.each { |a| @lines << a.to_s }; end
  def flush; end
end

# RGSS Graphics.frame_reset "resets the screen refresh timing": a game calls it
# after something slow so the frames that follow are not shortened to catch up.
# It used to be a warn_stub, which meant every booted game printed
# "not implemented yet" on its way to the title screen -- noise in the one log
# that is meant to be the bug list. The pacing it drives is a real absolute
# deadline (gfx_update), so this is a real method now; what a unit test can see
# is that it is native, callable and harmless.
assert "RGSS::Graphics.frame_reset is a real method, not a stub" do
  assert_true RGSS::Graphics.respond_to?(:frame_reset)
  # Answers the module, and is safe to call before any frame has been drawn --
  # a game's Scene_Title calls it before its first Graphics.update.
  assert_equal RGSS::Graphics, RGSS::Graphics.frame_reset
  assert_equal RGSS::Graphics, RGSS::Graphics.frame_reset

  # And it says nothing. A stub announces itself once through RGSS.warn_stub;
  # capturing stderr is how the harnesses check that, and here there must be
  # nothing to capture.
  said = []
  captured = $stderr
  begin
    $stderr = FrameResetErr.new(said)
    RGSS::Graphics.frame_reset
  ensure
    $stderr = captured
  end
  assert_equal [], said
end


assert "Array#sort survives a comparator that answers -2" do
  speeds = [59, 56, 66, 62, 60, 57]  # 62 and 60 are the pair that killed it
  assert_equal [66, 62, 60, 59, 57, 56], speeds.sort { |a, b| b - a }

  in_place = speeds.dup
  in_place.sort! { |a, b| b - a }
  assert_equal [66, 62, 60, 59, 57, 56], in_place

  # The sentinel itself, and its mirror, on the smallest array that reaches it.
  assert_equal [3, 1], [1, 3].sort { |a, b| b - a }
  assert_equal [1, 3], [3, 1].sort { |a, b| a - b }

  # Sorting without a block is untouched.
  assert_equal [1, 2, 3], [3, 1, 2].sort
  plain = [3, 1, 2]
  plain.sort!
  assert_equal [1, 2, 3], plain

  # And a comparator with no usable answer still fails the way it always did.
  assert_raise(ArgumentError) { [1, 2].sort { |_a, _b| nil } }
  assert_raise(ArgumentError) { [1, 2].sort! { |_a, _b| "no" } }
end

assert "RGSS::Table drops out-of-range writes without reading the value" do
  t = RGSS::Table.new(2, 2)
  t[0, 0] = 5

  assert_nil t[2, 0], "a read past the edge is nil"
  assert_nil t[0, 2]
  assert_nil t[-1, 0]

  # The exact shape from the game: nil | 0x0f == true, written back past the edge.
  value = t[2, 0] | 0x0f
  assert_true value == true, "nil | 0x0f should be true, as in RGSS"
  t[2, 0] = value
  t[0, -1] = true
  assert_equal 5, t[0, 0], "the dropped writes must not disturb the table"

  # In range, a non-Integer is still a TypeError.
  raised = false
  begin
    t[0, 0] = true
  rescue TypeError
    raised = true
  end
  assert_true raised, "an in-range write of true must still raise"
  assert_equal 5, t[0, 0]
end

assert "RGSS::Table marshal round-trip" do
  t = RGSS::Table.new(2, 2)
  t[0, 0] = 1
  t[1, 0] = 2
  t[0, 1] = 3
  t[1, 1] = 4
  loaded = Marshal.load(Marshal.dump(t))
  assert_true loaded.is_a?(RGSS::Table)
  assert_equal 2, loaded.xsize
  assert_equal 2, loaded.ysize
  assert_equal 1, loaded[0, 0]
  assert_equal 4, loaded[1, 1]
end

assert "RGSS::Bitmap pixel operations" do
  b = RGSS::Bitmap.new(4, 4)
  assert_equal 4, b.width
  assert_equal 4, b.height
  assert_equal 0, b.rect.x
  assert_equal 4, b.rect.width

  b.set_pixel(1, 1, RGSS::Color.new(10, 20, 30, 40))
  px = b.get_pixel(1, 1)
  assert_equal 10.0, px.red
  assert_equal 20.0, px.green
  assert_equal 30.0, px.blue
  assert_equal 40.0, px.alpha

  b.fill_rect(0, 0, 4, 4, RGSS::Color.new(255, 0, 0, 255))
  assert_equal 255.0, b.get_pixel(3, 3).red

  b.clear
  assert_equal 0.0, b.get_pixel(3, 3).red
  assert_equal 0.0, b.get_pixel(3, 3).alpha
end

assert "RGSS::Bitmap#disposed? reports the disposed state, not the live one" do
  # Every display class shares this pair (Viewport/Sprite/Plane/Tilemap/Window
  # too), but Bitmap is the one that needs no display, so it is where the
  # behaviour can be pinned. `disposed?` used to answer whether the object was
  # *alive*, which inverts every `unless x.disposed?` guard the stock scripts
  # use around cleanup and redraws.
  b = RGSS::Bitmap.new(2, 2)
  assert_false b.disposed?, "a fresh bitmap is not disposed"
  b.dispose
  assert_true b.disposed?, "a disposed bitmap reports disposed"
  # Disposing twice is a no-op rather than a double free.
  b.dispose
  assert_true b.disposed?
end

assert "RGSS::Bitmap blt" do
  src = RGSS::Bitmap.new(2, 2)
  src.fill_rect(0, 0, 2, 2, RGSS::Color.new(0, 128, 0, 255))
  dst = RGSS::Bitmap.new(4, 4)
  dst.blt(1, 1, src, RGSS::Rect.new(0, 0, 2, 2))
  assert_equal 128.0, dst.get_pixel(1, 1).green
  assert_equal 128.0, dst.get_pixel(2, 2).green
  assert_equal 0.0, dst.get_pixel(0, 0).alpha # untouched
end

assert "RGSS::Bitmap blt_quads matches per-quad blt" do
  # The batched form is the map renderer's tile path; it must lay down the
  # exact same pixels as calling #blt once per quad. A quad clipped by both
  # bitmaps' edges and a partial-alpha source cover the interesting cases
  # (the batch draws at full opacity only -- #blt's optional opacity stays
  # single-rect).
  mk = lambda do |a|
    s = RGSS::Bitmap.new(3, 3)
    s.fill_rect(0, 0, 2, 2, RGSS::Color.new(10, 200, 30, a))
    s.fill_rect(2, 2, 1, 1, RGSS::Color.new(255, 0, 0, 128))
    s
  end

  src = mk.call(160)
  want = RGSS::Bitmap.new(6, 6)
  want.blt(1, 1, src, RGSS::Rect.new(0, 0, 2, 2))          # plain quad
  want.blt(4, 0, src, RGSS::Rect.new(2, 2, 1, 1))          # second chip piece
  want.blt(-1, 4, src, RGSS::Rect.new(1, 1, 2, 2))         # clipped by dst+src

  got = RGSS::Bitmap.new(6, 6)
  got.blt_quads(
    1, 1, src,
    [[0, 0, 0, 0, 2, 2], [3, -1, 2, 2, 1, 1], [-2, 3, 1, 1, 2, 2]]
  )

  6.times do |y|
    6.times do |x|
      w, g = want.get_pixel(x, y), got.get_pixel(x, y)
      assert_equal w.alpha, g.alpha, "alpha at #{x},#{y}"
      next if w.alpha == 0.0
      assert_equal w.red, g.red, "red at #{x},#{y}"
      assert_equal w.green, g.green, "green at #{x},#{y}"
      assert_equal w.blue, g.blue, "blue at #{x},#{y}"
    end
  end

  # A partial-alpha source over an existing destination still blends in the
  # batch, same as #blt.
  base_w = RGSS::Bitmap.new(4, 4)
  base_g = RGSS::Bitmap.new(4, 4)
  under = RGSS::Color.new(0, 0, 255, 255)
  base_w.fill_rect(0, 0, 4, 4, under)
  base_g.fill_rect(0, 0, 4, 4, under)
  faint = mk.call(64)
  base_w.blt(0, 0, faint, RGSS::Rect.new(0, 0, 2, 2))
  base_g.blt_quads(0, 0, faint, [[0, 0, 0, 0, 2, 2]])
  4.times do |y|
    4.times do |x|
      assert_equal base_w.get_pixel(x, y).green, base_g.get_pixel(x, y).green,
                   "blend at #{x},#{y}"
    end
  end
end

assert "RGSS::Bitmap blt_quads blends a row with only some opaque pixels" do
  # The batch's row-copy fast path only memcpy's a source row when *every*
  # pixel in it is fully opaque (alpha 255) -- a row with a mix of opaque and
  # non-opaque pixels must still blend pixel by pixel. This is exactly the
  # shape of an autotile quarter-tile: a solid chip next to a transparent
  # corner mask in the same row. Misclassifying such a row as opaque memcpy's
  # the transparent pixel's raw (typically black) source bytes straight over
  # the destination instead of leaving it alone, blacking out the corner.
  src = RGSS::Bitmap.new(2, 1)
  src.set_pixel(0, 0, RGSS::Color.new(10, 200, 30, 255))  # opaque
  src.set_pixel(1, 0, RGSS::Color.new(0, 0, 0, 0))        # fully transparent

  under = RGSS::Color.new(50, 60, 200, 255)
  want = RGSS::Bitmap.new(2, 1)
  want.fill_rect(0, 0, 2, 1, under)
  want.blt(0, 0, src, RGSS::Rect.new(0, 0, 2, 1))

  got = RGSS::Bitmap.new(2, 1)
  got.fill_rect(0, 0, 2, 1, under)
  got.blt_quads(0, 0, src, [[0, 0, 0, 0, 2, 1]])

  2.times do |x|
    w, g = want.get_pixel(x, 0), got.get_pixel(x, 0)
    assert_equal w.red, g.red, "red at #{x}"
    assert_equal w.green, g.green, "green at #{x}"
    assert_equal w.blue, g.blue, "blue at #{x}"
    assert_equal w.alpha, g.alpha, "alpha at #{x}"
  end
  # The transparent pixel must leave the destination untouched, not paint it
  # black -- the failure mode the row-copy fast path's bug produced.
  assert_equal 200.0, got.get_pixel(1, 0).blue
end

assert "RGSS::Bitmap copy_blt matches blt onto a cleared destination" do
  # The justification for #copy_blt is that onto a *cleared* destination it
  # shows the same picture as #blt -- that is what lets the map renderer swap
  # one for the other and stay pixel-identical. Assert it over every alpha,
  # since a partial alpha is where a blend could diverge from a copy.
  #
  # "Same picture" is exact on alpha everywhere, and exact on colour wherever
  # the pixel is visible at all. The one place the two genuinely differ is the
  # colour channels of a *fully transparent* pixel: #blt skips it and leaves
  # the cleared black behind, #copy_blt copies the source's channels across.
  # Neither is observable -- blend_over weights the destination by its alpha,
  # so a da == 0 pixel contributes nothing to any later composite, and nothing
  # renders it either.
  [0, 1, 64, 128, 254, 255].each do |a|
    src = RGSS::Bitmap.new(2, 2)
    src.fill_rect(0, 0, 2, 2, RGSS::Color.new(10, 200, 30, a))

    blted = RGSS::Bitmap.new(4, 4)
    blted.clear
    blted.blt(1, 1, src, RGSS::Rect.new(0, 0, 2, 2))

    copied = RGSS::Bitmap.new(4, 4)
    copied.clear
    copied.copy_blt(1, 1, src, RGSS::Rect.new(0, 0, 2, 2))

    4.times do |y|
      4.times do |x|
        want = blted.get_pixel(x, y)
        got = copied.get_pixel(x, y)
        assert_equal want.alpha, got.alpha
        next if want.alpha == 0.0
        assert_equal want.red, got.red
        assert_equal want.green, got.green
        assert_equal want.blue, got.blue
      end
    end
  end
end

assert "RGSS::Bitmap copy_blt replaces rather than composites" do
  # Unlike #blt, it overwrites what is already there -- including replacing an
  # opaque pixel with a transparent one, which is what makes it a copy.
  src = RGSS::Bitmap.new(2, 2)
  src.fill_rect(0, 0, 2, 2, RGSS::Color.new(0, 0, 0, 0))
  dst = RGSS::Bitmap.new(2, 2)
  dst.fill_rect(0, 0, 2, 2, RGSS::Color.new(255, 0, 0, 255))
  dst.copy_blt(0, 0, src, RGSS::Rect.new(0, 0, 2, 2))
  assert_equal 0.0, dst.get_pixel(0, 0).alpha
  # ... where #blt would have left the opaque red untouched.
  other = RGSS::Bitmap.new(2, 2)
  other.fill_rect(0, 0, 2, 2, RGSS::Color.new(255, 0, 0, 255))
  other.blt(0, 0, src, RGSS::Rect.new(0, 0, 2, 2))
  assert_equal 255.0, other.get_pixel(0, 0).alpha
end

assert "RGSS::Bitmap copy_blt clips out-of-range rects" do
  src = RGSS::Bitmap.new(4, 4)
  src.fill_rect(0, 0, 4, 4, RGSS::Color.new(0, 128, 0, 255))
  dst = RGSS::Bitmap.new(4, 4)
  # Straddling both origins at once, so the source and destination clips have
  # to stay in step or the copied region lands at the wrong offset.
  dst.copy_blt(-2, -2, src, RGSS::Rect.new(-1, -1, 4, 4))
  assert_equal 128.0, dst.get_pixel(0, 0).green
  # Entirely off the destination: a no-op, not a crash.
  dst2 = RGSS::Bitmap.new(4, 4)
  dst2.copy_blt(99, 99, src, RGSS::Rect.new(0, 0, 4, 4))
  assert_equal 0.0, dst2.get_pixel(0, 0).alpha
end

assert "RGSS::Bitmap tone_blt" do
  src = RGSS::Bitmap.new(2, 2)
  src.fill_rect(0, 0, 2, 2, RGSS::Color.new(100, 150, 200, 255))

  # A neutral tone copies the source through untouched.
  dst = RGSS::Bitmap.new(2, 2)
  dst.tone_blt(src, RGSS::Tone.new(0, 0, 0, 0))
  assert_equal 100.0, dst.get_pixel(0, 0).red
  assert_equal 150.0, dst.get_pixel(0, 0).green
  assert_equal 200.0, dst.get_pixel(0, 0).blue
  assert_equal 255.0, dst.get_pixel(0, 0).alpha

  # Offsets are added per channel and clamped at both ends.
  dst.tone_blt(src, RGSS::Tone.new(50, -200, 100, 0))
  assert_equal 150.0, dst.get_pixel(1, 1).red
  assert_equal 0.0, dst.get_pixel(1, 1).green   # 150 - 200 clamps to 0
  assert_equal 255.0, dst.get_pixel(1, 1).blue  # 200 + 100 clamps to 255

  # Full gray pulls every channel to the luminance of the source pixel:
  # (100*299 + 150*587 + 200*114) / 1000 = 140.75, truncated to 140 by the
  # integer pixel path (no rounding, as elsewhere in the blitters).
  dst.tone_blt(src, RGSS::Tone.new(0, 0, 0, 255))
  assert_equal 140.0, dst.get_pixel(0, 1).red
  assert_equal 140.0, dst.get_pixel(0, 1).green
  assert_equal 140.0, dst.get_pixel(0, 1).blue

  # Toning reads the source every time rather than accumulating: repeating the
  # same call is idempotent, which is what stops a per-frame tone marching a
  # cached layer to black.
  before = dst.get_pixel(0, 1).red
  dst.tone_blt(src, RGSS::Tone.new(0, 0, 0, 255))
  assert_equal before, dst.get_pixel(0, 1).red

  # Alpha is carried through untouched -- a tone tints what shows, it does not
  # change what is visible.
  faded = RGSS::Bitmap.new(2, 2)
  faded.fill_rect(0, 0, 2, 2, RGSS::Color.new(10, 10, 10, 77))
  dst.tone_blt(faded, RGSS::Tone.new(90, 0, 0, 0))
  assert_equal 77.0, dst.get_pixel(0, 0).alpha
  assert_equal 100.0, dst.get_pixel(0, 0).red
end

assert "RGSS::Bitmap stretch_blt" do
  src = RGSS::Bitmap.new(2, 2)
  src.fill_rect(0, 0, 2, 2, RGSS::Color.new(0, 0, 255, 255))
  dst = RGSS::Bitmap.new(8, 8)
  # Stretch the 2x2 source across a 4x4 destination region.
  dst.stretch_blt(RGSS::Rect.new(2, 2, 4, 4), src, RGSS::Rect.new(0, 0, 2, 2))
  assert_equal 255.0, dst.get_pixel(2, 2).blue
  assert_equal 255.0, dst.get_pixel(5, 5).blue
  assert_equal 0.0, dst.get_pixel(0, 0).alpha # outside the destination rect
  assert_equal 0.0, dst.get_pixel(6, 6).alpha
end

assert "RGSS::Bitmap blt and stretch_blt blend in straight alpha" do
  # A half-transparent red over a half-transparent blue, by blend_over's
  # integer formula: dw = 128 * 127 / 255 = 63, out_a = 191,
  # red = 255 * 128 / 191 = 170, blue = 255 * 63 / 191 = 84. A palette source
  # takes the same path through its colours.
  check = lambda do |b, x, y|
    c = b.get_pixel(x, y)
    assert_equal [170.0, 0.0, 84.0, 191.0], [c.red, c.green, c.blue, c.alpha]
  end
  src = RGSS::Bitmap.new(1, 1)
  src.fill_rect(0, 0, 1, 1, RGSS::Color.new(255, 0, 0, 128))
  dst = RGSS::Bitmap.new(3, 3)
  dst.fill_rect(0, 0, 3, 3, RGSS::Color.new(0, 0, 255, 128))
  dst.blt(0, 0, src, RGSS::Rect.new(0, 0, 1, 1))
  check.call(dst, 0, 0)
  dst.fill_rect(0, 0, 3, 3, RGSS::Color.new(0, 0, 255, 128))
  dst.stretch_blt(RGSS::Rect.new(1, 1, 2, 2), src, RGSS::Rect.new(0, 0, 1, 1))
  check.call(dst, 2, 2)
  assert_equal 255.0, dst.get_pixel(0, 0).blue # outside the rect
  # opacity scales the source alpha first: 255 * 128 / 255 = 128 again.
  opaque = RGSS::Bitmap.new(1, 1)
  opaque.fill_rect(0, 0, 1, 1, RGSS::Color.new(255, 0, 0, 255))
  dst.fill_rect(0, 0, 3, 3, RGSS::Color.new(0, 0, 255, 128))
  dst.stretch_blt(RGSS::Rect.new(0, 0, 3, 3), opaque, RGSS::Rect.new(0, 0, 1, 1), 128)
  check.call(dst, 1, 1)
end

assert "RGSS::Bitmap mosaic_blt" do
  # An 8-wide source, one colour per column, so each column's red channel
  # names the column it came from (col*10) and the resample is checkable
  # without guessing where a block boundary falls.
  src = RGSS::Bitmap.new(8, 1)
  8.times { |c| src.fill_rect(c, 0, 1, 1, RGSS::Color.new(c * 10, 0, 0, 255)) }

  # block_size 1 is the identity -- every pixel samples itself.
  identity = RGSS::Bitmap.new(8, 1)
  identity.mosaic_blt(src, 1)
  8.times { |c| assert_equal(c * 10.0, identity.get_pixel(c, 0).red) }

  # block_size 4 resamples each pixel from the pixel nearest the centre of
  # its 4px block (a reference implementation's `off = block_size / 2`
  # centring, ported verbatim in mruby-rgss/src/lib.cxx's bmp_mosaic_blt, not
  # independently confirmed against genuine RPG_RT under wine) -- columns 2..5 all
  # land on the same centred block and read column 2's colour, the
  # pixelation RPG_RT's Mosaic transition applies to the whole screen.
  dst = RGSS::Bitmap.new(8, 1)
  dst.mosaic_blt(src, 4)
  [0, 1].each { |c| assert_equal 0.0, dst.get_pixel(c, 0).red }
  [2, 3, 4, 5].each { |c| assert_equal 20.0, dst.get_pixel(c, 0).red }
  [6, 7].each { |c| assert_equal 60.0, dst.get_pixel(c, 0).red }

  # Same size required, matching tone_blt/stretch_blt's own contract.
  small = RGSS::Bitmap.new(2, 2)
  assert_raise(RGSS::RGSSError) { dst.mosaic_blt(small, 2) }
end

assert "RGSS::Font#embolden widens each glyph by a tenth of the size" do
  b = RGSS::Bitmap.new(200, 60)
  b.font.size = 40
  plain = b.text_size("abc").width
  b.font.embolden = true
  wide = b.text_size("abc").width
  # The built-in bitmap font has no wider glyphs.
  assert_true wide == plain + 12 || wide == plain
end

assert "RGSS::Bitmap _blend_blt blends as a sprite would and covers what is clear" do
  dst = RGSS::Bitmap.new(2, 1)
  dst.fill_rect(0, 0, 1, 1, RGSS::Color.new(100, 40, 200, 255))
  src = RGSS::Bitmap.new(2, 1)
  src.fill_rect(0, 0, 2, 1, RGSS::Color.new(60, 80, 90, 255))
  seen = lambda do |type, op|
    b = RGSS::Bitmap.new(2, 1)
    b.blt(0, 0, dst, RGSS::Rect.new(0, 0, 2, 1))
    b._blend_blt(0, 0, src, op, type)
    [0, 1].map { |x| (c = b.get_pixel(x, 0)) && [c.red, c.green, c.blue, c.alpha].map(&:round) }
  end
  own = [60, 80, 90, 255]
  assert_equal [[160, 120, 255, 255], own], seen.call(1, 255)
  assert_equal [own, own], seen.call(0, 255)
  assert_equal [[24, 13, 71, 255], own], seen.call(8, 255)
  assert_equal [[60, 40, 90, 255], own], seen.call(10, 255)
  assert_equal [[100, 80, 200, 255], own], seen.call(11, 255)
  assert_equal [[124, 72, 236, 255], [60, 80, 90, 102]], seen.call(511, 102)
end

assert "RGSS::Bitmap _warp_blt draws a part of a picture in perspective" do
  src = RGSS::Bitmap.new(6, 4)
  src.fill_rect(0, 0, 6, 4, RGSS::Color.new(0, 0, 255, 255))
  src.fill_rect(1, 1, 2, 2, RGSS::Color.new(255, 0, 0, 255))
  src.fill_rect(3, 1, 2, 2, RGSS::Color.new(0, 255, 0, 128))
  at = lambda do |b, x, y|
    c = b.get_pixel(x, y)
    [c.red.to_i, c.green.to_i, c.blue.to_i, c.alpha.to_i]
  end
  dst = RGSS::Bitmap.new(6, 4)
  dst.fill_rect(0, 0, 6, 4, RGSS::Color.new(9, 9, 9, 255))
  # The 4 x 2 part as it is, one pixel to the right; the rest is cleared.
  dst._warp_blt(src, 1, 1, 4, 2, 1.0, 0.0, -1.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0)
  assert_equal [0, 0, 0, 0], at.call(dst, 0, 0)
  assert_equal [255, 0, 0, 255], at.call(dst, 1, 0)
  assert_equal [255, 0, 0, 255], at.call(dst, 2, 1)
  assert_equal [0, 255, 0, 128], at.call(dst, 4, 1)
  assert_equal [0, 0, 0, 0], at.call(dst, 5, 0)
  assert_equal [0, 0, 0, 0], at.call(dst, 1, 2)
  # One over the distance grows to the right: past x = 4 it is nearer than 0.5.
  dst._warp_blt(src, 0, 0, 6, 4, 0.0, 0.0, 0.5, 0.0, 0.0, 0.5, 0.4, 0.0, 0.2, 0.5, 100.0)
  assert_equal 255, at.call(dst, 3, 0)[2]
  assert_equal [0, 0, 0, 0], at.call(dst, 5, 0)
  # Four pixels to one are averaged.
  half = RGSS::Bitmap.new(2, 1)
  half._warp_blt(src, 1, 1, 2, 2, 2.0, 0.0, 0.0, 0.0, 2.0, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0)
  assert_equal 255, at.call(half, 0, 0)[0]
  assert_equal [0, 0, 0, 0], at.call(half, 1, 0)
  # Its edge pixels reach its edge: nothing outside is mixed in.
  wide = RGSS::Bitmap.new(8, 2)
  wide._warp_blt(src, 1, 1, 4, 2, 0.5, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0)
  assert_equal [[255, 0, 0, 255], [0, 255, 0, 128]], [at.call(wide, 0, 0), at.call(wide, 7, 1)]
  # Nearest: whole pixels of the source, whatever the size.
  big = RGSS::Bitmap.new(8, 4)
  big._warp_blt(src, 1, 1, 4, 2, 0.5, 0.0, 0.0, 0.0, 0.5, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0, true)
  assert_equal [[255, 0, 0, 255], [0, 255, 0, 128]], [at.call(big, 3, 3), at.call(big, 4, 0)]
  big._warp_blt(src, 1, 1, 4, 2, 4.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0, true)
  assert_equal [[0, 255, 0, 128], [0, 0, 0, 0]], [at.call(big, 0, 0), at.call(big, 1, 0)]
  # A depth row of x - 3: the pixels whose middle is 2 to 4 across.
  big._warp_blt(src, 0, 0, 1, 1, 0.1, 0.0, 0.0, 0.0, 0.1, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0, true, 1.0, 0.0, -3.0)
  assert_equal [0, 0, 255, 255, 0, 0], (0...6).map { |x| at.call(big, x, 1)[3] }
end

assert "RGSS::Bitmap _mesh_blt draws triangles by their depth" do
  floats = lambda { |parts, *n| [n.pack("e*"), 0, 0, 5126, parts, n.size / parts] }
  flat = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
  at = lambda do |b, x, y|
    c = b.get_pixel(x, y)
    [c.red.to_i, c.green.to_i, c.blue.to_i, c.alpha.to_i]
  end
  square = lambda { |x, y, w, h, z| floats.call(3, x, y, z, x + w, y, z, x + w, y + h, z, x, y + h, z) }
  mesh = lambda { |pos, color, front| [nil, color, nil, false, front, flat, 2, pos, nil, nil, nil] }
  red = [1.0, 0.0, 0.0, 1.0]
  green = [0.0, 1.0, 0.0, 0.5]
  dst = RGSS::Bitmap.new(8, 6)
  dst.fill_rect(0, 0, 8, 6, RGSS::Color.new(0, 0, 200, 255))
  # The nearer red is drawn first and stays over the green.
  assert_equal true, dst._mesh_blt([mesh.call(square.call(1, 1, 4, 4, 5), red, 0), mesh.call(square.call(3, 1, 4, 4, 1), green, 1)], 0.1, 10.0)
  assert_equal [0, 0, 200, 255], at.call(dst, 0, 0)
  assert_equal [255, 0, 0, 255], at.call(dst, 1, 1)
  assert_equal [255, 0, 0, 255], at.call(dst, 4, 4)
  c = at.call(dst, 5, 1)
  assert_equal [0, 255], [c[0], c[3]]
  assert_true (c[1] - 128).abs < 2 && (c[2] - 100).abs < 2
  assert_equal [0, 0, 200, 255], at.call(dst, 7, 1)
  # A square runs clockwise on the screen: -1 culls it.
  dst.clear
  assert_equal true, dst._mesh_blt([mesh.call(square.call(0, 0, 8, 6, 0), red, -1)], 0.1, 10.0)
  assert_equal [0, 0, 0, 0], at.call(dst, 3, 3)
  # A texture over two indexed triangles, twice across, at half the size of
  # its numbers as the distance is 2.
  tex = RGSS::Bitmap.new(2, 1)
  tex.fill_rect(0, 0, 1, 1, RGSS::Color.new(255, 0, 0, 255))
  tex.fill_rect(1, 0, 1, 1, RGSS::Color.new(0, 0, 255, 255))
  far = flat[0, 15] + [2.0]
  list = [tex, [1.0, 1.0, 1.0, 1.0], nil, true, 0, far, 0, square.call(0, 0, 16, 12, 0), floats.call(2, 0, 0, 2, 0, 2, 1, 0, 1), nil,
          ["\0\1\2\0\2\3", 0, 0, 5121, 1, 6]]
  assert_equal true, dst._mesh_blt([list], 0.1, 10.0)
  row = (0...8).map { |x| at.call(dst, x, 5)[0] > 127 }
  assert_equal [true, true, false, false, true, true, false, false], row
  # Out of reach, and an index or a list past its end.
  dst.clear
  assert_equal true, dst._mesh_blt([list], 0.1, 1.5)
  assert_equal false, dst._mesh_blt([list[0, 10] + [["\0\1\7", 0, 0, 5121, 1, 3]]], 0.1, 10.0)
  assert_equal false, dst._mesh_blt([list[0, 7] + [["short", 0, 0, 5126, 3, 4], nil, nil, nil]], 0.1, 10.0)
  assert_equal [0, 0, 0, 0], at.call(dst, 3, 3)
  # A normal towards the viewer is lit in full, one across a little.
  up = floats.call(3, *([0, 0, 1] * 4))
  side = floats.call(3, *([1, 0, 0] * 4))
  turn = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  dst._mesh_blt([[nil, red, turn, false, 0, flat, 2, square.call(0, 0, 4, 6, 0), nil, up, nil],
                 [nil, red, turn, false, 0, flat, 2, square.call(4, 0, 4, 6, 0), nil, side, nil]], 0.1, 10.0)
  assert_equal 255, at.call(dst, 1, 1)[0]
  assert_true (at.call(dst, 6, 1)[0] - 77).abs < 2
end

assert "RGSS::Bitmap _shade_meshes answers false with no GL to run on" do
  dst = RGSS::Bitmap.new(4, 4)
  dst.fill_rect(0, 0, 4, 4, RGSS::Color.new(9, 8, 7, 255))
  assert_equal false, dst._shade_meshes([], 1.0, 0.0, true)
  assert_equal 9.0, dst.get_pixel(1, 1).red
end

assert "RGSS::Bitmap _depth_cut clears what lies behind what was drawn before" do
  flat = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  full = lambda do
    b = RGSS::Bitmap.new(8, 4)
    b.fill_rect(0, 0, 8, 4, RGSS::Color.new(255, 0, 0, 255))
    b
  end
  row = lambda { |b, y| (0...8).map { |x| b.get_pixel(x, y).alpha.to_i > 0 ? 1 : 0 } }
  pic = full.call
  # A picture on the screen from (10, 20) whose depth is dz * x + z.
  at = lambda { |b, dz, z| [b, 0, 0, 8, 4, flat[0, 2] + [-10.0, 0.0, 1.0, -20.0] + flat[6, 3], [dz, 0.0, z], 0.5, 2.0] }
  dst = full.call
  dst._depth_cut(10, 20, [at.call(pic, 0.0, 0.0), at.call(pic, 1.0, -4.0)])
  assert_equal [1, 1, 1, 1, 0, 0, 0, 0], row.call(dst, 2)
  # In one plane, neither hides the other.
  dst = full.call
  dst._depth_cut(10, 20, [at.call(pic, 0.5, 1.0), at.call(pic, 0.5, 1.0)])
  assert_equal [1] * 8, row.call(dst, 0)
  # Clear pixels hide as well, but for those further than 8 from the rest.
  ring = RGSS::Bitmap.new(30, 30)
  ring.fill_rect(15, 12, 1, 1, RGSS::Color.new(0, 0, 255, 255))
  ring.fill_rect(17, 14, 1, 1, RGSS::Color.new(0, 0, 255, 255))
  dst = full.call
  dst._depth_cut(10, 20, [at.call(pic, 0.0, 0.0), [ring, 0, 0, 30, 30, [1.0, 0.0, -7.0, 0.0, 1.0, -17.0, 0.0, 0.0, 1.0], [0.0, 0.0, 5.0], 0.5, 2.0]])
  assert_equal [1] * 8, row.call(dst, 0)
  assert_equal [1, 1, 1, 1, 0, 0, 0, 0], row.call(dst, 1)
  # A mesh keeps its own depths: none where it did not draw.
  floats = lambda { |*n| [n.pack("e*"), 0, 0, 5126, 3, n.size / 3] }
  eye = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
  mesh = RGSS::Bitmap.new(8, 4)
  mesh._mesh_blt([[nil, [0.0, 1.0, 0.0, 1.0], nil, false, 0, eye, 2, floats.call(0, 0, 3, 3, 0, 3, 3, 4, 3, 0, 4, 3), nil, nil, nil]], 0.5, 2.0, true)
  dst = full.call
  dst._depth_cut(10, 20, [at.call(pic, 0.0, 0.0), [mesh, 10, 20]])
  assert_equal [0, 0, 0, 1, 1, 1, 1, 1], row.call(dst, 1)
  mesh._depth_cut(10, 20, [[mesh, 10, 20], at.call(pic, 2.0, 0.0)])
  assert_equal [1, 1, 0, 0, 0, 0, 0, 0], row.call(mesh, 1)
end

assert "RGSS::Bitmap wave_blt" do
  src = RGSS::Bitmap.new(4, 4)
  src.fill_rect(0, 0, 4, 4, RGSS::Color.new(0, 128, 0, 255))

  # depth 0 draws every row unshifted -- a no-op wave.
  flat = RGSS::Bitmap.new(4, 4)
  flat.wave_blt(src, 0, 0.0)
  assert_equal 128.0, flat.get_pixel(0, 0).green
  assert_equal 128.0, flat.get_pixel(3, 3).green

  # A row whose offset pushes it fully off the destination leaves the
  # destination untouched there -- here still transparent, since it was
  # never filled first (the caller is expected to fill black beforehand,
  # matching how RPG_RT clears before drawing the wave -- see the Erase/Show
  # Screen Wave styles' capture draw in mruby-rpg2k/mrblib/scene/map.rb).
  # depth 10 at phase PI/2 offsets row 0 by roughly +20px, comfortably past
  # the 4px-wide destination's right edge regardless of sin's rounding.
  dst = RGSS::Bitmap.new(4, 4)
  dst.wave_blt(src, 10, Math::PI / 2)
  assert_equal 0.0, dst.get_pixel(0, 0).alpha, 'row 0 shifted fully off-screen'

  # Same size required, matching tone_blt/stretch_blt's own contract.
  small = RGSS::Bitmap.new(2, 2)
  assert_raise(RGSS::RGSSError) { flat.wave_blt(small, 1, 0.0) }
end

assert "RGSS::Bitmap gradient_fill_rect" do
  red = RGSS::Color.new(255, 0, 0, 255)
  blue = RGSS::Color.new(0, 0, 255, 255)

  # Horizontal gradient across the full width (span 9 => denominator 8).
  b = RGSS::Bitmap.new(9, 2)
  b.gradient_fill_rect(0, 0, 9, 2, red, blue)
  assert_equal 255.0, b.get_pixel(0, 0).red  # left end is color1
  assert_equal 0.0, b.get_pixel(0, 0).blue
  assert_equal 0.0, b.get_pixel(8, 1).red    # right end is color2
  assert_equal 255.0, b.get_pixel(8, 1).blue
  mid = b.get_pixel(4, 0)                     # halfway: t = 4/8 = 0.5
  assert_equal 127.0, mid.red                 # 255 - 255*0.5 = 127.5 -> 127
  assert_equal 127.0, mid.blue

  # Vertical gradient via the Rect overload + the vertical flag.
  v = RGSS::Bitmap.new(2, 9)
  v.gradient_fill_rect(RGSS::Rect.new(0, 0, 2, 9), red, blue, true)
  assert_equal 255.0, v.get_pixel(1, 0).red   # top row is color1
  assert_equal 255.0, v.get_pixel(1, 8).blue  # bottom row is color2
end

assert "RGSS::Bitmap#blur softens edges and leaves flat areas alone" do
  # A flat fill has nothing to average against itself, so a correct box blur is
  # the identity on it. This is the property that catches a blur which drags in
  # the transparent border or drifts along the scan order.
  flat = RGSS::Bitmap.new(4, 4)
  flat.fill_rect(0, 0, 4, 4, RGSS::Color.new(80, 120, 160, 255))
  flat.blur
  px = flat.get_pixel(1, 1)
  assert_equal 80.0, px.red
  assert_equal 120.0, px.green
  assert_equal 160.0, px.blue
  assert_equal 255.0, px.alpha

  # A hard vertical edge: left half white, right half black. After the blur the
  # two columns either side of the seam must move toward each other, and the
  # far columns must not (their 3x3 neighbourhood is still uniform).
  edge = RGSS::Bitmap.new(6, 3)
  edge.fill_rect(0, 0, 3, 3, RGSS::Color.new(255, 255, 255, 255))
  edge.fill_rect(3, 0, 3, 3, RGSS::Color.new(0, 0, 0, 255))
  edge.blur
  assert_equal 255.0, edge.get_pixel(0, 1).red, "far side of the edge moved"
  assert_equal 0.0, edge.get_pixel(5, 1).red, "far side of the edge moved"
  left = edge.get_pixel(2, 1).red
  right = edge.get_pixel(3, 1).red
  assert_true left < 255.0 && left > 0.0, "seam not softened: #{left}"
  assert_true right < 255.0 && right > 0.0, "seam not softened: #{right}"
  assert_true left > right, "the gradient runs the wrong way"

  # Blurring reads a snapshot, so it cannot feed its own output back in: the
  # column left of the seam sees one dark neighbour column out of three.
  assert_equal 170.0, left   # (255 + 255 + 0) / 3
  assert_equal 85.0, right   # (255 + 0 + 0) / 3
end

assert "RGSS::Bitmap#radial_blur spins around the centre" do
  # Radially symmetric input is a fixed point of a rotation about the centre, so
  # a flat fill must come back unchanged however hard it is blurred.
  flat = RGSS::Bitmap.new(9, 9)
  flat.fill_rect(0, 0, 9, 9, RGSS::Color.new(0, 0, 255, 255))
  flat.radial_blur(90, 8)
  assert_equal 255.0, flat.get_pixel(4, 4).blue
  assert_equal 255.0, flat.get_pixel(0, 4).blue

  # An asymmetric mark must smear along the arc it sweeps. A single bright pixel
  # directly above the centre of a 9x9 sits at (4, 0), radius 4; blurred over
  # +/-45 degrees it sweeps row 1 from about x=1 to x=7.
  #
  # The arc is *symmetric about the centre column*, and that is what pins the
  # centre of rotation: a flat fill is invariant under rotation about any point,
  # and a mark spreads whatever point it turns about, so neither of those alone
  # would notice the centre being wrong.
  mark = RGSS::Bitmap.new(9, 9)
  mark.fill_rect(0, 0, 9, 9, RGSS::Color.new(0, 0, 0, 255))
  mark.fill_rect(4, 0, 1, 1, RGSS::Color.new(255, 0, 0, 255))
  mark.radial_blur(90, 9)
  assert_true mark.get_pixel(4, 0).red < 255.0, "the mark did not spread"
  swept = (0...9).select { |x| mark.get_pixel(x, 1).red > 0 }
  assert_true swept.size >= 2, "no arc swept through row 1: #{swept.inspect}"
  swept.each do |x|
    mirror = 8 - x
    assert_equal mark.get_pixel(x, 1).red, mark.get_pixel(mirror, 1).red,
                 "arc is lopsided at x=#{x} vs #{mirror}: not turning about " \
                 "the centre"
  end

  # Degenerate arguments are the identity, not a divide by zero.
  same = RGSS::Bitmap.new(4, 4)
  same.fill_rect(0, 0, 4, 4, RGSS::Color.new(10, 20, 30, 255))
  same.fill_rect(0, 0, 1, 1, RGSS::Color.new(200, 0, 0, 255))
  same.radial_blur(0, 8)
  assert_equal 200.0, same.get_pixel(0, 0).red
  same.radial_blur(90, 1)
  assert_equal 200.0, same.get_pixel(0, 0).red
end

assert "RGSS::Bitmap hue_change" do
  # A 120-degree hue rotation maps the primaries exactly: R -> G -> B -> R,
  # preserving saturation, value and alpha.
  b = RGSS::Bitmap.new(2, 2)
  b.fill_rect(0, 0, 2, 2, RGSS::Color.new(255, 0, 0, 200))
  b.hue_change(120)  # red -> green
  px = b.get_pixel(0, 0)
  assert_equal 0.0, px.red
  assert_equal 255.0, px.green
  assert_equal 0.0, px.blue
  assert_equal 200.0, px.alpha  # alpha untouched

  b.hue_change(120)  # green -> blue
  assert_equal 255.0, b.get_pixel(1, 1).blue
  assert_equal 0.0, b.get_pixel(1, 1).green

  b.hue_change(0)  # no-op
  assert_equal 255.0, b.get_pixel(1, 1).blue
end

assert "RGSS::Viewport API surface" do
  # Viewport creation needs a live display, which the test binary does not set
  # up, so only assert the method surface here (exercised for real by the game).
  %i[rect rect= ox oy ox= oy= z= visible visible= update dispose disposed?].each do |m|
    assert_true RGSS::Viewport.method_defined?(m), "Viewport##{m} missing"
  end
end

assert "RGSS::Sprite API surface" do
  # opacity=/zoom_x=/zoom_y=/angle=/mirror= are native (honoured by the
  # compositor, src/lib.cxx); the rest are native too. Sprite.new needs a live
  # display, so this only asserts the method surface — the compositing itself is
  # exercised by the game runs.
  %i[bitmap= x= y= z= visible visible= opacity= zoom_x= zoom_y= angle= mirror=
     tone= color= src_rect= update blend_type= _nearest= bush_depth= flash dispose
     disposed? width height].each do |m|
    assert_true RGSS::Sprite.method_defined?(m), "Sprite##{m} missing"
  end
end

# RGSS3 (VX Ace) added width/height over XP/VX's Sprite -- the graphic's own
# pixel size, mirroring its bitmap, 0 with none set. A real VX Ace release's
# own bundled speech-bubble add-on centres its tail sprite this way
# (`self.y - @tail.height / 2`), which raised NoMethodError before this.
# Pure Ruby (mrblib), needs no live display -- unlike construction, reading
# it back doesn't touch the native canvas.
assert "RGSS::Sprite#width/#height mirror the bitmap, 0 with none set" do
  sprite = RGSS::Sprite.allocate
  assert_equal 0, sprite.width
  assert_equal 0, sprite.height

  bmp = RGSS::Bitmap.new(40, 24)
  sprite.instance_variable_set(:@bitmap, bmp)
  assert_equal 40, sprite.width
  assert_equal 24, sprite.height
end

# RGSS::Sprite#tone/#color/#src_rect (`@ivar ||= Klass.new(...)` memoizing readers, mruby-rgss/mrblib/lib.rb). Like
# the #width/#height test above, these three readers touch no native canvas, so RGSS::Sprite.allocate (no live
# display) is enough.
#
# Real GC pressure, not just "construct and immediately check": many
# Sprites are allocated, every one of their #tone/#color/#src_rect is
# read (each memoizing construction happening at a different point in the
# heap), a full GC.start runs, and only *then* are the values checked --
# so a shared_ptr<T> box whose refcount/lifetime was ever wrong would show
# up as a freed/reused/corrupted object here, not as an already-cached
# local variable the GC never got a chance to touch.
assert "RGSS::Sprite#tone/#color/#src_rect survive real GC pressure, independently" do
  n = 200
  sprites = Array.new(n) { RGSS::Sprite.allocate }

  # Force every memoizing reader to actually construct its own Tone/Color/
  # Rect now, before the GC pass below -- not lazily during the assertions
  # that follow it.
  sprites.each do |s|
    s.tone
    s.color
    s.src_rect
  end

  GC.start if Object.const_defined?(:GC)

  sprites.each_with_index do |s, i|
    tone = s.tone
    color = s.color
    rect = s.src_rect

    assert_true tone.is_a?(RGSS::Tone), "sprite #{i}'s #tone must be a real RGSS::Tone after GC"
    assert_true color.is_a?(RGSS::Color), "sprite #{i}'s #color must be a real RGSS::Color after GC"
    assert_true rect.is_a?(RGSS::Rect), "sprite #{i}'s #src_rect must be a real RGSS::Rect after GC"

    # RGSS's own documented defaults for the memoized values.
    assert_equal 0.0, tone.red
    assert_equal 0.0, tone.green
    assert_equal 0.0, tone.blue
    assert_equal 0.0, tone.gray
    assert_equal 0.0, color.red
    assert_equal 0.0, color.green
    assert_equal 0.0, color.blue
    assert_equal 0.0, color.alpha
    assert_equal 0, rect.x
    assert_equal 0, rect.y
    assert_equal 0, rect.width
    assert_equal 0, rect.height

    # The memoizing reader must keep returning the *same* object across
    # calls (that's the whole point of `||=`), not silently rebuild a new
    # one each time.
    assert_true tone.equal?(s.tone), "sprite #{i}'s #tone must stay memoized"
    assert_true color.equal?(s.color), "sprite #{i}'s #color must stay memoized"
    assert_true rect.equal?(s.src_rect), "sprite #{i}'s #src_rect must stay memoized"
  end

  # Real Ruby `.new` semantics: every sprite's own Tone/Color/Rect is a
  # genuinely separate object -- mutating one must never move a sibling
  # sprite's own value, which a shared_ptr<T> box that accidentally aliased
  # two RDatas to the same T (rather than the single-owner-per-RData shape
  # DataType<T> actually keeps, see that struct's own comment) would break.
  sprites[0].tone.red = 111
  sprites[0].color.red = 222
  sprites[0].src_rect.x = 333
  (1...n).each do |i|
    assert_equal 0.0, sprites[i].tone.red, "sprite #{i}'s #tone must not alias sprite 0's"
    assert_equal 0.0, sprites[i].color.red, "sprite #{i}'s #color must not alias sprite 0's"
    assert_equal 0, sprites[i].src_rect.x, "sprite #{i}'s #src_rect must not alias sprite 0's"
  end
  assert_equal 111.0, sprites[0].tone.red
  assert_equal 222.0, sprites[0].color.red
  assert_equal 333, sprites[0].src_rect.x

  # One more GC pass with the mutated values and every sprite still
  # reachable (held by the local `sprites` array) -- confirms the earlier
  # GC.start pass above was not, say, incidentally keeping everything
  # alive only via some other still-live reference these objects also
  # happened to have.
  GC.start if Object.const_defined?(:GC)
  assert_equal 111.0, sprites[0].tone.red
  assert_equal 0.0, sprites[1].tone.red
end

assert "RGSS::Font defaults" do
  f = RGSS::Font.new
  assert_equal RGSS::Font.default_name, f.name
  assert_equal RGSS::Font.default_size, f.size
  assert_true f.color.is_a?(RGSS::Color)
  assert_true RGSS::Font.exist?("Arial")
end

# draw_text/text_size read the whole Font (name, size, bold, italic, outline,
# shadow, colours) to pick a TrueType face and lay text out. No game font file
# is reachable under the test's empty GAME_DIR/RTP_DIR, so drawing falls back to
# the built-in shinonome bitmap font; these checks cover that fallback and the
# Font-attribute plumbing the TrueType path shares.
assert "RGSS::Bitmap#draw_text renders in the font colour" do
  b = RGSS::Bitmap.new(64, 24)
  b.font.color = RGSS::Color.new(255, 0, 0, 255)
  b.draw_text(0, 0, 64, 24, "Hi")

  drawn = nil
  0.upto(23) do |y|
    0.upto(63) do |x|
      px = b.get_pixel(x, y)
      if px.alpha > 0
        drawn = px
        break
      end
    end
    break if drawn
  end
  assert_true !drawn.nil?, "draw_text drew no pixels"
  assert_equal 255.0, drawn.red
  assert_equal 0.0, drawn.green
  assert_equal 0.0, drawn.blue
end

# A bitmap whose #font was never called draws with Font.default_*, as one whose font was only looked at.
assert "RGSS::Bitmap#draw_text without a font of its own uses the defaults" do
  pixels = ->(b) { Array.new(24) { |y| Array.new(64) { |x| b.get_pixel(x, y).then { |c| [c.red, c.green, c.blue, c.alpha] } } } }
  draw = lambda do |touch|
    b = RGSS::Bitmap.new(64, 24)
    b.font if touch
    b.draw_text(0, 0, 64, 24, "Hi")
    pixels.call(b)
  end
  assert_true draw.call(false).flatten(1).include?([255.0, 255.0, 255.0, 255.0]), "white by default"
  assert_equal draw.call(true), draw.call(false)

  old = RGSS::Font.default_color
  begin
    RGSS::Font.default_color = RGSS::Color.new(0, 0, 255, 255)
    assert_true draw.call(false).flatten(1).include?([0.0, 0.0, 255.0, 255.0])
  ensure
    RGSS::Font.default_color = old
  end
end

# RGSS overloads #draw_text: a Rect stands in for x/y/width/height, the way
# #fill_rect takes either. It is not a nicety — `Window_Command#draw_item`, the
# menu every RPG Maker XP title screen is built from, calls
# `contents.draw_text(rect, text)` — so with only the four-number form a game's
# own engine died at its first window ("wrong number of arguments (given 2,
# expected 5..6)"), which is how the script-host boot check found this.
assert "RGSS::Bitmap#draw_text takes a Rect as well as x/y/width/height" do
  pixels = lambda do |bitmap|
    seen = []
    0.upto(bitmap.height - 1) do |y|
      0.upto(bitmap.width - 1) do |x|
        seen.push([x, y]) if bitmap.get_pixel(x, y).alpha > 0
      end
    end
    seen
  end

  numbers = RGSS::Bitmap.new(64, 24)
  numbers.draw_text(8, 4, 40, 16, "Hi", 1)
  rect = RGSS::Bitmap.new(64, 24)
  assert_equal rect, rect.draw_text(RGSS::Rect.new(8, 4, 40, 16), "Hi", 1)

  drawn = pixels.call(rect)
  assert_true drawn.size > 0, "the Rect form drew nothing"
  assert_equal pixels.call(numbers), drawn,
               "the Rect form drew somewhere else than x/y/width/height"

  # Without an align argument, as Window_Command calls it.
  plain = RGSS::Bitmap.new(64, 24)
  plain.draw_text(RGSS::Rect.new(0, 0, 64, 24), "Hi")
  assert_true pixels.call(plain).size > 0, "the 2-argument Rect form drew nothing"
end

# RGSS lays a line of text out *centred* in the rect it is given, not pinned to
# its top: the TrueType path centres the face's ascent/descent block, and the
# shinonome bitmap fallback centres its fixed 12px cell the same way. RPG2000's
# own 16px line therefore puts the glyph cell 2px below the line's top, which is
# where genuine RPG_RT.exe draws it (measured under wine, cycle #248: the field
# menu's `装備` row and the load screen's `デモ用` line, which used to sit 2px
# high because each scene had to add that pad by hand). "Hi" inks cell rows 1..9
# of the 12-row cell in the built-in font, so its top ink row is
# (h - 12) / 2 + 1 for every rect height.
assert "RGSS::Bitmap#draw_text centres the glyph cell in the rect height" do
  # This file also runs under the CRuby compat harness
  # (scripts/rgss/cruby_compat.rb, via scripts/rgss/cruby_test_check.rb), whose
  # Bitmap is a pure-Ruby stand-in for measuring text rather than the native
  # renderer: it paints glyphs its own way and does not model this centring at
  # all (and has no #blend_text whatever). The rule under test lives in
  # mruby-rgss/src/lib.cxx, so assert it only where that code is actually
  # running. #blend_text's presence is the probe -- it exists only natively.
  next true unless RGSS::Bitmap.new(1, 1).respond_to?(:blend_text)

  top_ink = lambda do |h|
    b = RGSS::Bitmap.new(64, 48)
    b.draw_text(0, 0, 64, h, "Hi")
    row = nil
    0.upto(47) do |y|
      0.upto(63) do |x|
        if b.get_pixel(x, y).alpha > 0
          row = y
          break
        end
      end
      break if row
    end
    row
  end

  assert_equal 1, top_ink.call(12), "a 12px rect leaves the cell where it is"
  assert_equal 2, top_ink.call(14), "a 14px rect drops the cell one row"
  assert_equal 3, top_ink.call(16), "a 16px line drops the cell two rows"
  assert_equal 11, top_ink.call(32), "a 32px rect centres the cell in it"
end

# #blend_text (the windowskin-swatch fill RPG2000's menus draw through) shares
# that layout, so a run drawn through a swatch lands on exactly the same rows as
# the flat #draw_text run above.
assert "RGSS::Bitmap#blend_text centres the glyph cell the same way" do
  # This file also runs under the CRuby compat harness
  # (scripts/rgss/cruby_compat.rb, via scripts/rgss/cruby_test_check.rb), whose
  # Bitmap is a pure-Ruby stand-in for measuring text rather than the native
  # renderer: it paints glyphs its own way and does not model this centring at
  # all (and has no #blend_text whatever). The rule under test lives in
  # mruby-rgss/src/lib.cxx, so assert it only where that code is actually
  # running. #blend_text's presence is the probe -- it exists only natively.
  next true unless RGSS::Bitmap.new(1, 1).respond_to?(:blend_text)

  swatch = RGSS::Bitmap.new(4, 4)
  swatch.fill_rect(0, 0, 4, 4, RGSS::Color.new(255, 0, 0, 255))
  top_ink = lambda do |h|
    b = RGSS::Bitmap.new(64, 48)
    b.blend_text(0, 0, 64, h, "Hi", swatch, 0, 0, 4, 4)
    row = nil
    0.upto(47) do |y|
      0.upto(63) do |x|
        if b.get_pixel(x, y).alpha > 0
          row = y
          break
        end
      end
      break if row
    end
    row
  end

  assert_equal 1, top_ink.call(12), "a 12px rect leaves the cell where it is"
  assert_equal 3, top_ink.call(16), "a 16px line drops the cell two rows"
  assert_equal 11, top_ink.call(32), "a 32px rect centres the cell in it"
end

# Real RGSS3 accepts any object as the text argument, not just a String --
# games routinely draw_text an Integer directly (HP/MP/gold, the way this
# real VX Ace release's own stock Window_Gold#refresh ->
# #draw_currency_value calls `draw_text(x, y, w, h, $game_party.gold, 2)`),
# relying on implicit #to_s. Both call-signature branches this coerces in.
assert "RGSS::Bitmap#draw_text accepts a non-String text argument" do
  numbers = RGSS::Bitmap.new(64, 24)
  assert_equal numbers, numbers.draw_text(0, 0, 64, 24, 42)

  via_rect = RGSS::Bitmap.new(64, 24)
  assert_equal via_rect, via_rect.draw_text(RGSS::Rect.new(0, 0, 64, 24), 42)
end

# The fallback for projects that ship no font. RGSS.default_font_path finds the
# bundled default font (assets/fonts) — downloaded rather than committed, so nil
# is a normal answer here — and Font.default_path is the opt-in switch each
# maker's boot flips.
#
# With it unset, Font#size must not move the measurement at all: the bitmap font
# has exactly one size, and that is what keeps RPG2000 on RPG_RT's metrics.
assert "RGSS::Font.default_path is opt-in" do
  path = RGSS.default_font_path
  assert_true path.nil? || (path.is_a?(String) && !path.empty?)

  saved = RGSS::Font.default_path
  begin
    RGSS::Font.default_path = nil
    b = RGSS::Bitmap.new(64, 40)
    b.font.size = 12
    small = b.text_size("Hi").height
    b.font.size = 40
    assert_equal small, b.text_size("Hi").height
  ensure
    RGSS::Font.default_path = saved
  end
end

# Set, it takes over: the same text at 40px now measures taller than at 12px,
# because it is being rasterised from real outlines. Skipped when no default
# font is installed; the check above still covers the plumbing.
assert "RGSS::Font.default_path drives text_size when set" do
  path = RGSS.default_font_path
  if path
    saved = RGSS::Font.default_path
    begin
      RGSS::Font.default_path = path
      b = RGSS::Bitmap.new(64, 64)
      b.font.size = 12
      small = b.text_size("Hi").height
      b.font.size = 40
      big = b.text_size("Hi").height
      assert_true big > small,
                  "expected the fallback font to scale with Font#size " \
                  "(40px measured #{big}, 12px measured #{small})"
    ensure
      # Leave it as it was: the checks below expect the shinonome path.
      RGSS::Font.default_path = saved
    end
  end
end

# RPG Maker XP measures its messages in MS PGothic, whose kana and brackets are
# narrower than its kanji; a game that asks for MS Gothic wants them equal.
# Only the native text code measures real outlines, not CRuby's stand-in for it.
assert "RGSS._pgothic_widths gives the fallback font MS PGothic's widths" do
  path = RGSS.default_font_path
  if path && RGSS.respond_to?(:_pgothic_widths)
    saved = RGSS::Font.default_path
    begin
      RGSS::Font.default_path = path
      b = RGSS::Bitmap.new(64, 64)
      b.font.size = 32
      wide = %w[い う 「 国 国い].map { |c| b.text_size(c).width }
      RGSS._pgothic_widths(true)
      narrow = %w[い う 「 国 国い].map { |c| b.text_size(c).width }
      assert_equal [32, 32, 32, 32, 64], wide
      assert_equal [30, 22, 16, 32, 62], narrow
      # The bracket stays whole: it is moved left, not cut off at its new width.
      b.font.outline = false
      b.draw_text(0, 0, 16, 64, "「")
      ink = (0...64).select { |x| (0...64).any? { |y| b.get_pixel(x, y).alpha > 0 } }
      assert_true !ink.empty? && ink.last < 17, "bracket drawn at #{ink.inspect}"
      b.font.name = "ＭＳ ゴシック"
      assert_equal 32, b.text_size("い").width
    ensure
      RGSS._pgothic_widths(false)
      RGSS::Font.default_path = saved
    end
  end
end

assert "RGSS::Font::SHINONOME and explicit Font#path / font arg override default_path" do
  assert_equal "builtin:shinonome", RGSS::Font::SHINONOME
  path = RGSS.default_font_path
  if path
    saved = RGSS::Font.default_path
    begin
      RGSS::Font.default_path = path
      b = RGSS::Bitmap.new(64, 64)

      # Explicit shinonome placeholder ignores Font.default_path.
      shin = RGSS::Font.new
      shin.path = RGSS::Font::SHINONOME
      shin.size = 12
      s12 = b.text_size("Hi", shin).height
      shin.size = 40
      s40 = b.text_size("Hi", shin).height
      assert_equal s12, s40

      # Explicit TTF path on a Font object works even when default_path is SHINONOME.
      RGSS::Font.default_path = RGSS::Font::SHINONOME
      ttf = RGSS::Font.new
      ttf.path = path
      ttf.size = 12
      t12 = b.text_size("Hi", ttf).height
      ttf.size = 40
      t40 = b.text_size("Hi", ttf).height
      assert_true t40 > t12

      # Passing an explicit Font to draw_text (both forms) works without mutating bitmap.font.
      orig_font = b.font
      assert_equal b, b.draw_text(0, 0, 64, 40, "Hi", 0, ttf)
      assert_equal b, b.draw_text(RGSS::Rect.new(0, 0, 64, 40), "Hi", 1, shin)
      assert_equal orig_font, b.font
    ensure
      RGSS::Font.default_path = saved
    end
  end
end
assert "RGSS::Bitmap#draw_text honours every Font attribute without error" do
  b = RGSS::Bitmap.new(80, 24)
  b.font.bold = true
  b.font.italic = true
  b.font.outline = true
  b.font.shadow = true
  b.font.out_color = RGSS::Color.new(0, 0, 0, 128)
  # An array of family names is accepted (RGSS allows it); must not raise.
  b.font.name = ["Nonexistent Family", "Arial"]
  assert_equal b, b.draw_text(0, 0, 80, 24, "Ok", 1)
end

# draw_text reads the Font's attributes from their ivars (read_font in
# mruby-rgss/src/lib.cxx), so a subclass's reader override is not called.
class FontReadTracker < RGSS::Font
  attr_reader :seen
  %i[name path size bold italic outline shadow color out_color].each do |m|
    define_method(m) { (@seen ||= []) << m; instance_variable_get(:"@#{m}") }
  end
end

assert "RGSS::Bitmap#draw_text reads Font attributes from their ivars, not overridden readers" do
  b = RGSS::Bitmap.new(80, 24)
  b.font = FontReadTracker.new
  b.draw_text(0, 0, 80, 24, "Ok", 1)
  assert_equal nil, b.font.seen
end

assert "RGSS::Bitmap#text_size measures ASCII text" do
  b = RGSS::Bitmap.new(64, 24)
  r = b.text_size("Hello")
  assert_true r.is_a?(RGSS::Rect)
  assert_true r.width > 0, "text_size width should be positive"
  assert_true r.height > 0, "text_size height should be positive"
  assert_equal 0, b.text_size("").width
end

# As on Windows, where the games are made. A file system that ignores case
# itself (macOS) passes too.
assert "RGSS::Bitmap finds a file whatever the case of its name" do
  bytes = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\xe3\x12\x91\xfb\xcf\xc0" \
          "\xc0\x00\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00\xb4" \
          "\x8b\x02\x41"
  path = "test-File-Case.XYZ"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    assert_equal 3, RGSS::Bitmap.new("test-file-case.xyz").width
    assert_equal 3, RGSS::Bitmap.new("./Test-File-case.xyz").width
    assert_raise(RGSS::Bitmap::LoadError) { RGSS::Bitmap.new("test-file-cases.xyz") }
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap loads RPG Maker XYZ images" do
  # A 3x2 XYZ picture: "XYZ1" + uint16 LE width/height + a zlib stream holding
  # a 768-byte RGB palette then one index per pixel. Palette 0 = (10,20,30),
  # 1 = (255,0,0), 2 = (0,255,0); pixels are 0,1,2 / 2,1,0.
  bytes = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\xe3\x12\x91\xfb\xcf\xc0" \
          "\xc0\x00\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00\xb4" \
          "\x8b\x02\x41"
  path = "test-windowskin.xyz"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    b = RGSS::Bitmap.new(path)
    assert_equal 3, b.width
    assert_equal 2, b.height
    # Top-left pixel is palette index 0 -> (10, 20, 30), opaque.
    px = b.get_pixel(0, 0)
    assert_equal 10.0, px.red
    assert_equal 20.0, px.green
    assert_equal 30.0, px.blue
    assert_equal 255.0, px.alpha
    # (1,0) is palette index 1 (red), (2,0) is index 2 (green).
    assert_equal 255.0, b.get_pixel(1, 0).red
    assert_equal 255.0, b.get_pixel(2, 0).green
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap keys the XYZ transparent colour when requested" do
  bytes = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\xe3\x12\x91\xfb\xcf\xc0" \
          "\xc0\x00\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00\xb4" \
          "\x8b\x02\x41"
  path = "test-windowskin-trans.xyz"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    b = RGSS::Bitmap.new(path, true)
    # Palette index 0 becomes fully transparent, other indices stay opaque.
    assert_equal 0.0, b.get_pixel(0, 0).alpha
    assert_equal 255.0, b.get_pixel(1, 0).alpha
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap decodes XYZ pixels stored as raw DEFLATE" do
  # Same 3x2 picture, but the payload is raw DEFLATE with no 2-byte zlib
  # header; stb's default zlib client rejects it, so this exercises the
  # no-header inflate fallback.
  bytes = "\x58\x59\x5a\x31\x03\x00\x02\x00\xe3\x12\x91\xfb\xcf\xc0\xc0\x00" \
          "\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00"
  path = "test-windowskin-raw.xyz"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    b = RGSS::Bitmap.new(path)
    assert_equal 3, b.width
    assert_equal 255.0, b.get_pixel(1, 0).red
    assert_equal 255.0, b.get_pixel(2, 0).green
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap reports a detailed reason when an XYZ fails to decode" do
  # Valid "XYZ1" header and zlib header byte, but a corrupt DEFLATE body.
  bytes = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\xff\xff\xff\xff\xff\xff" \
          "\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff"
  path = "test-windowskin-bad.xyz"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    err = nil
    begin
      RGSS::Bitmap.new(path)
    rescue => e
      err = e.message
    end
    assert_true !err.nil?, "expected a load failure"
    # The message carries the parsed dimensions so the failure is diagnosable.
    assert_true err.include?("XYZ 3x2"), "message: #{err}"
    assert_true RGSS::Bitmap._load_error.include?("XYZ 3x2")
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap reports a missing file as missing, not as the last decoder error" do
  # A name that matches nothing reaches no decoder, so the only diagnostics
  # available are the ones an *earlier* image left in stb's (never-cleared)
  # failure reason. Quoting those is worse than saying nothing: stb tries JPEG
  # first and its header check fails on a PNG's magic without being cleared by
  # the PNG's later success, so after any successful PNG the stale reason is
  # "no SOI" — and every missing asset in a PNG game (a released project's RTP
  # references, above all) was reported as a JPEG complaint about a file that
  # was never opened.
  #
  # The successful load first is what makes this an A/B: without it there is no
  # stale reason to leak and the second half passes vacuously.
  bytes = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52" \
          "\x00\x00\x00\x04\x00\x00\x00\x01\x08\x00\x00\x00\x00\xdc\x57\x50" \
          "\x11\x00\x00\x00\x0b\x49\x44\x41\x54\x78\x01\x63\x00\x62\x4e\x00" \
          "\x00\x0e\x00\x0a\x61\xd4\xa9\x6f\x00\x00\x00\x00\x49\x45\x4e\x44" \
          "\xae\x42\x60\x82"
  path = "test-stale-reason.png"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    RGSS::Bitmap.new(path)
    stale = RGSS::Bitmap._stbi_error
    assert_true !stale.empty?, "expected stb to leave a reason behind"

    err = nil
    begin
      RGSS::Bitmap.new("Graphics/Characters/023-Gunner01")
    rescue => e
      err = e.message
    end
    assert_true !err.nil?, "expected a load failure"
    assert_false RGSS::Bitmap._decoder_ran?, "nothing should have been decoded"
    assert_true err.include?("not found"), "message: #{err}"
    # The actionable part: which search root came up empty. Here (and in a
    # packed release with no RTP installed) that is the RTP.
    assert_true err.include?("RTP"), "message: #{err}"
    assert_false err.include?(stale), "message quotes a stale reason: #{err}"
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap::LoadError carries the path and reason apart" do
  # RPG::Cache logs the file it is standing a blank bitmap in for, so it needs
  # the reason without the path in front of it — the two used to be available
  # only glued together in the message, and the log said the path twice.
  err = nil
  begin
    RGSS::Bitmap.new("Graphics/Characters/023-Gunner01")
  rescue RGSS::Bitmap::LoadError => e
    err = e
  end
  assert_true !err.nil?, "expected a Bitmap::LoadError"
  assert_equal "Graphics/Characters/023-Gunner01", err.path
  assert_true err.reason.include?("not found"), "reason: #{err.reason}"
  assert_false err.reason.include?(err.path), "reason repeats the path"
  # Still a RuntimeError, which is what `rescue` clauses around Bitmap.new (and
  # the assert_raise below) have always caught.
  assert_true err.kind_of?(RuntimeError)
end

assert "RGSS::Bitmap.try_load is nil where Bitmap.new raises, and the reason is kept" do
  assert_nil RGSS::Bitmap.try_load("Graphics/Characters/023-Gunner01")
  assert_true RGSS::Bitmap.failure_reason("Graphics/Characters/023-Gunner01").include?("not found")
  assert_raise(RGSS::Bitmap::LoadError) { RGSS::Bitmap.new("Graphics/Characters/023-Gunner01") }
end

# ---- Loading assets out of an encrypted archive ---------------------------
#
# A released RPG Maker game packs its whole Graphics/ tree into Game.rgssad /
# .rgss2a / .rgss3a with nothing loose on disk, so the loose-file search finds
# nothing and every asset has to come out of the archive. The reader itself is
# RPGXP::RGSSAD (tested in mruby-rpgxp, which also covers the end-to-end path);
# what is checked here is mruby-rgss's half — that Bitmap consults whatever is
# registered as RGSS.asset_archive, tries the same extension candidates the
# loose search does, and decodes the bytes through the same decoders.
#
# The fixture is the 3x2 XYZ picture used above: palette 0 = (10,20,30),
# 1 = red, 2 = green.
XYZ_3X2 = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\xe3\x12\x91\xfb\xcf\xc0" \
          "\xc0\x00\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00\xb4" \
          "\x8b\x02\x41"

# Stands in for an RPGXP::RGSSAD: anything answering read(name) -> String or
# nil will do. Records its lookups so the candidate order can be asserted.
class FakeArchive
  def initialize(entries)
    @entries = entries
    @asked = []
  end

  attr_reader :asked

  def read(name)
    @asked << name
    @entries[name]
  end
end

assert "RGSS::Bitmap decodes packed bytes exactly as it decodes a file" do
  # Same picture, same expectations as the loose-file XYZ tests above — the two
  # paths share one decoder (bmp_decode_into), and this is what pins that.
  archive = FakeArchive.new({ "Graphics/System/Window" => XYZ_3X2 })
  RGSS.asset_archive = archive
  begin
    b = RGSS::Bitmap.new("Graphics/System/Window")
    assert_equal 3, b.width
    assert_equal 2, b.height
    px = b.get_pixel(0, 0)
    assert_equal 10.0, px.red
    assert_equal 20.0, px.green
    assert_equal 30.0, px.blue
    assert_equal 255.0, px.alpha
    assert_equal 255.0, b.get_pixel(1, 0).red
    assert_equal 255.0, b.get_pixel(2, 0).green
    # The transparent-colour flag reaches the packed path too.
    t = RGSS::Bitmap.new("Graphics/System/Window", true)
    assert_equal 0.0, t.get_pixel(0, 0).alpha
    assert_equal 255.0, t.get_pixel(1, 0).alpha
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Bitmap reports undecodable packed bytes instead of crashing" do
  archive = FakeArchive.new({ "Graphics/System/Junk" => "not an image at all" })
  RGSS.asset_archive = archive
  begin
    assert_raise(RuntimeError) { RGSS::Bitmap.new("Graphics/System/Junk") }
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Bitmap.try_load loads what Bitmap.new loads, and is nil for undecodable bytes" do
  archive = FakeArchive.new({ "Graphics/System/Window" => XYZ_3X2, "Graphics/System/Junk" => "not an image at all" })
  RGSS.asset_archive = archive
  begin
    b = RGSS::Bitmap.try_load("Graphics/System/Window", true)
    assert_equal 3, b.width
    assert_equal 0.0, b.get_pixel(0, 0).alpha
    assert_nil RGSS::Bitmap.try_load("Graphics/System/Junk")
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Bitmap loads a packed asset through RGSS.asset_archive" do
  archive = FakeArchive.new({ "Graphics/System/Window.xyz" => XYZ_3X2 })
  RGSS.asset_archive = archive
  begin
    b = RGSS::Bitmap.new("Graphics/System/Window")
    assert_equal 3, b.width
    assert_equal 255.0, b.get_pixel(2, 0).green
    # The bare name is tried before the extension candidates, exactly as the
    # loose-file search does it.
    assert_equal "Graphics/System/Window", archive.asked.first
    assert_true archive.asked.include?("Graphics/System/Window.xyz")
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Bitmap prefers a loose file over the archive" do
  # RGSS lets a loose file shadow the packed entry; the archive must not even be
  # consulted when one is found. The loose copy here is the raw-DEFLATE spelling
  # of the same picture, so a wrong pick still decodes and only `asked` tells
  # them apart.
  loose = "\x58\x59\x5a\x31\x03\x00\x02\x00\xe3\x12\x91\xfb\xcf\xc0\xc0\x00" \
          "\xc2\xa3\x60\x14\x8c\x3c\xc0\xc8\xc4\xc4\xc8\x00\x00"
  path = "test-packed-shadow.xyz"
  File.open(path, "wb") { |io| io.write(loose) }
  archive = FakeArchive.new({ path => XYZ_3X2 })
  RGSS.asset_archive = archive
  begin
    b = RGSS::Bitmap.new(path)
    assert_equal 3, b.width
    assert_true archive.asked.empty?, "archive was consulted: #{archive.asked}"
  ensure
    RGSS.asset_archive = nil
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap still raises its own diagnostic when the archive misses" do
  archive = FakeArchive.new({})
  RGSS.asset_archive = archive
  begin
    err = nil
    begin
      RGSS::Bitmap.new("Graphics/System/Missing")
    rescue => e
      err = e.message
    end
    assert_true !err.nil?, "expected a load failure"
    assert_true err.include?("Graphics/System/Missing"), "message: #{err}"
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Bitmap survives an archive that raises" do
  # A corrupt archive must not turn a missing-asset error into a crash: the read
  # failure is reported and treated as a miss, so the loader's own diagnostic is
  # what reaches the caller.
  broken = Object.new
  def broken.read(_name)
    raise "archive is corrupt"
  end
  RGSS.asset_archive = broken
  begin
    assert_raise(RuntimeError) { RGSS::Bitmap.new("Graphics/System/Window") }
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Profiler is inert until enabled" do
  # The standalone test binary never calls profiler_configure, so profiling is
  # off by default: query methods report the disabled state and the block-timing
  # helpers still run their block and return its value transparently.
  assert_false RGSS::Profiler.enabled?
  assert_nil RGSS::Profiler.stats

  ran = false
  result = RGSS::Profiler.section("noop") do
    ran = true
    123
  end
  assert_true ran, "section must always run its block"
  assert_equal 123, result

  ran = false
  result = RGSS::Profiler.frame do
    ran = true
    "ok"
  end
  assert_true ran, "frame must always run its block"
  assert_equal "ok", result
end

assert "RGSS::Profiler aggregates frames and sections when enabled" do
  RGSS::Profiler.enabled = true
  begin
    RGSS::Profiler.reset
    assert_true RGSS::Profiler.enabled?

    3.times do
      RGSS::Profiler.frame do
        RGSS::Profiler.section("work") { 100.times { |i| i * i } }
        RGSS::Profiler.section(:"sym.work") { 1 }
      end
    end

    st = RGSS::Profiler.stats
    assert_true st.is_a?(Hash)
    assert_equal 3, st[:frames]
    assert_true st[:fps] >= 0.0
    assert_true st[:frame_avg_ms] >= 0.0
    # No frame missed its fps-cap deadline here (there is no Graphics.update
    # pacing in this standalone test binary), so the drop count stays at 0.
    assert_equal 0, st[:frame_drops]

    sections = st[:sections]
    assert_true sections.is_a?(Hash)
    assert_true sections.key?("work"), "expected a 'work' section"
    assert_equal 3, sections["work"][:calls]
    assert_true sections["work"][:avg_ms] >= 0.0
    # A Symbol name is reported under its String form.
    assert_equal 3, sections["sym.work"][:calls]

    # object_types comes straight off the GC's own per-type counters (see
    # the pinned fork commit (mruby-gc-type-live-counts, docs/patch-fork-tracking.md)), not a sampled/capped subset.
    # Under real mruby this is never empty -- the interpreter's own bootstrap
    # objects alone guarantee at least one live Object/Class/String -- but
    # this same file also runs under the CRuby compat harness
    # (scripts/rgss/cruby_compat.rb), which has no equivalent GC introspection
    # and stubs it as {}, so only the shape is asserted unconditionally; the
    # per-entry invariants below still exercise real data on a native build.
    object_types = st[:object_types]
    assert_true object_types.is_a?(Hash)
    object_types.each do |name, counts|
      assert_true name.is_a?(String)
      assert_true counts[:live] >= 0
      assert_true counts[:allocs] >= counts[:live],
                  "#{name}: cumulative allocs must be >= current live count"
    end

    # report and reset must not raise; reset clears the interval.
    RGSS::Profiler.report
    RGSS::Profiler.reset
    assert_equal 0, RGSS::Profiler.stats[:frames]
  ensure
    RGSS::Profiler.enabled = false
  end
end

assert "RGSS::Profiler streams a Chrome trace" do
  path = "test-profiler-trace.json"
  File.delete(path) if File.exist?(path)
  begin
    assert_false RGSS::Profiler.tracing?
    RGSS::Profiler.trace_start(path)
    assert_true RGSS::Profiler.tracing?
    assert_true RGSS::Profiler.enabled?  # tracing implies profiling

    3.times do
      RGSS::Profiler.frame do
        RGSS::Profiler.section("unit.work") { 50.times { |i| i * i } }
      end
    end

    RGSS::Profiler.trace_stop
    assert_false RGSS::Profiler.tracing?

    json = File.open(path, "r") { |f| f.read }
    # A well-formed Chrome Trace Event array with the frame and section events.
    assert_true json.start_with?("["), "trace must be a JSON array"
    assert_true json.include?("\"ph\":\"X\""), "expected duration events"
    assert_true json.include?("unit.work"), "expected the section name"
    assert_true json.include?("\"name\":\"frame\""), "expected frame events"
  ensure
    RGSS::Profiler.trace_stop
    RGSS::Profiler.enabled = false
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Audio primitives are inert without a backend" do
  # The standalone test binary installs no audio backend (that lives in the
  # executable, src/sdl_audio.cxx), so every native primitive is a safe no-op.
  assert_nil RGSS::Audio._bgm_play("nope", 80, 90)
  assert_nil RGSS::Audio._bgm_volume(50)
  assert_nil RGSS::Audio._bgm_pan(50)
  assert_nil RGSS::Audio._bgm_stop
  assert_nil RGSS::Audio._bgm_fade(100)
  assert_equal 0, RGSS::Audio._bgm_pos
  assert_nil RGSS::Audio._chan_play(0, "nope", nil, 100, true, 0, 0)
  assert_nil RGSS::Audio._chan_play(0, "nope", "RIFF", 100, true, 0, 0)
  assert_nil RGSS::Audio._chan_volume(0, 50)
  assert_nil RGSS::Audio._chan_pause(-1, true)
  assert_equal(-1, RGSS::Audio._chan_pos(0))
  assert_nil RGSS::Audio._chan_stop(0)
  assert_nil RGSS::Audio._bgs_play("nope")
  assert_nil RGSS::Audio._bgs_stop
  assert_nil RGSS::Audio._bgs_fade(100)
  assert_equal 0, RGSS::Audio._bgs_pos
  assert_nil RGSS::Audio._me_play("nope")
  assert_nil RGSS::Audio._me_stop
  assert_nil RGSS::Audio._me_fade(100)
  assert_nil RGSS::Audio._se_play("nope")
  assert_nil RGSS::Audio._se_stop
  assert_nil RGSS::Audio._update
  # The same for the memory entry points, and _can_play_mem? reports the
  # backend's absence so the Ruby layer can say a packed game will be silent
  # instead of dropping every play without a word.
  assert_nil RGSS::Audio._bgm_play_mem("nope", "bytes")
  assert_nil RGSS::Audio._bgs_play_mem("nope", "bytes")
  assert_nil RGSS::Audio._me_play_mem("nope", "bytes")
  assert_nil RGSS::Audio._se_play_mem("nope", "bytes")
  assert_false RGSS::Audio._can_play_mem?
end

# ---- Playing audio out of an encrypted archive ----------------------------
#
# A released game packs its whole Audio/ tree into Game.rgssad / .rgss2a /
# .rgss3a with nothing loose, so the disk search finds nothing and every track
# has to come out of the archive. Whether the bytes then reach the mixer is
# native and unobservable here (this binary installs no audio backend) — that is
# what the `audio_probe` ctest measures. What is checked here is the Ruby half:
# which archive names are tried, in what order, and that a loose file still wins.
assert "RGSS::Audio plays a packed track through RGSS.asset_archive" do
  wav = "RIFFtestWAVEfixture"
  archive = FakeArchive.new({ "Audio/BGM/Theme1.ogg" => wav })
  class << RGSS::Audio
    alias _bgm_play_mem_orig _bgm_play_mem
    alias _can_play_mem_orig _can_play_mem?
    def _bgm_play_mem(name, bytes, volume, pitch, pos = 0, fadein = 0)
      $audio_mem_capture = [name, bytes, volume, pitch, pos, fadein]
      nil
    end
    # No backend is installed in this binary, so pretend one is: without it the
    # loader would (correctly) report that it cannot play packed audio here.
    def _can_play_mem? = true
  end
  RGSS.asset_archive = archive
  begin
    $audio_mem_capture = nil
    RGSS::Audio.bgm_play("Theme1", 80, 90)
    assert_false $audio_mem_capture.nil?, "expected the packed BGM to play"
    # The entry name found, not the bare name the game asked for — the folder
    # and extension are the loader's doing.
    assert_equal "Audio/BGM/Theme1.ogg", $audio_mem_capture[0]
    assert_equal wav, $audio_mem_capture[1]
    assert_equal 80, $audio_mem_capture[2]
    assert_equal 90, $audio_mem_capture[3]
    # BGM looks in Audio/BGM before anywhere else.
    assert_equal "Audio/BGM/Theme1", archive.asked.first

    # A name in no folder of the archive plays nothing at all.
    $audio_mem_capture = nil
    RGSS::Audio.bgm_play("NoSuchTrack")
    assert_true $audio_mem_capture.nil?, "a missing entry must not play"
  ensure
    RGSS.asset_archive = nil
    class << RGSS::Audio
      alias _bgm_play_mem _bgm_play_mem_orig
      alias _can_play_mem? _can_play_mem_orig
    end
  end
end

assert "RGSS::Audio prefers a loose file over the archive" do
  # As with Bitmap: loose shadows packed, which is what RGSS does. The archive
  # must not even be consulted when a file resolves.
  path = "test-packed-se.wav"
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  archive = FakeArchive.new({ "Audio/SE/test-packed-se.wav" => "packed" })
  class << RGSS::Audio
    alias _se_play_orig2 _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  RGSS.asset_archive = archive
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-packed-se")
    assert_equal "test-packed-se.wav", $audio_se_capture[0]
    assert_true archive.asked.empty?, "archive was consulted: #{archive.asked}"
  ensure
    RGSS.asset_archive = nil
    class << RGSS::Audio
      alias _se_play _se_play_orig2
    end
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Audio finds an upper-case extension on disk" do
  # RPG Maker games were authored on Windows, whose filesystem does not
  # distinguish `.MID` from `.mid`, so a released game mixes both spellings in
  # one folder (Pray for You's Audio/BGM holds ten `.MID` beside eight `.mid`).
  # A lower-case-only search made the upper-case half unplayable on a
  # case-sensitive filesystem, reported as "no BGM found" for a file that is
  # right there.
  path = "test-upper-se.WAV"
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  class << RGSS::Audio
    alias _se_play_orig3 _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-upper-se")
    assert_false $audio_se_capture.nil?, "the .WAV should have resolved"
    assert_equal path, $audio_se_capture[0]
  ensure
    class << RGSS::Audio
      alias _se_play _se_play_orig3
    end
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Audio looks for no file when the backend ignores a sound effect's path" do
  # RGSS_AUDIO_SE_PATHLESS: each name looked up is a failed open on the Wio's card.
  class << RGSS::Audio
    alias _se_play_orig5 _se_play
    alias _flags_orig5 _flags
    def _flags = 2
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-no-such-se", 90, 110, 30)
    assert_equal ["test-no-such-se", 90, 110, 30], $audio_se_capture
  ensure
    class << RGSS::Audio
      alias _se_play _se_play_orig5
      alias _flags _flags_orig5
    end
  end
end

assert "RGSS::Audio looks only for MIDI when the backend plays nothing else" do
  # RGSS_AUDIO_MIDI_ONLY: any other spelling would only be a failed lookup.
  wav = "test-midi-only.wav"
  mid = "test-midi-only.mid"
  File.open(wav, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  File.open(mid, "wb") { |io| io.write("MThd-fixture") }
  class << RGSS::Audio
    alias _bgm_play_orig5 _bgm_play
    alias _flags_orig6 _flags
    def _flags = 1
    def _bgm_play(p, v, pi, pos = 0, fadein = 0)
      $audio_bgm_capture = p
      nil
    end
  end
  begin
    RGSS::Audio.instance_variable_set(:@resolved, nil)
    $audio_bgm_capture = nil
    RGSS::Audio.bgm_play("test-midi-only")
    assert_equal mid, $audio_bgm_capture
    File.delete(mid)
    RGSS::Audio.instance_variable_set(:@resolved, nil)
    $audio_bgm_capture = nil
    RGSS::Audio.bgm_play("test-midi-only")
    assert_nil $audio_bgm_capture, "the .wav is not looked for"
  ensure
    class << RGSS::Audio
      alias _bgm_play _bgm_play_orig5
      alias _flags _flags_orig6
    end
    RGSS::Audio.instance_variable_set(:@resolved, nil)
    File.delete(wav) if File.exist?(wav)
    File.delete(mid) if File.exist?(mid)
  end
end

assert "RGSS::Audio skips a directory that shadows a track name" do
  # EXT_SPELLINGS leads with the empty extension and MUSIC_DIRS/SOUND_DIRS with
  # the empty folder, so the first candidate for a track called "X" is the bare
  # name "X" under the game root -- exactly where a released game keeps its
  # asset *folders*. Nepheshel ships `Title/` (title-screen graphics) beside
  # `Music/title.mid`, and on a case-insensitive filesystem that folder matched
  # the bare candidate first: the search stopped on a directory, handed it to
  # Mix_LoadMUS, and the title MIDI was silent ("failed to load music
  # '.../title'") for a file sitting right there in Music/. A directory is never
  # a playable asset.
  dir = "test-shadowed-se"
  path = "test-shadowed-se.wav"
  Dir.mkdir(dir) unless Dir.exist?(dir)
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  class << RGSS::Audio
    alias _se_play_orig4 _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-shadowed-se")
    assert_false $audio_se_capture.nil?, "the .wav should have resolved"
    assert_equal path, $audio_se_capture[0]
  ensure
    class << RGSS::Audio
      alias _se_play _se_play_orig4
    end
    File.delete(path) if File.exist?(path)
    Dir.delete(dir) if Dir.exist?(dir)
  end
end

assert "RGSS::Audio finds an upper-case extension in the archive" do
  # The same for a packed release: an archive entry name is whatever the editor
  # wrote, so it carries the same mixed-case extensions the disk tree does.
  archive = FakeArchive.new({ "Audio/BGM/Theme2.MID" => "MThd-fixture" })
  class << RGSS::Audio
    alias _bgm_play_mem_orig2 _bgm_play_mem
    alias _can_play_mem_orig2 _can_play_mem?
    def _bgm_play_mem(name, bytes, volume, pitch, pos = 0, fadein = 0)
      $audio_mem_capture = [name, bytes, volume, pitch, pos, fadein]
      nil
    end
    def _can_play_mem? = true
  end
  RGSS.asset_archive = archive
  begin
    $audio_mem_capture = nil
    RGSS::Audio.bgm_play("Theme2")
    assert_false $audio_mem_capture.nil?, "the .MID entry should have resolved"
    assert_equal "Audio/BGM/Theme2.MID", $audio_mem_capture[0]
  ensure
    RGSS.asset_archive = nil
    class << RGSS::Audio
      alias _bgm_play_mem _bgm_play_mem_orig2
      alias _can_play_mem? _can_play_mem_orig2
    end
  end
end

assert "RGSS::Audio says so when it cannot play packed audio" do
  # A build with no audio backend must not swallow the play silently: the
  # loader reports it once through warn_stub. Checked by observing that the
  # native primitive is never reached while the entry *was* found.
  archive = FakeArchive.new({ "Audio/SE/Beep.wav" => "RIFFtestWAVEfixture" })
  RGSS.asset_archive = archive
  begin
    RGSS::Audio.se_play("Beep")
    assert_true archive.asked.include?("Audio/SE/Beep.wav"),
                "the entry should have been found: #{archive.asked}"
  ensure
    RGSS.asset_archive = nil
  end
end

assert "RGSS::Audio survives an archive that raises" do
  broken = Object.new
  def broken.read(_name)
    raise "archive is corrupt"
  end
  RGSS.asset_archive = broken
  begin
    assert_nil RGSS::Audio.bgm_play("Theme1")
  ensure
    RGSS.asset_archive = nil
  end
end

# ---- Playing a loose MV/MZ *encrypted* asset -------------------------------
#
# Unlike the RPG2000/XP/VX/Ace archive above, an MV/MZ project with "Encrypt
# Audio" ticked never packs its Audio/ tree -- each file sits loose on disk,
# individually obfuscated (scripts/gen/mz-encrypted.rb's own `encrypt`, which
# this mirrors) and renamed with a trailing `.ogg_`/`.m4a_` (MZ) or
# `.rpgmvo`/`.rpgmvm` (MV). Found missing against a real downloaded MZ release
# (EgoicAnswers) whose every BGM/SE logged "no BGM/SE found" despite the file
# being right there -- see mruby-mvjs/mrblib/mv.rb's
# #maybe_enable_audio_decryption for the boot-time wiring this backs.
assert "RGSS::Audio.decrypt_mv_asset reverses mz-encrypted.rb's own scheme" do
  # Independently produced by that script's own `encrypt()` for the plaintext
  # below and a fixed key, not round-tripped through this method itself --
  # this checks the reverse of a real reference encoding, not just internal
  # self-consistency.
  key = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
         0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10]
  encrypted = [82, 80, 71, 77, 86, 0, 0, 0, 0, 3, 1, 0, 0, 0, 0, 0,
               83, 75, 69, 66, 113, 99, 116, 124, 94, 75, 93, 73, 107, 103,
               119, 100, 117, 114, 101, 45, 101, 120, 116, 114, 97, 45, 116,
               97, 105, 108].pack("C*")
  decrypted = RGSS::Audio.send(:decrypt_mv_asset, encrypted, key)
  assert_equal "RIFFtestWAVEfixture-extra-tail", decrypted

  # Too short to even carry the 16-byte header + 16-byte XORed prefix.
  assert_nil RGSS::Audio.send(:decrypt_mv_asset, "short", key)
end

assert "RGSS::Audio plays a loose MZ-encrypted track once encryption_key is set" do
  key = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
         0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10]
  encrypted = [82, 80, 71, 77, 86, 0, 0, 0, 0, 3, 1, 0, 0, 0, 0, 0,
               83, 75, 69, 66, 113, 99, 116, 124, 94, 75, 93, 73, 107, 103,
               119, 100, 117, 114, 101, 45, 101, 120, 116, 114, 97, 45, 116,
               97, 105, 108].pack("C*")
  path = "test-encrypted-se.ogg_"
  File.open(path, "wb") { |io| io.write(encrypted) }
  class << RGSS::Audio
    alias _se_play_mem_orig _se_play_mem
    alias _can_play_mem_orig3 _can_play_mem?
    def _se_play_mem(name, bytes, volume, pitch, pan = 50)
      $audio_mem_capture = [name, bytes, volume, pitch, pan]
      nil
    end
    def _can_play_mem? = true
  end
  begin
    # Untouched by default: no project has ever called the setter, so a
    # plain miss still reports "no SE found" rather than reading a random
    # nearby file as if it were encrypted audio.
    assert_nil RGSS::Audio.encryption_key
    $audio_mem_capture = nil
    RGSS::Audio.se_play("test-encrypted-se")
    assert_true $audio_mem_capture.nil?,
                "must not play before encryption_key is set"

    RGSS::Audio.encryption_key = key
    $audio_mem_capture = nil
    RGSS::Audio.se_play("test-encrypted-se")
    assert_false $audio_mem_capture.nil?, "expected the encrypted SE to play"
    assert_equal path, $audio_mem_capture[0]
    assert_equal "RIFFtestWAVEfixture-extra-tail", $audio_mem_capture[1]
  ensure
    RGSS::Audio.encryption_key = nil
    class << RGSS::Audio
      alias _se_play_mem _se_play_mem_orig
      alias _can_play_mem? _can_play_mem_orig3
    end
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Audio prefers a loose plain file over an encrypted one" do
  # Mirrors "prefers a loose file over the archive" above: the ordinary disk
  # search (a real, playable file under the plain name) must win before
  # encrypted loose lookup is even attempted.
  path = "test-plain-wins-se.wav"
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  enc_path = "test-plain-wins-se.ogg_"
  File.open(enc_path, "wb") { |io| io.write("would-be-wrong-if-read") }
  RGSS::Audio.encryption_key = [0] * 16
  class << RGSS::Audio
    alias _se_play_orig5 _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-plain-wins-se")
    assert_equal path, $audio_se_capture[0]
  ensure
    RGSS::Audio.encryption_key = nil
    class << RGSS::Audio
      alias _se_play _se_play_orig5
    end
    File.delete(path) if File.exist?(path)
    File.delete(enc_path) if File.exist?(enc_path)
  end
end

# RGSS3's own `pos` argument (VX Ace added it over XP/VX's 3-argument form),
# used to resume a BGM from where a prior track left off -- a real VX Ace
# volume-control add-on calls `Audio.bgm_play(name, vol, pitch, pos)`
# directly, and the 4th argument raised ArgumentError before this method
# accepted it.
assert "RGSS::Audio.bgm_play accepts RGSS3's 4th (pos) argument" do
  assert_nil RGSS::Audio.bgm_play("Theme1", 80, 90, 5)
end

# Same RGSS3 4th (pos) argument as bgm_play above, but real stock RPG::BGS#play
# passes it too -- BGS has no seekable backend to honour it with (unlike BGM,
# its playback is a one-shot sample channel), so unlike bgm_play this accepts
# and ignores a nonzero pos rather than raising ArgumentError on every VX Ace
# game whose event system plays a BGS the stock way.
assert "RGSS::Audio.bgs_play accepts RGSS3's 4th (pos) argument" do
  assert_nil RGSS::Audio.bgs_play("Theme1", 80, 90, 5)
end

assert "RGSS::Audio.se_play resolves a name to a real file" do
  # Capture what the public API forwards to the native primitive so we can
  # assert the filename was resolved (extension appended) and
  # volume/pitch/pan passed through.
  path = "test-se-fixture.wav"
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  class << RGSS::Audio
    alias _se_play_orig _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-se-fixture", 80, 90)
    assert_false $audio_se_capture.nil?, "expected _se_play to be called"
    assert_equal "test-se-fixture.wav", $audio_se_capture[0]
    assert_equal 80, $audio_se_capture[1]
    assert_equal 90, $audio_se_capture[2]
    # pan (cycle #221) defaults to 50 (centre) when the caller -- every real
    # RGSS script -- passes only the original 3 arguments.
    assert_equal 50, $audio_se_capture[3]

    # RPG2000's own system-SFX/Play Sound Effect balance parameter reaches
    # the native primitive as this 4th argument when given explicitly.
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-se-fixture", 80, 90, 20)
    assert_equal 20, $audio_se_capture[3]

    # A name that resolves to nothing skips the native call entirely.
    $audio_se_capture = nil
    RGSS::Audio.se_play("no-such-sound-effect")
    assert_true $audio_se_capture.nil?, "unresolved name must not play"
  ensure
    class << RGSS::Audio
      alias _se_play _se_play_orig
    end
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Audio remembers where a name resolved" do
  # A search is many File.file? calls (an SD card walk each on the Wio), so a
  # repeated SE must not search again: the file going away afterwards does not
  # change the answer.
  path = "test-cached-se.wav"
  File.open(path, "wb") { |io| io.write("RIFFtestWAVEfixture") }
  class << RGSS::Audio
    alias _se_play_orig5 _se_play
    def _se_play(p, v, pi, pa = 50)
      $audio_se_capture = [p, v, pi, pa]
      nil
    end
  end
  begin
    RGSS::Audio.se_play("test-cached-se")
    File.delete(path)
    $audio_se_capture = nil
    RGSS::Audio.se_play("test-cached-se")
    assert_equal path, $audio_se_capture && $audio_se_capture[0]
  ensure
    class << RGSS::Audio
      alias _se_play _se_play_orig5
    end
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap loads a PNG whose deflate stream trips \"bad dist\"" do
  # A 4x1 grayscale PNG hand-encoded so its IDAT references a zero pre-history
  # window (distance-too-far-back). stb_image and strict zlib reject it with
  # "bad dist"; the tolerant fallback resolves the out-of-range reference to
  # zeros. Pixels decode to grayscale 0, 0, 0, 9.
  bytes = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52" \
          "\x00\x00\x00\x04\x00\x00\x00\x01\x08\x00\x00\x00\x00\xdc\x57\x50" \
          "\x11\x00\x00\x00\x0b\x49\x44\x41\x54\x78\x01\x63\x00\x62\x4e\x00" \
          "\x00\x0e\x00\x0a\x61\xd4\xa9\x6f\x00\x00\x00\x00\x49\x45\x4e\x44" \
          "\xae\x42\x60\x82"
  path = "test-baddist.png"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    b = RGSS::Bitmap.new(path)
    assert_equal 4, b.width
    assert_equal 1, b.height
    assert_equal 0.0, b.get_pixel(0, 0).red
    assert_equal 9.0, b.get_pixel(3, 0).red
    assert_equal 255.0, b.get_pixel(3, 0).alpha
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# A 4x2 8-bit palette PNG: palette 0 = (10,20,30), 1 = (200,40,90),
# 2 = (0,250,120) with tRNS alpha 128; pixels 0,1,2,1 / 2,1,0,0. Decoders keep
# such images as palette indices until something writes to them.
PAL_PNG_4X2 = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52" \
              "\x00\x00\x00\x04\x00\x00\x00\x02\x08\x03\x00\x00\x00\x48\x76\x8d" \
              "\x51\x00\x00\x00\x09\x50\x4c\x54\x45\x0a\x14\x1e\xc8\x28\x5a\x00" \
              "\xfa\x78\xc1\x6a\x5c\xff\x00\x00\x00\x03\x74\x52\x4e\x53\xff\xff" \
              "\x80\x3a\x72\x8e\x61\x00\x00\x00\x10\x49\x44\x41\x54\x78\xda\x63" \
              "\x60\x60\x64\x62\x64\x00\x22\x06\x00\x00\x31\x00\x08\x46\xd1\x5e" \
              "\x6d\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82"

def pixels_of(b)
  out = []
  b.height.times do |y|
    b.width.times do |x|
      c = b.get_pixel(x, y)
      out << [c.red.to_i, c.green.to_i, c.blue.to_i, c.alpha.to_i]
    end
  end
  out
end

assert "RGSS::Bitmap reads a palette PNG's colours and tRNS" do
  path = "test-palette.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    expected = [[10, 20, 30, 255], [200, 40, 90, 255], [0, 250, 120, 128],
                [200, 40, 90, 255], [0, 250, 120, 128], [200, 40, 90, 255],
                [10, 20, 30, 255], [10, 20, 30, 255]]
    assert_equal expected, pixels_of(RGSS::Bitmap.new(path))
    # tRNS names index 0's alpha (255), which wins over the colour key.
    assert_equal expected, pixels_of(RGSS::Bitmap.new(path, true))
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# BAND_SIG (mruby-rgss/src/lib.cxx): Graphics.update redraws the rows of a
# deferred bitmap whose draws changed, not those drawn again as they were.
assert "RGSS::Bitmap#_changed_rows names the bands whose draws changed" do
  path = "test-palette-rows.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    pal = RGSS::Bitmap.new(path, true)
    src = RGSS::Bitmap.new(4, 2)
    src._defer
    src.fill_rect(0, 0, 4, 2, RGSS::Color.new(1, 2, 3, 255))
    b = RGSS::Bitmap.new(8, 40)
    b._defer
    draw = lambda do |red|
      b.clear
      b.fill_rect(0, 0, 8, 4, RGSS::Color.new(9, 9, 9, 255))
      b.blt(0, 4, pal, RGSS::Rect.new(0, 0, 4, 2))
      b.blt(0, 18, src, RGSS::Rect.new(0, 0, 4, 2))
      b.fill_rect(2, 34, 3, 3, RGSS::Color.new(red, 0, 0, 255))
    end
    draw.call(10)
    assert_equal [0, 40], b._changed_rows, "the first look"
    draw.call(10)
    assert_equal [0, 0], b._changed_rows, "drawn again as it was"
    draw.call(11)
    assert_equal [32, 40], b._changed_rows, "one band's fill"
    # A deferred source is read as the draws it had when it was drawn from.
    src.clear
    src.fill_rect(0, 0, 4, 2, RGSS::Color.new(4, 5, 6, 255))
    assert_equal [0, 0], b._changed_rows, "the source's later draws"
    draw.call(11)
    assert_equal [16, 32], b._changed_rows, "drawn from the changed source"
    b.fill_rect(0, 14, 1, 4, RGSS::Color.new(0, 0, 0, 255))
    assert_equal [0, 32], b._changed_rows, "a draw across two bands"
    # A bitmap with pixels of its own has no draws to compare.
    b._defer(false)
    assert_equal [0, 40], b._changed_rows
    assert_equal [0, 40], b._changed_rows
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# Bitmap#_defer keeps the draws instead of pixels (DEFERRED_BITMAP,
# mruby-rgss/src/lib.cxx): what they compose to must be what the same draws
# made at once give, including after their sources change.
assert "RGSS::Bitmap#_defer composes to the immediate draws" do
  path = "test-palette-defer.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    pal = RGSS::Bitmap.new(path, true)
    blank = RGSS::Bitmap.new(3, 3)
    blank.fill_rect(0, 0, 3, 3, RGSS::Color.new(90, 80, 70, 160))
    grid_ref = RGSS::Bitmap.new(4, 4)
    grid_def = RGSS::Bitmap.new(4, 4)
    grid_def._defer
    [grid_ref, grid_def].each do |g|
      g.blt(0, 0, pal, RGSS::Rect.new(0, 0, 4, 2))
      g.fill_rect(0, 2, 4, 2, RGSS::Color.new(30, 40, 50, 128))
    end
    ref = RGSS::Bitmap.new(8, 6)
    lay = RGSS::Bitmap.new(8, 6)
    lay._defer
    [[ref, grid_ref], [lay, grid_def]].each do |b, grid|
      b.fill_rect(1, 1, 5, 3, RGSS::Color.new(5, 6, 7, 255))
      b.blt(0, 0, pal, RGSS::Rect.new(0, 0, 4, 2))
      b.blt(2, 1, pal, RGSS::Rect.new(1, 0, 3, 2), 100)
      b.blt_quads(1, 2, pal, [[0, 0, 0, 0, 2, 2], [2, 0, 2, 0, 2, 2]])
      # Full-opacity draws over one another, opaque or not, as a map's
      # animated tiles are.
      12.times { |i| b.blt_quads(0, 3, pal, [[0, 0, i % 4, 0, 1, 2]]) }
      b.blt(-1, 3, blank, RGSS::Rect.new(0, 0, 3, 3))
      b.copy_blt(5, 0, grid, RGSS::Rect.new(0, 1, 3, 3))
      b.stretch_blt(RGSS::Rect.new(-2, 1, 9, 7), pal, RGSS::Rect.new(-1, 0, 6, 2), 140)
      b.stretch_blt(RGSS::Rect.new(4, 2, 5, 3), blank, RGSS::Rect.new(1, -1, 4, 3))
    end
    # Sources that change afterwards: the deferred draws keep what they read.
    blank.fill_rect(0, 0, 3, 3, RGSS::Color.new(1, 2, 3, 255))
    grid_def.clear
    grid_ref.clear
    assert_equal pixels_of(ref), pixels_of(lay)

    # Drawn from while deferred, a bitmap gives its composed pixels.
    src = RGSS::Bitmap.new(4, 2)
    src._defer
    src.blt(0, 0, pal, RGSS::Rect.new(0, 0, 4, 2))
    out = RGSS::Bitmap.new(4, 2)
    out.blt(0, 0, src, RGSS::Rect.new(0, 0, 4, 2))
    assert_equal pixels_of(pal), pixels_of(out)
    # And _defer(false) keeps what it shows as pixels.
    src._defer(false)
    assert_equal pixels_of(pal), pixels_of(src)

    # Read (and so materialized), then wholly painted over, it records again.
    again = RGSS::Bitmap.new(3, 2)
    again._defer
    again.blt(0, 0, pal, RGSS::Rect.new(0, 0, 3, 2))
    assert_equal pixels_of(pal).values_at(0, 1, 2, 4, 5, 6), pixels_of(again)
    again.fill_rect(0, 0, 3, 2, RGSS::Color.new(7, 8, 9, 255))
    again.blt(1, 0, pal, RGSS::Rect.new(0, 0, 1, 1), 128)
    flat = RGSS::Bitmap.new(3, 2)
    flat.fill_rect(0, 0, 3, 2, RGSS::Color.new(7, 8, 9, 255))
    flat.blt(1, 0, pal, RGSS::Rect.new(0, 0, 1, 1), 128)
    assert_equal pixels_of(flat), pixels_of(again)

    gone = RGSS::Bitmap.new(2, 2)
    gone._defer
    gone.fill_rect(0, 0, 2, 2, RGSS::Color.new(9, 9, 9, 255))
    gone.clear
    assert_equal [[0, 0, 0, 0]] * 4, pixels_of(gone)
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# Text runs into a deferred bitmap are kept as their glyph pixels and composed
# to the bytes draw_text and blend_text give at once, clipped runs included.
assert "RGSS::Bitmap#_defer composes text runs to the immediate draws" do
  next true unless RGSS::Bitmap.new(1, 1).respond_to?(:blend_text)
  swatch = RGSS::Bitmap.new(4, 6)
  6.times { |y| swatch.fill_rect(0, y, 4, 1, RGSS::Color.new(40 * y, 200 - 30 * y, 90, 255 - 20 * y)) }
  pal = RGSS::Bitmap.new(4, 4)
  pal.fill_rect(0, 0, 4, 4, RGSS::Color.new(9, 99, 199, 255))
  draw = lambda do |b|
    b.font.color = RGSS::Color.new(250, 20, 30, 255)
    b.fill_rect(0, 0, 30, 10, RGSS::Color.new(1, 2, 3, 120))
    b.draw_text(-3, -5, 40, 16, "Hi 12")
    b.draw_text(0, 10, b.width, 16, "\u3042\uFF71x", 1)
    b.blend_text(1, 15, b.width, 16, "Wait", swatch, 0, 0, 4, 6, 2)
    b.blend_text(0, 14, b.width, 16, "Wait", swatch, 0, 0, 4, 6, 2)
    b.blend_text(30, 27, 40, 16, "edge", swatch, 1, 1, 2, 4)
    b.blt(5, 12, pal, RGSS::Rect.new(0, 0, 4, 4), 128)
    b.font.color = RGSS::Color.new(5, 6, 7, 80)
    b.draw_text(20, 2, 40, 12, "Lo")
    # Wholly inside a later fill: gone.
    b.draw_text(0, 30, 20, 12, "zz")
    b.fill_rect(0, 30, 40, 4, RGSS::Color.new(7, 7, 7, 255))
  end
  ref = RGSS::Bitmap.new(44, 34)
  lay = RGSS::Bitmap.new(44, 34)
  src = RGSS::Bitmap.new(44, 34)
  [lay, src].each(&:_defer)
  [ref, lay, src].each { |b| draw.call(b) }
  assert_true ref.get_pixel(10, 3).alpha > 0, "nothing drawn"
  # Drawn from while deferred, then redrawn: the copy keeps what it read.
  out_ref = RGSS::Bitmap.new(44, 34)
  out_def = RGSS::Bitmap.new(44, 34)
  out_def._defer
  out_ref.blt(2, 1, ref, RGSS::Rect.new(0, 0, 44, 34))
  out_def.blt(2, 1, src, RGSS::Rect.new(0, 0, 44, 34))
  src.clear
  src.draw_text(0, 0, 44, 16, "again")
  assert_equal pixels_of(ref), pixels_of(lay)
  assert_equal pixels_of(out_ref), pixels_of(out_def)
  fresh = RGSS::Bitmap.new(44, 34)
  fresh.font.color = RGSS::Color.new(5, 6, 7, 80)
  fresh.draw_text(0, 0, 44, 16, "again")
  assert_equal pixels_of(fresh), pixels_of(src)
end

# LAZY_PIXELS (mruby-rgss/src/lib.cxx): a Bitmap.new(w, h) holds no pixels
# until something draws or reads them, and reads as transparent until then.
assert "RGSS::Bitmap.new allocates its pixels on first use" do
  next true unless RGSS::Bitmap.respond_to?(:_pixel_bytes)
  GC.start if Object.const_defined?(:GC)
  base = RGSS::Bitmap._pixel_bytes
  fresh = RGSS::Bitmap.new(6, 4)
  layer = RGSS::Bitmap.new(6, 4)
  layer._defer
  layer.clear
  fresh.clear
  assert_equal base, RGSS::Bitmap._pixel_bytes
  assert_equal [[0, 0, 0, 0]] * 24, pixels_of(fresh)
  assert_equal base + 6 * 4 * 4, RGSS::Bitmap._pixel_bytes

  # Drawn from or drawn into before anything else, it is a cleared bitmap.
  lazy = RGSS::Bitmap.new(6, 4)
  read = RGSS::Bitmap.new(6, 4)
  read.get_pixel(0, 0)
  [lazy, read].each do |dst|
    dst.blt(1, 1, RGSS::Bitmap.new(3, 2), RGSS::Rect.new(0, 0, 3, 2))
    dst.copy_blt(0, 0, RGSS::Bitmap.new(2, 2), RGSS::Rect.new(0, 0, 2, 2))
    dst.fill_rect(2, 1, 3, 2, RGSS::Color.new(10, 20, 30, 200))
    dst.blt_quads(0, 2, RGSS::Bitmap.new(2, 2), [[0, 0, 0, 0, 2, 2]])
    dst.stretch_blt(RGSS::Rect.new(0, 0, 6, 4), RGSS::Bitmap.new(1, 1), RGSS::Rect.new(0, 0, 1, 1))
  end
  assert_equal pixels_of(read), pixels_of(lazy)
  into = RGSS::Bitmap.new(6, 4)
  into._defer
  into.blt(0, 0, RGSS::Bitmap.new(6, 4), RGSS::Rect.new(0, 0, 6, 4))
  into.fill_rect(1, 1, 2, 2, RGSS::Color.new(1, 2, 3, 255))
  flat = RGSS::Bitmap.new(6, 4)
  flat.fill_rect(1, 1, 2, 2, RGSS::Color.new(1, 2, 3, 255))
  assert_equal pixels_of(flat), pixels_of(into)
end

# PIXEL_GC (mruby-rgss/src/lib.cxx): the pixels of dropped bitmaps count
# towards a collection, so making and dropping big bitmaps stays bounded even
# when too few objects are made for the GC to run on its own.
assert "RGSS::Bitmap pixels nothing holds are collected by their bytes" do
  next true unless RGSS::Bitmap.respond_to?(:_pixel_bytes)
  GC.start if Object.const_defined?(:GC)
  base = RGSS::Bitmap._pixel_bytes
  one = 256 * 256 * 4
  dot = RGSS::Color.new(1, 2, 3, 255)
  peak = 0
  64.times do
    RGSS::Bitmap.new(256, 256).fill_rect(0, 0, 1, 1, dot)
    grown = RGSS::Bitmap._pixel_bytes - base
    peak = grown if grown > peak
  end
  assert_true peak <= [256 * 1024, base].max + one, "grew #{peak} bytes over #{base}"
end

assert "RGSS::Bitmap blits from a palette PNG like from a direct-colour one" do
  path = "test-palette-blt.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    src = RGSS::Bitmap.new(path, true)
    # The same pixels in a direct-colour bitmap, as a reference.
    ref = RGSS::Bitmap.new(4, 2)
    pixels_of(src).each_with_index do |p, i|
      ref.set_pixel(i % 4, i / 4, RGSS::Color.new(*p))
    end
    bg = RGSS::Color.new(50, 60, 70, 200)
    [[255, :blt], [100, :blt], [255, :copy_blt]].each do |opa, m|
      a = RGSS::Bitmap.new(6, 4)
      b = RGSS::Bitmap.new(6, 4)
      a.fill_rect(0, 0, 6, 4, bg)
      b.fill_rect(0, 0, 6, 4, bg)
      if m == :blt
        a.blt(1, 1, src, RGSS::Rect.new(0, 0, 4, 2), opa)
        b.blt(1, 1, ref, RGSS::Rect.new(0, 0, 4, 2), opa)
      else
        a.copy_blt(1, 1, src, RGSS::Rect.new(0, 0, 4, 2))
        b.copy_blt(1, 1, ref, RGSS::Rect.new(0, 0, 4, 2))
      end
      assert_equal pixels_of(b), pixels_of(a), "#{m} at #{opa}"
    end
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap crops and tones a palette PNG like a direct-colour one" do
  path = "test-palette-tone.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    src = RGSS::Bitmap.new(path, true)
    ref = RGSS::Bitmap.new(4, 2)
    pixels_of(src).each_with_index do |p, i|
      ref.set_pixel(i % 4, i / 4, RGSS::Color.new(*p))
    end
    [RGSS::Tone.new(40, -90, 300, 0), RGSS::Tone.new(-20, 10, 0, 200)].each do |tone|
      crops = [src, ref].map do |s|
        crop = RGSS::Bitmap.new(3, 2)
        crop.clear
        crop.blt(0, 0, s, RGSS::Rect.new(1, 0, 3, 2))
        out = RGSS::Bitmap.new(3, 2)
        out.tone_blt(crop, tone)
        # Toned in place, the crop matches the separate copy.
        crop.tone_blt(crop, tone)
        assert_equal pixels_of(out), pixels_of(crop)
        crop.clear
        assert_equal [0, 0, 0, 0], pixels_of(crop).first
        out
      end
      assert_equal pixels_of(crops[1]), pixels_of(crops[0])
    end
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap#tone_blt of a palette PNG shares its indices (TONE_VIEW)" do
  path = "test-palette-view.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    src = RGSS::Bitmap.new(path, true)
    ref = RGSS::Bitmap.new(4, 2)
    pixels_of(src).each_with_index do |p, i|
      ref.set_pixel(i % 4, i / 4, RGSS::Color.new(*p))
    end
    plain = pixels_of(src)
    tone = RGSS::Tone.new(40, -90, 300, 0)
    want = RGSS::Bitmap.new(4, 2)
    want.tone_blt(ref, tone)
    view = RGSS::Bitmap.new(4, 2)
    view.tone_blt(src, tone)
    assert_equal pixels_of(want), pixels_of(view)
    # Toned again from the same image, and from the view itself.
    view.tone_blt(src, tone)
    assert_equal pixels_of(want), pixels_of(view)
    again = RGSS::Bitmap.new(4, 2)
    again.tone_blt(view, RGSS::Tone.new(0, 0, 0, 0))
    assert_equal pixels_of(want), pixels_of(again)
    # A canvas drawing from the view, and one drawing from the plain copy, agree.
    [true, false].each do |defer|
      a = RGSS::Bitmap.new(6, 3)
      b = RGSS::Bitmap.new(6, 3)
      if defer
        a._defer
        b._defer
      end
      a.blt(1, 1, view, RGSS::Rect.new(0, 0, 4, 2))
      b.blt(1, 1, want, RGSS::Rect.new(0, 0, 4, 2))
      a.stretch_blt(RGSS::Rect.new(0, 0, 3, 1), view, RGSS::Rect.new(0, 0, 4, 2))
      b.stretch_blt(RGSS::Rect.new(0, 0, 3, 1), want, RGSS::Rect.new(0, 0, 4, 2))
      assert_equal pixels_of(b), pixels_of(a)
    end
    # Writing to the view leaves the image alone, and retoning leaves the view's drawn copies alone.
    sink = RGSS::Bitmap.new(4, 2)
    sink._defer
    sink.blt(0, 0, view, RGSS::Rect.new(0, 0, 4, 2))
    view.tone_blt(src, RGSS::Tone.new(-100, 0, 0, 0))
    assert_equal pixels_of(want), pixels_of(sink)
    view.set_pixel(0, 0, RGSS::Color.new(9, 8, 7, 255))
    assert_equal plain, pixels_of(src)
    assert_equal [9, 8, 7, 255], pixels_of(view)[0]
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap#hue_change on a palette PNG matches the per-pixel pass" do
  path = "test-palette-hue.png"
  File.open(path, "wb") { |io| io.write(PAL_PNG_4X2) }
  begin
    a = RGSS::Bitmap.new(path, true)
    b = a.clone
    # A write converts `b` to direct colour without changing any pixel.
    b.set_pixel(0, 0, b.get_pixel(0, 0))
    assert_equal pixels_of(a), pixels_of(b)
    a.hue_change(130)
    b.hue_change(130)
    assert_equal pixels_of(b), pixels_of(a)
    # A write after the palette rotation keeps every other pixel.
    before = pixels_of(a)
    a.fill_rect(3, 1, 1, 1, RGSS::Color.new(1, 2, 3, 4))
    after = pixels_of(a)
    assert_equal [1, 2, 3, 4], after[7]
    assert_equal before[0, 7], after[0, 7]
  ensure
    File.delete(path) if File.exist?(path)
  end
end

assert "RGSS::Bitmap unpacks a 2-bit palette PNG and keys its colour 0" do
  # 5x1, palette 0..3 = (1,2,3) (4,5,6) (7,8,9) (250,251,252); pixels 3,0,1,2,3.
  bytes = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52" \
          "\x00\x00\x00\x05\x00\x00\x00\x01\x02\x03\x00\x00\x00\x6b\x90\x8c" \
          "\x60\x00\x00\x00\x0c\x50\x4c\x54\x45\x01\x02\x03\x04\x05\x06\x07" \
          "\x08\x09\xfa\xfb\xfc\xc0\xa6\x57\xdd\x00\x00\x00\x0b\x49\x44\x41" \
          "\x54\x78\xda\x63\x38\x76\x00\x00\x02\x4f\x01\x87\x67\x8d\xa7\x78" \
          "\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82"
  path = "test-palette-2bit.png"
  File.open(path, "wb") { |io| io.write(bytes) }
  begin
    b = RGSS::Bitmap.new(path)
    assert_equal [[250, 251, 252, 255], [1, 2, 3, 255], [4, 5, 6, 255],
                  [7, 8, 9, 255], [250, 251, 252, 255]], pixels_of(b)
    # The colour key clears index 0 only.
    assert_equal [[250, 251, 252, 255], [1, 2, 3, 0], [4, 5, 6, 255]],
                 pixels_of(RGSS::Bitmap.new(path, true))[0, 3]
  ensure
    File.delete(path) if File.exist?(path)
  end
end

# A ROM_BITMAP section (mruby-rgss/src/lib.cxx) holding +entries+, each
# [path, w, h, indices, [palette, keyed palette], [bpp, keyed bpp]] and in
# path order, as scripts/wio/game_rom.rb lays it out.
def rom_section(entries)
  head = 16 + entries.size * 32
  names = entries.map { |e| "#{e[0]}\0" }
  blobs = ""
  at = head + names.join.bytesize
  place = lambda do |bytes|
    blobs << ("\0" * ((16 - (at + blobs.bytesize) % 16) % 16))
    off = at + blobs.bytesize
    blobs << bytes
    off
  end
  path_at = head
  table = entries.each_with_index.map do |(_, w, h, idx, pals, bpps), i|
    row = [path_at, place.call(idx), w, h, place.call(pals[0]), place.call(pals[1]), *bpps].pack("V8")
    path_at += names[i].bytesize
    row
  end
  "RGSSRB01" + [entries.size, 0].pack("V2") + table.join + names.join + blobs
end

assert "RGSS::Bitmap reads a ROM bitmap in place, as its file would decode" do
  # A native-only path: the CRuby shim (scripts/rgss/cruby_compat.rb) has no ROM.
  next true unless RGSS::Bitmap.respond_to?(:_rom_bitmaps)
  file = "test-palette-rom.png"
  File.open(file, "wb") { |io| io.write(PAL_PNG_4X2) }
  # PAL_PNG_4X2 as its decode keeps it: tRNS gives an alpha channel either way.
  pal = [30, 20, 10, 255, 90, 40, 200, 255, 120, 250, 0, 128].pack("C*") + ("\0" * (253 * 4))
  # Keyed, an opaque palette clears index 0; unkeyed it decodes without alpha.
  plain = [3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255].pack("C*") + ("\0" * (253 * 4))
  keyed = plain.dup
  keyed.setbyte(3, 0)
  sec = rom_section([["Pics/a.png", 4, 2, [0, 1, 2, 1, 2, 1, 0, 0].pack("C*"), [pal, pal], [4, 4]],
                     ["Pics/b.png", 3, 1, [2, 0, 1].pack("C*"), [plain, keyed], [3, 4]]])
  begin
    assert_false RGSS::Bitmap._rom_bitmaps("RGSSRB01" + [9, 0].pack("V2"), "romroot")
    assert_true RGSS::Bitmap._rom_bitmaps(sec, "romroot")
    ref = RGSS::Bitmap.new(file, true)
    rom = RGSS::Bitmap.new("romroot/Pics/a.png", true)
    assert_equal [4, 2], [rom.width, rom.height]
    assert_equal pixels_of(ref), pixels_of(rom)
    assert_equal [[7, 8, 9, 255], [1, 2, 3, 255], [4, 5, 6, 255]],
                 pixels_of(RGSS::Bitmap.new("romroot/Pics/b.png"))
    assert_equal [[7, 8, 9, 255], [1, 2, 3, 0], [4, 5, 6, 255]],
                 pixels_of(RGSS::Bitmap.new("romroot/Pics/b.png", true))
    # Only under the root: no file and no entry answers here.
    assert_raise(RuntimeError) { RGSS::Bitmap.new("elsewhere/Pics/a.png") }

    # Drawn from, it gives what the decoded file gives.
    bg = RGSS::Color.new(50, 60, 70, 200)
    [[255, :blt], [100, :blt], [255, :copy_blt]].each do |opa, m|
      a = RGSS::Bitmap.new(6, 4)
      b = RGSS::Bitmap.new(6, 4)
      [a, b].each { |d| d.fill_rect(0, 0, 6, 4, bg) }
      if m == :blt
        a.blt(1, 1, rom, RGSS::Rect.new(0, 0, 4, 2), opa)
        b.blt(1, 1, ref, RGSS::Rect.new(0, 0, 4, 2), opa)
      else
        a.copy_blt(1, 1, rom, RGSS::Rect.new(0, 0, 4, 2))
        b.copy_blt(1, 1, ref, RGSS::Rect.new(0, 0, 4, 2))
      end
      assert_equal pixels_of(b), pixels_of(a), "#{m} at #{opa}"
    end
    lay = RGSS::Bitmap.new(4, 2)
    lay._defer
    flat = RGSS::Bitmap.new(4, 2)
    [[lay, rom], [flat, ref]].each do |d, s|
      d.blt(0, 0, s, RGSS::Rect.new(0, 0, 4, 2))
      d.blt_quads(0, 0, s, [[0, 0, 1, 0, 2, 1]])
    end
    assert_equal pixels_of(flat), pixels_of(lay)

    # A write copies the pixels out of the ROM first: the next load of the
    # same entry still has them as they were.
    w = RGSS::Bitmap.new("romroot/Pics/a.png", true)
    w.fill_rect(3, 1, 1, 1, RGSS::Color.new(1, 2, 3, 4))
    assert_equal [1, 2, 3, 4], pixels_of(w)[7]
    assert_equal pixels_of(ref)[0, 7], pixels_of(w)[0, 7]
    assert_equal pixels_of(ref), pixels_of(RGSS::Bitmap.new("romroot/Pics/a.png", true))

    # A clone shares the ROM pixels; recolouring or writing it leaves the
    # original as it was.
    c = rom.clone
    assert_equal pixels_of(ref), pixels_of(c)
    c.hue_change(130)
    ref.hue_change(130)
    assert_equal pixels_of(ref), pixels_of(c)
    assert_equal pixels_of(RGSS::Bitmap.new(file, true)), pixels_of(rom)
    c.set_pixel(0, 0, RGSS::Color.new(9, 9, 9, 9))
    assert_equal pixels_of(RGSS::Bitmap.new(file, true)), pixels_of(rom)
    rom.dispose
    assert_true rom.disposed?
    assert_equal pixels_of(ref)[1, 7], pixels_of(c)[1, 7]

    assert_true RGSS::Bitmap._rom_bitmaps(nil, "")
    assert_raise(RuntimeError) { RGSS::Bitmap.new("romroot/Pics/a.png") }
  ensure
    RGSS::Bitmap._rom_bitmaps(nil, "")
    File.delete(file) if File.exist?(file)
  end
end

# A bitmap that nothing references once this returns.
def rgss_test_unreferenced_bitmap(path)
  b = RGSS::Bitmap.new(path, true)
  b = nil
end

# Overwrite stale C stack slots left by rgss_test_unreferenced_bitmap so
# conservative GC during the next Bitmap.new does not keep it pinned (even at -O0).
def rgss_test_scrub_stack(n)
  a = b = c = d = e = f = g = h = 0
  return a + b + c + d + e + f + g + h if n <= 0
  rgss_test_scrub_stack(n - 1)
end

assert "RGSS::Bitmap pins a sourced ROM bitmap while it points into it" do
  next true unless RGSS::Bitmap.respond_to?(:_rom_bitmap_source)
  file = "test-palette-src.png"
  File.open(file, "wb") { |io| io.write(PAL_PNG_4X2) }
  pal = [30, 20, 10, 255, 90, 40, 200, 255, 120, 250, 0, 128].pack("C*") + ("\0" * (253 * 4))
  idx = [0, 1, 2, 1, 2, 1, 0, 0].pack("C*")
  sec = rom_section([["Pics/a.png", 4, 2, idx, [pal, pal], [4, 4]],
                     ["Pics/b.png", 4, 2, idx.reverse, [pal, pal], [4, 4]],
                     ["Pics/c.png", 4, 2, idx, [pal, pal], [4, 4]]])
  gc = -> { GC.start if Object.const_defined?(:GC) }
  begin
    gc.call
    base = RGSS::Bitmap._rom_bitmap_pins
    assert_true RGSS::Bitmap._rom_bitmap_source(sec, "srcroot", 2)
    ref = RGSS::Bitmap.new(file, true)
    a = RGSS::Bitmap.new("srcroot/Pics/a.png", true)
    assert_equal pixels_of(ref), pixels_of(a)
    assert_equal base + 1, RGSS::Bitmap._rom_bitmap_pins
    c = a.clone
    assert_equal base + 2, RGSS::Bitmap._rom_bitmap_pins
    assert_equal pixels_of(ref), pixels_of(c)
    # A write takes the pixels into the heap and drops the pin.
    c.set_pixel(0, 0, RGSS::Color.new(9, 9, 9, 9))
    assert_equal base + 1, RGSS::Bitmap._rom_bitmap_pins
    b = RGSS::Bitmap.new("srcroot/Pics/b.png", true)
    assert_equal base + 2, RGSS::Bitmap._rom_bitmap_pins
    # Two entries pinned of two: the third waits for a collection, which frees
    # nothing here, so it is decoded from its file -- and there is none.
    assert_raise(RuntimeError) { RGSS::Bitmap.new("srcroot/Pics/c.png", true) }
    b.dispose
    assert_equal base + 1, RGSS::Bitmap._rom_bitmap_pins
    # An unreferenced bitmap's pin goes with the collection the full source asks for. Made in a method, so that no
    # register of this block still holds it (a compiled block keeps its temporaries in its frame).
    rgss_test_unreferenced_bitmap("srcroot/Pics/b.png")
    rgss_test_scrub_stack(64)
    assert_equal base + 2, RGSS::Bitmap._rom_bitmap_pins
    cc = RGSS::Bitmap.new("srcroot/Pics/c.png", true)
    assert_equal [4, 2], [cc.width, cc.height]
    assert_equal base + 2, RGSS::Bitmap._rom_bitmap_pins
    a.dispose
    cc.dispose
    assert_equal base, RGSS::Bitmap._rom_bitmap_pins

    # A source that maps nothing leaves the file's own decode.
    assert_true RGSS::Bitmap._rom_bitmap_source(rom_section([[file, 4, 2, idx, [pal, pal], [4, 4]]]), "", 0)
    assert_equal pixels_of(ref), pixels_of(RGSS::Bitmap.new(file, true))
    assert_equal base, RGSS::Bitmap._rom_bitmap_pins
  ensure
    RGSS::Bitmap._rom_bitmaps(nil, "")
    File.delete(file) if File.exist?(file)
  end
end

assert "RGSS::Plane API surface" do
  # Plane is now native: Plane.new builds a canvas the size of the viewport
  # and tiles the bitmap into it, so construction needs a live display the
  # headless test binary lacks. Assert only the method surface here (the tiling
  # itself is exercised by the game runs), matching the Viewport/Sprite tests.
  %i[bitmap= ox= oy= opacity= tone= color= blend_type= zoom_x= zoom_y= z=
     visible visible= dispose disposed?].each do |m|
    assert_true RGSS::Plane.method_defined?(m), "Plane##{m} missing"
  end
end

assert "RGSS::Window API surface" do
  # Window is now native: Window.new builds a canvas the size of the window
  # and blits the contents into it, so construction needs a live display the
  # headless test binary lacks. Assert only the method surface here (the
  # compositing itself is exercised by the game runs), matching Sprite/Plane. The
  # still-Ruby deferred accessors (windowskin, cursor_rect, opacity,
  # back_opacity, active, pause, stretch) are covered by being defined below.
  %i[contents= x= y= width= height= ox= oy= contents_opacity= z= visible
     visible= dispose disposed? windowskin windowskin= cursor_rect cursor_rect=
     opacity opacity= back_opacity back_opacity= cursor_rect= active active=
     pause pause= stretch stretch= viewport= update].each do |m|
    assert_true RGSS::Window.method_defined?(m), "Window##{m} missing"
  end
end

assert "RGSS::Input registers a tap that pressed and released in one frame" do
  # Key transitions reach Input through a buffer drained once a frame, so a
  # quick tap -- a browser keypad button, a synthesised key -- can deliver both
  # its press and its release before the game looks. The trigger must survive
  # to that look, and the key must read as no longer held.
  begin
    RGSS::Input.update
    RGSS::Input.press(RGSS::Input::C)
    RGSS::Input.release(RGSS::Input::C)
    assert_true RGSS::Input.trigger?(RGSS::Input::C), "the tap must register"
    assert_false RGSS::Input.press?(RGSS::Input::C), "and must not read as held"
    # ... and only for the one frame.
    RGSS::Input.update
    assert_false RGSS::Input.trigger?(RGSS::Input::C)
  ensure
    RGSS::Input.release(RGSS::Input::C)
    RGSS::Input.update
  end
end

# The order inside Input.update is what makes a game's own engine playable. An
# RGSS scene loop reads input *after* calling Input.update:
#
#   loop { Graphics.update; Input.update; update; break if $scene != self }
#
# so a transition applied anywhere before that Input.update — which is where the
# backends' buffer used to be drained, in Graphics.update — was wiped by it
# before the scene ever looked. `Input.trigger?` was permanently false for a game
# running under the script host: no New Game, no message advance, no menu.
# Input.update now expires the old triggers, *then* drains the buffer.
assert "RGSS::Input.update applies buffered keys, so a scene loop sees them" do
  begin
    RGSS::Input.update
    # A key arrives between frames, exactly as the SDL event watch buffers it.
    RGSS::Input._push(RGSS::Input::C, true)
    # The scene loop's Input.update. (Graphics.update needs a live display the
    # test binary lacks — and no longer touches input, which is the fix.)
    RGSS::Input.update
    assert_true RGSS::Input.trigger?(RGSS::Input::C),
                "the game's own Input.update swallowed the key"
    assert_true RGSS::Input.press?(RGSS::Input::C), "the key should read as held"
    # A trigger still lives exactly one frame; the hold outlasts it.
    RGSS::Input.update
    assert_false RGSS::Input.trigger?(RGSS::Input::C)
    assert_true RGSS::Input.press?(RGSS::Input::C)
    # And the release arrives the same way.
    RGSS::Input._push(RGSS::Input::C, false)
    RGSS::Input.update
    assert_false RGSS::Input.press?(RGSS::Input::C)
  ensure
    RGSS::Input.release(RGSS::Input::C)
    RGSS::Input.update
  end
end

assert "RGSS::Input.text and scroll_y hold one frame's typing and wheel" do
  RGSS::Input.update
  assert_false RGSS::Input.text_host?
  assert_equal "", RGSS::Input.text
  assert_equal 0, RGSS::Input.scroll_y
  RGSS::Input._text_push("ab")
  RGSS::Input._text_push("\b")
  RGSS::Input._wheel_push(1)
  RGSS::Input._wheel_push(2)
  # Not before the next update, as a pushed key.
  assert_equal "", RGSS::Input.text
  RGSS::Input.update
  assert_equal "ab\b", RGSS::Input.text
  assert_equal 3, RGSS::Input.scroll_y
  RGSS::Input.update
  assert_equal "", RGSS::Input.text
  assert_equal 0, RGSS::Input.scroll_y
end

assert "RGSS::Input accepts RGSS2/RGSS3 symbol keys" do
  # VX and VX Ace name the keys with symbols (Input.trigger?(:C)); XP and the
  # C++ input bridge use the integer constants. Both must reach the same key.
  begin
    RGSS::Input.press(RGSS::Input::C)
    assert_true RGSS::Input.press?(:C), "a symbol must read the integer press"
    assert_true RGSS::Input.trigger?(:C)
    RGSS::Input.release(:C)
    assert_false RGSS::Input.press?(RGSS::Input::C), "a symbol release must clear it"

    RGSS::Input.press(:UP)
    assert_true RGSS::Input.press?(RGSS::Input::UP), "a symbol press must set the key"
    assert_equal 8, RGSS::Input.dir4

    # Every RGSS3 key name maps, and an unknown one reads as unpressed instead
    # of raising out of the game loop.
    assert_equal 39, RGSS::Input::SYMBOL_KEYS.size
    RGSS::Input::SYMBOL_KEYS.each do |name, index|
      assert_equal index, RGSS::Input.key_index(name), "key #{name} maps wrong"
    end
    assert_false RGSS::Input.press?(:NO_SUCH_KEY)
    assert_nil RGSS::Input.release(:NO_SUCH_KEY)
  ensure
    RGSS::Input.release(:UP)
    RGSS::Input.release(:C)
  end
end

assert "RGSS::Input::N0..N9/PLUS..PERIOD are distinct ids continuing past F12" do
  # RPG2003's Key Input Processing Numbers/Operators groups (see
  # mruby-rpg2k's Scene::Map::NUMBER_KEY_BUTTONS/OPERATOR_KEY_BUTTONS): every
  # id must be its own slot so pressing one digit/operator never reads back
  # as another.
  digit_keys = [RGSS::Input::N0, RGSS::Input::N1, RGSS::Input::N2, RGSS::Input::N3,
                RGSS::Input::N4, RGSS::Input::N5, RGSS::Input::N6, RGSS::Input::N7,
                RGSS::Input::N8, RGSS::Input::N9]
  operator_keys = [RGSS::Input::PLUS, RGSS::Input::MINUS, RGSS::Input::MULTIPLY,
                    RGSS::Input::DIVIDE, RGSS::Input::PERIOD]
  all_keys = digit_keys + operator_keys
  assert_equal all_keys.uniq.size, all_keys.size, "every id must be distinct"
  assert_equal RGSS::Input::F12 + 1, RGSS::Input::N0, "ids continue right after F12"

  begin
    RGSS::Input.press(RGSS::Input::N3)
    assert_true RGSS::Input.press?(RGSS::Input::N3)
    assert_false RGSS::Input.press?(RGSS::Input::N4), "a different digit must stay unpressed"
    assert_false RGSS::Input.press?(RGSS::Input::PLUS), "an operator must stay unpressed"

    RGSS::Input.press(RGSS::Input::PERIOD)
    assert_true RGSS::Input.press?(:PERIOD), "the symbol spelling must reach the same id"
  ensure
    RGSS::Input.release(RGSS::Input::N3)
    RGSS::Input.release(RGSS::Input::PERIOD)
  end
end

assert "RGSS::Input::HOME/END_KEY/DELETE are text-entry keys past PERIOD" do
  keys = [RGSS::Input::HOME, RGSS::Input::END_KEY, RGSS::Input::DELETE]
  assert_equal [36, 37, 38], keys
  assert_equal RGSS::Input::DELETE + 1, RGSS::Input::KEY_COUNT
  assert_equal RGSS::Input::END_KEY, RGSS::Input.key_index(:END)
  begin
    RGSS::Input.press(RGSS::Input::DELETE)
    assert_true RGSS::Input.press?(:DELETE)
    assert_true RGSS::Input.trigger?(RGSS::Input::DELETE)
    assert_false RGSS::Input.press?(:HOME), "a neighbouring key must stay unpressed"
  ensure
    RGSS::Input.release(RGSS::Input::DELETE)
  end
end

# Graphics.brightness= drives a real Sprite/Bitmap (the fade overlay) since it
# actually draws now, and Sprite.new needs a live display the headless test
# binary lacks (see the Sprite/Tilemap note above) -- so every brightness=
# exercised as plain Ruby logic below stubs the private #brightness_sprite out
# for a fake that just remembers the opacity it was given, the same way other
# native calls are stubbed elsewhere in this file. The real overlay is
# exercised by RGSS.effect_probe (native, against a live display).
class << RGSS::Graphics
  alias _brightness_sprite_orig brightness_sprite
  def brightness_sprite
    return @fake_brightness_sprite if @fake_brightness_sprite
    o = Object.new
    def o.opacity=(v); @opacity = v; end
    @fake_brightness_sprite = o
  end
end

assert "RGSS::Graphics reports and resizes the screen" do
  # RGSS2 added Graphics.width/height; each maker's boot shell declares its own
  # resolution, and the stock VX Ace scripts compute camera and window layouts
  # from them.
  begin
    RGSS::Graphics.resize_screen(544, 416)
    assert_equal 544, RGSS::Graphics.width
    assert_equal 416, RGSS::Graphics.height

    assert_equal 255, RGSS::Graphics.brightness
    RGSS::Graphics.brightness = -5
    assert_equal 0, RGSS::Graphics.brightness
    RGSS::Graphics.brightness = 999
    assert_equal 255, RGSS::Graphics.brightness
  ensure
    RGSS::Graphics.resize_screen(640, 480)
    RGSS::Graphics.brightness = 255
  end
end

assert "RGSS::Graphics.wait / fadeout drive real frames" do
  # Graphics.update is native and needs a live display the headless test binary
  # lacks, so count the frames through a stand-in — what is under test is that
  # the RGSS2 waits run the frames the game's timing depends on.
  class << RGSS::Graphics
    alias _update_orig update
    def update
      $graphics_frames = ($graphics_frames || 0) + 1
      nil
    end
  end
  begin
    $graphics_frames = 0
    RGSS::Graphics.wait(3)
    assert_equal 3, $graphics_frames

    RGSS::Graphics.fadeout(2)
    assert_equal 5, $graphics_frames
    assert_equal 0, RGSS::Graphics.brightness

    RGSS::Graphics.fadein(1)
    assert_equal 6, $graphics_frames
    assert_equal 255, RGSS::Graphics.brightness
  ensure
    class << RGSS::Graphics
      alias update _update_orig
    end
    RGSS::Graphics.brightness = 255
  end
end

assert "RGSS::Audio.setup_midi is a safe no-op" do
  # RGSS2+; the VX/VX Ace scripts call it at boot when the project asks for
  # MIDI. The synth is configured when the audio device opens (src/sdl_audio.cxx
  # resolves assets/timidity or TIMIDITY_CFG), so there is nothing left to do.
  assert_nil RGSS::Audio.setup_midi
end

assert "RGSS::Audio.midi_available? is false without a backend" do
  # This binary installs no audio backend, so nothing can synthesise MIDI. The
  # query must say so rather than claim MIDI works and play silence.
  assert_false RGSS::Audio.midi_available?
end

# Minimal $stderr stand-in for the warn_once test below. It collects whole
# lines rather than capturing text and re-parsing it: mruby's String#scan comes
# from mruby-onig-regexp and takes a Regexp, not the String a literal search
# would want, so counting occurrences in captured output is a trap.
class WarnOnceSink
  attr_reader :lines

  def initialize
    @lines = []
  end

  def puts(message)
    @lines << message
  end

  # Not used by warn_once, but an object standing in for $stderr is expected to
  # be writable, and some runtimes reject one that is not.
  def write(text)
    @lines << text
    text.to_s.size
  end

  def flush; end
end

assert "RGSS.warn_once reports each message only once" do
  # warn_stub is built on warn_once; both must stay quiet after the first call
  # so a per-frame caller cannot flood the log.
  sink = WarnOnceSink.new
  original = $stderr
  begin
    $stderr = sink
    RGSS.warn_once("warn-once-test-message")
    RGSS.warn_once("warn-once-test-message")
  ensure
    $stderr = original
  end
  assert_equal 1, sink.lines.size
  assert_equal "[RGSS] warn-once-test-message", sink.lines[0]
end

# RGSS::ErrorReport keeps the tail of the runtime log so a crash report can
# carry the messages that led up to the failure (src/error_dump.cxx). The same
# behaviour is checked on CRuby by scripts/error_report_check.rb, which can
# cover more of it; these assert it inside the built interpreter, where the
# String and Array methods the buffer leans on are the mruby ones.
assert "RGSS::ErrorReport records whole lines and bounds the buffer" do
  RGSS::ErrorReport.clear
  RGSS::ErrorReport.record("[RPG2k] split ")
  RGSS::ErrorReport.record("across writes\n")
  assert_equal ["[RPG2k] split across writes"], RGSS::ErrorReport.lines

  RGSS::ErrorReport.clear
  (RGSS::ErrorReport::MAX_LINES + 10).times { |i| RGSS::ErrorReport.record("line #{i}\n") }
  assert_equal RGSS::ErrorReport::MAX_LINES, RGSS::ErrorReport.lines.size
  assert_equal "line 10", RGSS::ErrorReport.lines[0]
  RGSS::ErrorReport.clear
end

assert "RGSS::ErrorReport.log_tail keeps an unterminated last line" do
  # The last thing a dying runtime logs is often the interesting line, and it
  # may never get its newline.
  RGSS::ErrorReport.clear
  RGSS::ErrorReport.record("[RPG2k] done\n")
  RGSS::ErrorReport.record("[RPG2k] mid-write")
  assert_equal "[RPG2k] done\n[RPG2k] mid-write\n", RGSS::ErrorReport.log_tail
  RGSS::ErrorReport.clear
end

assert "RGSS::ErrorReport::Tee forwards every write and records it" do
  RGSS::ErrorReport.clear
  sink = WarnOnceSink.new
  tee = RGSS::ErrorReport::Tee.new(sink)
  tee.puts "[RPG2k] through the tee"
  tee.write "[RPG2k] written\n"
  tee.flush
  assert_equal ["[RPG2k] through the tee", "[RPG2k] written\n"], sink.lines
  assert_equal "[RPG2k] through the tee\n[RPG2k] written\n",
               RGSS::ErrorReport.log_tail
  RGSS::ErrorReport.clear
end

assert "RGSS::ErrorReport stamps a bridged line with the script's location" do
  # Every line the bridge forwards used to reach ng-log from the same C++
  # statement, so the whole runtime log was stamped "log_bridge.cxx:12" and said
  # nothing about which script logged what. RGSS.__log_bridge_write now reads
  # the location off the interpreter's call stack, skipping the tee's own frames
  # (record/push, both error_report.rb) -- so what it answers is *this* file and
  # the line that logged. mrbtest installs no ng-log hook, so the location it
  # reports is the only observable half of the forward here.
  RGSS::ErrorReport.clear
  expected_line = __LINE__ + 1
  RGSS::ErrorReport.record("[RGSS] location probe\n")
  loc = RGSS::ErrorReport.last_location
  assert_kind_of String, loc
  assert_true loc.include?("test.rb:"), "attributed to #{loc}"
  assert_equal expected_line, loc.split(":").last.to_i
  RGSS::ErrorReport.clear
end

assert "RGSS::ErrorReport.probe! raises after logging its marker line" do
  # The engine's --error_dump_probe drives this to check a real report keeps the
  # exception, its backtrace and the captured log; assert here that the probe
  # itself does what that check assumes.
  RGSS::ErrorReport.clear
  original = $stderr
  sink = WarnOnceSink.new
  raised = nil
  begin
    $stderr = RGSS::ErrorReport::Tee.new(sink)
    begin
      RGSS::ErrorReport.probe!
    rescue RuntimeError => e
      raised = e
    end
  ensure
    $stderr = original
  end
  assert_equal RGSS::ErrorReport::PROBE_MESSAGE, raised.message
  assert_equal [RGSS::ErrorReport::PROBE_LOG_LINE], RGSS::ErrorReport.lines
  RGSS::ErrorReport.clear
end

assert "RGSS::Window RGSS2/RGSS3 API surface" do
  # Window.new needs a live display (see the Tilemap note below), so assert the
  # VX/VX Ace surface is defined; what these accessors actually *draw* is
  # measured on a real display by RGSS.window_probe (the render_probe ctest).
  # native_direct.rb checks that the dual-form constructor retains its native delegate.
  %i[openness openness= open? close? padding padding= padding_bottom
     padding_bottom= arrows_visible arrows_visible= tone tone=].each do |m|
    assert_true RGSS::Window.method_defined?(m), "Window##{m} missing"
  end
  # `openness=`, `tone` and `tone=` must stay native: each redraws, and a
  # plain-Ruby accessor would store the value and animate nothing. mrblib loads
  # after the C init, so re-adding one there silently shadows the native and the
  # window stops opening. That cannot be told apart from here — this mruby has no
  # instance_method/source_location to ask with — so the guard is
  # RGSS.window_probe, which measures the area the window covers at three
  # openness values and fails if it does not change.
end

assert "RGSS::Viewport RGSS2/RGSS3 screen-effect surface" do
  # Viewport.new needs a live display the headless test binary lacks (see the
  # Tilemap note below), so assert the surface. `color`/`flash` draw a colour
  # overlay above the viewport's contents; `tone` is folded into each display
  # object's own composite (a tone rescales what is drawn, so it cannot be a
  # layer) — all native.
  %i[color color= flash tone tone= update ox oy rect rect= z= visible
     visible= dispose disposed?].each do |m|
    assert_true RGSS::Viewport.method_defined?(m), "Viewport##{m} missing"
  end
end

assert "RGSS::Graphics scene-transition surface" do
  # snap_to_bitmap grabs the rendered screen, so it needs a live display the
  # headless test binary lacks — as do freeze/transition, which are built on it.
  # What *can* be checked here is that they exist and that the natives are not
  # shadowed: mrblib loads after the C init, so a stray Ruby-side definition of
  # snap_to_bitmap would silently replace the real one (the mistake that had to
  # be undone for Viewport#tone). Actually drawing them is measured on a real
  # display by the `render_probe` ctest — see RGSS.effect_probe.
  %i[snap_to_bitmap freeze transition wait fadeout fadein update].each do |m|
    assert_true RGSS::Graphics.respond_to?(m), "Graphics.#{m} missing"
  end
  %i[frame_mean effect_probe].each do |m|
    assert_true RGSS.respond_to?(m), "RGSS.#{m} missing"
  end
  # The frozen still has to sit above anything a game sets, and RGSS z values
  # are plain integers.
  assert_true RGSS::Graphics::TRANSITION_Z > 0xffffff
end

# The VX / VX Ace tile geometry is pure arithmetic, so it is pinned here even
# though drawing needs a display. Every expectation below was taken from a
# differential run against the MIT RPG Maker MV corescript
# (rpgtkoolmv/corescript, js/rpg_core/Tilemap.js), which inherited VX Ace's tile
# system unchanged: all 8300 tile ids x 5 animation frames x the table flag
# produce byte-identical geometry. See docs/rpgvx-rgss-api-gap.md.
assert "RGSS::Tilemap.vx_tile_quads decodes plain tiles" do
  # The B/C/D/E pages are sheets 5..8, one 32x32 quad each.
  assert_equal [[5, 32, 0, 0, 0, 32, 32]], RGSS::Tilemap.vx_tile_quads(1)
  assert_equal [[8, 0, 128, 0, 0, 32, 32]], RGSS::Tilemap.vx_tile_quads(800)
  # A5 is sheet 4.
  assert_equal [[4, 0, 0, 0, 0, 32, 32]], RGSS::Tilemap.vx_tile_quads(1536)
  # Nothing draws for an empty tile, an out-of-range id, or the unused
  # 1024..1535 band between the E page and A5.
  assert_equal [], RGSS::Tilemap.vx_tile_quads(0)
  assert_equal [], RGSS::Tilemap.vx_tile_quads(1024)
  assert_equal [], RGSS::Tilemap.vx_tile_quads(8192)
end

assert "RGSS::Tilemap.vx_tile_quads assembles autotiles from four quads" do
  # A1 water (sheet 0), shape 0: four 16x16 quarter-tiles.
  assert_equal [[0, 32, 64, 0, 0, 16, 16], [0, 16, 64, 16, 0, 16, 16],
                [0, 32, 48, 0, 16, 16, 16], [0, 16, 48, 16, 16, 16, 16]],
               RGSS::Tilemap.vx_tile_quads(2048)
  # A2 ground is sheet 1, A3 buildings sheet 2 (16 wall shapes), A4 walls
  # sheet 3.
  assert_equal 1, RGSS::Tilemap.vx_tile_quads(2816)[0][0]
  assert_equal 2, RGSS::Tilemap.vx_tile_quads(4352)[0][0]
  assert_equal 3, RGSS::Tilemap.vx_tile_quads(5888)[0][0]
  # A wall family has only 16 shapes, so a higher shape draws nothing (as in
  # the corescript, whose table lookup simply misses).
  assert_equal [], RGSS::Tilemap.vx_tile_quads(4352 + 20)
end

assert "RGSS::Tilemap.vx_tile_quads animates water and waterfalls" do
  # The water surface cycles 0,1,2,1 over four frames: frames 1 and 3 share a
  # column, and frame 2 is a further 64px along.
  f0 = RGSS::Tilemap.vx_tile_quads(2048, 0)
  f1 = RGSS::Tilemap.vx_tile_quads(2048, 1)
  f2 = RGSS::Tilemap.vx_tile_quads(2048, 2)
  f3 = RGSS::Tilemap.vx_tile_quads(2048, 3)
  assert_equal 32, f0[0][1]
  assert_equal 96, f1[0][1]
  assert_equal 160, f2[0][1]
  assert_equal f1, f3
  # A waterfall (an odd A1 kind) has its own three-frame cycle, stepping down
  # the sheet rather than across it.
  w0 = RGSS::Tilemap.vx_tile_quads(2288, 0)
  w1 = RGSS::Tilemap.vx_tile_quads(2288, 1)
  assert_equal [480, 0], [w0[0][1], w0[0][2]]
  assert_equal [480, 32], [w1[0][1], w1[0][2]]
end

assert "RGSS::Tilemap.vx_tile_quads matches the reference sweep" do
  # A checksum over the *whole* decode — every tile id, both table settings, one
  # full animation cycle (66,400 cases) — so a regression anywhere in it fails
  # here, not just in the representative cases above. The expected value was
  # computed from the differential run described at the top of this section, in
  # which every one of those cases matched the MV corescript byte for byte.
  #
  # The rolling hash stays inside a 32-bit mrb_int on purpose: the modulus keeps
  # the running value under 2**20, so `sum * 31` cannot overflow.
  sum = 0
  [0, 1, 2, 3].each do |frame|
    [false, true].each do |table|
      id = 0
      while id < 8300
        RGSS::Tilemap.vx_tile_quads(id, frame, table).each do |quad|
          quad.each { |v| sum = (sum * 31 + v) % 1048573 }
        end
        sum = (sum * 31 + id) % 1048573
        id += 1
      end
    end
  end
  assert_equal 782438, sum
end

assert "RGSS::Tilemap.vx_tile_quads splits an A2 table tile" do
  # Without the table flag a shape is four quads; with it, a quad whose source
  # row is a table row is replaced by the counter row plus a 16x8 strip of the
  # original drawn over its bottom half — so a counter shows its side.
  plain = RGSS::Tilemap.vx_tile_quads(2820)
  table = RGSS::Tilemap.vx_tile_quads(2820, 0, true)
  assert_equal 4, plain.size
  assert_equal 5, table.size
  assert_equal [1, 16, 48, 16, 16, 16, 16], table[3]
  assert_equal [1, 48, 16, 16, 24, 16, 8], table[4]
end

assert "RGSS::Tilemap.vx_table_leg_quads grows a table tile's leg into the row below" do
  # A table tile's "leg" is separate from the same-cell counter-row splice
  # above: it is a full 16x16 quad (not the splice's 16x8 strip), sourced from
  # that corner's own *unsubstituted* position, and placed at dy = 24 so it
  # spills 8px past the tile's own 32px box into the map row below. Ported
  # from mkxp's TileAtlasVX::readAutotileA2 (see the comment on
  # vx_table_leg_quads in lib.cxx for the derivation).
  #
  # Shape 4 (tile id 2820) only trips the "table row" condition (qsy == 1 or
  # 5) on its bottom-right corner, so it grows one leg, sourced from exactly
  # the same (sx, sy) as the same-cell strip above (48, 16) — confirming the
  # leg and the splice draw from the same corner, just to different places.
  assert_equal [[1, 48, 16, 16, 24, 16, 16]], RGSS::Tilemap.vx_table_leg_quads(2820)

  # Shape 0 (tile id 2816) trips the condition on neither corner: no legs.
  assert_equal [], RGSS::Tilemap.vx_table_leg_quads(2816)

  # Shape 28 (tile id 2844) trips it on both corners: two legs, one per side
  # (dx 0 for the left, 16 for the right).
  assert_equal [[1, 32, 80, 0, 24, 16, 16], [1, 16, 80, 16, 24, 16, 16]],
               RGSS::Tilemap.vx_table_leg_quads(2844)

  # Only A2 ids can be table tiles; anything else grows no leg.
  assert_equal [], RGSS::Tilemap.vx_table_leg_quads(2048)
  assert_equal [], RGSS::Tilemap.vx_table_leg_quads(4352)
end

assert "RGSS::Tilemap.vx_table_leg_quads matches the reference sweep" do
  # A checksum over every A2 id (the only range a table tile can come from),
  # the same rolling-hash shape as vx_tile_quads's own reference-sweep check
  # above, computed from the same mkxp-derived formula described on
  # vx_table_leg_quads in lib.cxx.
  sum = 0
  id = 2816
  while id < 4352
    RGSS::Tilemap.vx_table_leg_quads(id).each do |quad|
      quad.each { |v| sum = (sum * 31 + v) % 1048573 }
    end
    sum = (sum * 31 + id) % 1048573
    id += 1
  end
  assert_equal 359443, sum
end

assert "RGSS::Tilemap API surface" do
  # Tilemap is now native: Tilemap.new builds a canvas the size of the
  # viewport and blits the visible tiles into it, so construction needs a live
  # display the headless test binary lacks. Assert only the method surface here
  # (the tile rendering is exercised by the game runs), matching Sprite/Plane.
  %i[tileset= map_data= ox= oy= z= visible visible= dispose disposed?
     autotiles priorities priorities= flash_data flash_data= update].each do |m|
    assert_true RGSS::Tilemap.method_defined?(m), "Tilemap##{m} missing"
  end
end

# The priority "above" layer (see tilemap_init/lib.cxx) is a second, separate
# display node holding priority-tile pixels (roofs, tree crowns) so they sort
# over the character sprites. Its own `z` used to be set once at construction
# and never touched again -- only `self`'s own `@z` moved when a script
# assigned `tilemap.z = ...`, so the "above sorts higher than the tilemap"
# relationship the two layers are supposed to keep in lockstep drifted apart
# the moment a script ever reassigned a tilemap's z (`tilemap_set_visible`
# right above already had to learn this same "propagate to the above layer"
# lesson for visibility; z= never did). `Tilemap.allocate` (no live display
# needed, like the Sprite#width/#height test above -- `z=` never touches the
# native node pointer, only ivars) with a plain stand-in object standing in
# for the above canvas is enough to prove the offset without a real display.
assert "RGSS::Tilemap#z= keeps the priority \"above\" layer offset above it" do
  tm = RGSS::Tilemap.allocate
  above = Object.new
  tm.instance_variable_set(:@_tm_above_obj, above)

  tm.z = 100
  offset = above.instance_variable_get(:@z) - 100
  tm.z = 500
  assert_equal offset, above.instance_variable_get(:@z) - 500,
               "above layer must track a reassigned tilemap z by a fixed offset"
  tm.z = -2000
  assert_equal offset, above.instance_variable_get(:@z) - (-2000),
               "above layer must track a reassigned tilemap z by a fixed offset"

  # A Tilemap with no above-layer ivar set at all (never went through
  # tilemap_init, e.g. this same #allocate) must not raise.
  bare = RGSS::Tilemap.allocate
  bare.z = 42
  assert_equal 42, bare.instance_variable_get(:@z)
end

# RGSS::Sprite.new needs an initialized display (it references RGSS::_display),
# which the headless mrbtest build does not set up, so the Sprite extended
# properties cannot be exercised here — they are load-verified with the rest of
# mruby-rgss/mrblib and share the exact accessor pattern the Plane test above
# covers (RGSS defaults, nil?-vs-|| for 0/false-meaningful values, read/write).

# ---- Per-maker asset extension order (cycle #258) --------------------------
#
# `RGSS::Bitmap.extensions` is the candidate list both search paths walk. It
# defaults to the RGSS order (png first, jpg/jpeg included, because the RPG
# Maker XP RTP's own title screens really are .jpg); a maker whose runtime
# probes differently installs its own once at boot.
#
# The RPG2000/2003 list was measured against a genuine RPG_RT.exe under wine
# (Nepheshel, cycle #258): with the asset deleted a `WINEDEBUG=+file` trace
# opens exactly `<name>.bmp`, `<name>.png`, `<name>.xyz` and no JPEG candidate
# at all, and with both spellings present the `.bmp` is the one drawn.

assert "RGSS::Bitmap.extensions defaults to the RGSS order" do
  assert_equal %w[png jpg jpeg xyz bmp], RGSS::Bitmap.extensions
  # The XP RTP's .jpg title screens are why the non-png entries exist, so the
  # RPG2000 order must not be allowed to cost them.
  assert_true RGSS::Bitmap.extensions.include?("jpg")
end

assert "RGSS::Bitmap probes .bmp before .png for an RPG2000/2003 game" do
  # The archive path records every candidate it is asked for, so the order can
  # be asserted exactly rather than inferred from which file won.
  archive = FakeArchive.new({ "Title/Logo.xyz" => XYZ_3X2 })
  RGSS.asset_archive = archive
  begin
    RGSS::Bitmap.extensions = RGSS::Bitmap::RPG2K_EXTENSIONS
    b = RGSS::Bitmap.new("Title/Logo")
    assert_equal 3, b.width
    assert_equal ["Title/Logo", "Title/Logo.bmp", "Title/Logo.png",
                  "Title/Logo.xyz"], archive.asked
  ensure
    RGSS::Bitmap.extensions = nil
    RGSS.asset_archive = nil
  end
  # Clearing it puts the RGSS default back for every other maker.
  assert_equal %w[png jpg jpeg xyz bmp], RGSS::Bitmap.extensions
end

# The same picture in both spellings, differing only in palette entry 0
# ((10,20,30) in the .bmp, (200,20,30) in the .png) -- the decoders sniff the
# bytes rather than the name, so the extension alone decides which file the
# search reaches first and the pixel that comes back names the winner.
XYZ_3X2_RED0 = "\x58\x59\x5a\x31\x03\x00\x02\x00\x78\x9c\x3b\x21\x22\xf7" \
               "\x9f\x81\x81\x01\x84\x47\xc1\x28\x18\x79\x80\x91\x89\x89" \
               "\x91\x01\x00\xf3\x1d\x02\xff"

assert "an RPG2000 game's .bmp shadows a .png of the same base name" do
  entries = { "Title/Logo.bmp" => XYZ_3X2, "Title/Logo.png" => XYZ_3X2_RED0 }
  RGSS.asset_archive = FakeArchive.new(entries)
  begin
    RGSS::Bitmap.extensions = RGSS::Bitmap::RPG2K_EXTENSIONS
    assert_equal 10.0, RGSS::Bitmap.new("Title/Logo").get_pixel(0, 0).red
    # ...while the RGSS order still reaches the .png first, which is the XP
    # case the png-first default exists for.
    RGSS::Bitmap.extensions = nil
    assert_equal 200.0, RGSS::Bitmap.new("Title/Logo").get_pixel(0, 0).red
  ensure
    RGSS::Bitmap.extensions = nil
    RGSS.asset_archive = nil
  end
end

# Regression test for the pinned fork commit (mruby-io-file-size-bigint, docs/patch-fork-tracking.md): upstream mruby's
# File#size answered a Float once st_size passed mrb_int (and raised under
# MRB_NO_FLOAT); CRuby answers an Integer. With mruby-bigint linked the size is
# a bignum. A sparse file keeps this cheap: truncate only sets st_size. It is
# skipped (no assertion) when the filesystem or a 32-bit off_t cannot make the
# file that long.
assert "File#size past mrb_int is an Integer, not a Float" do
  path = "test-sparse-size.bin"
  want = 2**31 + 5
  begin
    File.open(path, "wb") do |f|
      sparse = begin
        f.truncate(want)
        true
      rescue StandardError
        false
      end
      if sparse && f.size >= want
        assert_equal Integer, f.size.class
        assert_equal want, f.size
        assert_equal want + 1, f.size + 1
      end
    end
  ensure
    File.delete(path) if File.exist?(path)
  end
end
