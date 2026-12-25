#!/usr/bin/env ruby
# encoding: UTF-8
#
# Feasibility + smoke check for the RPG Maker XP *script host* (the "run the
# bundled RGSS scripts" path), driven against a real test-bed project.
#
# The native runtime boots an XP game by evaluating the ~90 Ruby sections in
# Data/Scripts.rxdata in order (see mruby-rpgxp/mrblib/script_host.rb). The
# host plumbing — decoding/inflating the sections, installing the Kernel
# load_data/save_data built-ins, and evaluating each section at the top level so
# its classes become global — is written in the mruby/CRuby common subset, so
# this harness loads the exact sources under CRuby and exercises them end to end
# against genuine editor output, the way scripts/rpgxp/testbed_check.rb guards
# the data layer.
#
# It does NOT run the "Main" section (that would start the game's blocking main
# loop and needs the full RGSS graphics/audio library); it evaluates every other
# section to prove real script source decodes, inflates and evaluates into
# top-level classes with their real methods.
#
# The RGSS *standard library* — RPG::Cache, RPG::Sprite, RPG::Weather, which the
# player supplies and no project ships — is loaded here from the real
# mruby-rpgxp/mrblib/rgss_library.rb and exercised against fake native classes.
# It used to be stubbed with empty classes, and that stub is precisely why this
# check stayed green while the engine could not boot a game past
# `class Sprite_Character < RPG::Sprite` (see the RPG::Sprite entry in
# docs/rpgxp-rgss-api-gap.md). Shimming a *native* class here is unavoidable;
# shimming our own Ruby is how a gap hides.
#
# Usage:
#   ruby scripts/rpgxp/script_host_check.rb [GAME_DIR ...]
# With no arguments it scans ./data for directories with Data/Scripts.rxdata.
# Exits non-zero if any invariant is violated.

require "tmpdir"
require "zlib"
require "tmpdir"

# --- RGSS value-type + native shims (native classes in the real build) ------

class Table; def self._load(s); allocate; end; end
class Tone;  def self._load(s); allocate; end; end

# The native classes mruby-rgss implements in C++, as far as the RGSS standard
# library below drives them: enough to record what it asked for, so the checks
# can assert on it. Everything here is a *stand-in for native code*; our own Ruby
# is always loaded for real.
module RGSS
  # RGSS.zlib_inflate is a native module function in the real build (via
  # stb_image's zlib decoder). Provide the CRuby equivalent so the shared
  # RGSSData#scripts decoder runs here unchanged.
  def self.zlib_inflate(bytes)
    Zlib::Inflate.inflate(bytes)
  end

  class Color
    attr_accessor :red, :green, :blue, :alpha
    def initialize(r, g, b, a = 255); set(r, g, b, a); end
    def set(r, g, b, a = 255); @red, @green, @blue, @alpha = r, g, b, a; end
    def self._load(_s); allocate; end
  end

  class Rect
    attr_accessor :x, :y, :width, :height
    def initialize(x = 0, y = 0, w = 0, h = 0); set(x, y, w, h); end
    def set(x, y, w, h); @x, @y, @width, @height = x, y, w, h; end
    def self._load(_s); allocate; end
  end

  class Font
    attr_accessor :name, :size, :color
    def initialize; @name = "Arial"; @size = 22; @color = Color.new(255, 255, 255); end
  end

  # Records draws instead of rasterising. A path containing "Missing" stands in
  # for an asset that will not load, so the cache's fallback can be checked.
  class Bitmap
    # Mirrors the native RGSS::Bitmap::LoadError (mruby-rgss/mrblib/lib.rb):
    # RPG::Cache rescues it by name to log the reason without the path, so the
    # stand-in has to carry the same class and readers.
    class LoadError < RuntimeError
      def initialize(path, reason)
        @path = path
        @reason = reason
        super("Failed to init bitmap: #{path} (#{reason})")
      end

      attr_reader :path, :reason
    end

    attr_reader :width, :height, :texts, :hue, :path
    def initialize(a, b = nil)
      if a.is_a?(String)
        raise LoadError.new(a, "not found") if a.include?("Missing")
        @path = a
        @width = @height = 64
      else
        @width, @height = a, b
      end
      @texts = []
      @disposed = false
    end
    def font; @font ||= Font.new; end
    def text_size(text); Rect.new(0, 0, text.size * 10, 20); end
    def draw_text(*args); @texts << args; end
    def fill_rect(*); end
    def blt(*); end
    def hue_change(hue); @hue = hue; end
    def dispose; @disposed = true; end
    def disposed?; @disposed; end
  end

  class Sprite
    attr_accessor :bitmap, :ox, :oy, :visible, :zoom_x, :zoom_y, :angle,
                  :mirror, :blend_type, :src_rect, :color, :tone
    attr_reader :viewport, :opacity, :flashes
    def initialize(viewport = nil)
      @viewport = viewport
      @opacity = 255
      @ox = @oy = 0
      @src_rect = Rect.new(0, 0, 0, 0)
      @flashes = []
      @disposed = false
    end
    def x; @x || 0; end
    def y; @y || 0; end
    def z; @z || 0; end
    attr_writer :x, :y, :z
    # The native setter takes an Integer and clamps it to 0..255 — RGSS's own
    # fades deliberately overshoot (`appear` ends on 256, `collapse` on -32), so
    # a fake that stored those verbatim would report opacities the engine can
    # never show. A Float raises there, so it raises here too.
    def opacity=(value)
      raise TypeError, "opacity= got #{value.class}" unless value.is_a?(Integer)
      @opacity = value < 0 ? 0 : (value > 255 ? 255 : value)
    end
    def flash(color, duration); @flashes << [color, duration]; end
    def update; end
    def dispose; @disposed = true; end
    def disposed?; @disposed; end
  end

  class Viewport
    attr_reader :rect, :flashes
    def initialize(rect); @rect = rect; @flashes = []; end
    def flash(color, duration); @flashes << [color, duration]; end
  end

  module Graphics
    class << self; attr_accessor :frame_count; end
    @frame_count = 0
  end

  def self.warn_stub(*); end

  PACK = Array.instance_method(:pack)
  UNPACK = String.instance_method(:unpack)
  def self.builtin_pack(items, format) = PACK.bind_call(items, format)
  def self.builtin_unpack(bytes, format) = UNPACK.bind_call(bytes, format)

  module Audio
    class << self; attr_reader :played; end
    @played = []
    def self.se_play(name, volume = 100, pitch = 100); @played << [name, volume, pitch]; end
    def self.reset; @played = []; end
  end
end

# The real runtime pulls RGSS into the top level (mruby-rpgxp/mrblib/lib.rb), so
# the scripts' bare `Sprite`/`Bitmap`/`Color` resolve. Do the same here.
class Object; include RGSS; end
Color = RGSS::Color
Rect = RGSS::Rect

# --- Load the real sources --------------------------------------------------

mrblib = File.expand_path("../../mruby-rpgxp/mrblib", __dir__)
load File.join(mrblib, "rgss_data.rb")
load File.join(mrblib, "rgssad.rb")
load File.join(mrblib, "rgss_library.rb")
load File.join(mrblib, "win32api_host.rb")
load File.join(mrblib, "trgssx.rb")
load File.join(mrblib, "tktk_bitmap.rb")
load File.join(mrblib, "user32.rb")
load File.join(mrblib, "gdi32_region.rb")
load File.join(mrblib, "gdi32.rb")
load File.join(mrblib, "win32_system.rb")
%w[win32_user rs_input zlib dl].each { |name| load File.join(mrblib, "#{name}.rb") }
load File.join(mrblib, "script_host.rb")

# The remaining native classes the stock scripts subclass or instantiate at load
# time, which the RGSS standard library above does not drive.
%w[Plane Window Tilemap].each do |c|
  Object.const_set(c, Class.new) unless Object.const_defined?(c)
end

class Checker
  # Sections that are pure game logic — safe to evaluate with no running engine.
  LOGIC_SECTIONS = [
    "Game_Switches", "Game_Variables", "Game_SelfSwitches", "Game_System",
    "Interpreter 1", "Interpreter 2", "Interpreter 3",
    "Interpreter 4", "Interpreter 5", "Interpreter 6", "Interpreter 7"
  ].freeze

  def initialize
    @errors = 0
  end

  attr_reader :errors

  def fail(msg)
    @errors += 1
    warn "  FAIL #{msg}"
  end

  def expect(cond, msg)
    fail(msg) unless cond
  end

  def check_game(dir)
    puts "== #{dir} =="
    db = RPGXP::RGSSData.new(dir)

    expect(db.scripts?, "project reports no script bundle")
    sections = db.scripts
    expect(sections.is_a?(Array) && !sections.empty?, "no script sections decoded")
    sections.each do |name, source|
      expect(name.is_a?(String), "section name is #{name.class}, not String")
      expect(source.is_a?(String) && !source.empty?,
             "section #{name.inspect} inflated to empty/non-String")
    end
    puts "  decoded #{sections.size} script sections (e.g. #{sections.first[0].inspect})"

    check_driving_flag
    check_kernel_builtins(db)
    check_eval_subset(sections)
  rescue => ex
    fail "#{dir}: #{ex.class}: #{ex.message}"
  end

  # The per-frame Fiber driver reads ScriptHost.driving? from the wrapped
  # Graphics.update to decide whether to yield. The wrapping needs the
  # native runtime, but the flag itself is plain Ruby, so guard its default and
  # round-trip here.
  def check_driving_flag
    expect(RPGXP::ScriptHost.driving? == false,
           "ScriptHost.driving? should default to false")
    RPGXP::ScriptHost.driving = true
    expect(RPGXP::ScriptHost.driving? == true, "ScriptHost.driving= did not set")
    RPGXP::ScriptHost.driving = false
    expect(RPGXP::ScriptHost.driving? == false, "ScriptHost.driving= did not clear")
    puts "  ScriptHost.driving? defaults false and round-trips"
  end

  # install_kernel wires load_data/save_data through the database, so a script's
  # `load_data("Data/System.rxdata")` round-trips to the real RPG::System.
  def check_kernel_builtins(db)
    RPGXP::ScriptHost.install_kernel(db)
    obj = Object.new
    sys = obj.send(:load_data, "Data/System.rxdata")
    expect(sys.is_a?(RPG::System), "load_data did not return an RPG::System")
    expect(sys.start_map_id.to_i > 0, "load_data System.start_map_id not positive")
    # A file in neither the game directory nor the archive raises RGSS's own
    # Errno::ENOENT, which is what the stock "Main" rescues and reports.
    missing = begin
                obj.send(:load_data, "Data/NoSuchFile.rxdata")
                "no exception"
              rescue Errno::ENOENT => e
                e.message
              rescue StandardError => e
                "wrong class: #{e.class}: #{e.message}"
              end
    expect(missing == "No such file or directory - Data/NoSuchFile.rxdata",
           "load_data on a missing file gave #{missing.inspect}")
    puts "  Kernel#load_data returns RPG::System (start_map_id=#{sys.start_map_id}) " \
         "and raises Errno::ENOENT for a missing file"
  end

  # Evaluate the bundle the way the host does and confirm the real classes and
  # event-command methods land at the top level.
  #
  # *Every* section except "Main" is evaluated, not a hand-picked logic subset:
  # a section that cannot even be defined is what stops a boot, and the one that
  # did (`class Sprite_Character < RPG::Sprite`) sat outside the old subset. Main
  # is still skipped — it starts the game's blocking main loop.
  def check_eval_subset(sections)
    top = TOPLEVEL_BINDING
    evaled = 0
    sections.each do |name, source|
      next if name == "Main"
      begin
        eval(source, top, name, 1)
        evaled += 1
      rescue SyntaxError, StandardError => e
        fail "eval #{name.inspect}: #{e.class}: #{e.message}"
      end
    end
    expect(evaled == sections.size - 1,
           "evaluated #{evaled}/#{sections.size - 1} sections (Main excluded)")
    LOGIC_SECTIONS.each do |name|
      expect(sections.any? { |s, _| s == name },
             "the bundle no longer ships #{name.inspect} — is this an XP project?")
    end
    expect(Object.const_defined?(:Interpreter), "Interpreter class not defined")
    expect(Object.const_defined?(:Game_System), "Game_System class not defined")
    if Object.const_defined?(:Interpreter)
      methods = Interpreter.instance_methods(false)
      expect(methods.include?(:command_301),
             "Interpreter#command_301 (Battle Processing) missing")
      expect(methods.include?(:command_121),
             "Interpreter#command_121 (Control Switches) missing")
    end
    # The sprites that stopped the boot: both subclass the RGSS standard
    # library's RPG::Sprite, so this is what proves the class is really there and
    # really usable as a superclass.
    %w[Sprite_Character Sprite_Battler].each do |name|
      unless Object.const_defined?(name)
        fail "#{name} not defined"
        next
      end
      expect(Object.const_get(name).ancestors.include?(RPG::Sprite),
             "#{name} does not inherit RPG::Sprite")
    end
    puts "  evaluated #{evaled} sections; Interpreter/Game_System defined with " \
         "real commands, Sprite_Character/Sprite_Battler on RPG::Sprite"
  end

  def report
    if @errors.zero?
      puts "OK: XP script host decodes, installs built-ins and evaluates real scripts"
    else
      warn "#{@errors} error(s)"
    end
  end
end

# Project-independent: ScriptHost.run must eval a section so its class defines a
# GLOBAL (::) constant, the way RGSS evaluates scripts at top level. Mirrors the
# mruby test; catches a regression in rgss_eval_section's top-level scoping.
def check_run_defines_top_level
  tiny = Object.new
  def tiny.scripts; [["Probe", "class RgssHostCheckProbe; def v; 5; end; end"]]; end
  def tiny.read_object(*); end
  def tiny.save_object(*); end
  unless RPGXP::ScriptHost.run(tiny)
    warn "  FAIL ScriptHost.run returned false for a one-section project"
    return 1
  end
  unless Object.const_defined?(:RgssHostCheckProbe) && RgssHostCheckProbe.new.v == 5
    warn "  FAIL ScriptHost.run did not define the section's class at the top level"
    return 1
  end
  puts "  ScriptHost.run defines section classes at the top level"
  0
end

# TRGSSX.dll's text without a host (mruby-rpgxp/mrblib/trgssx.rb), called the way KGC's script calls the DLL.
def check_trgssx(check)
  errors = 0
  bitmap = RGSS::Bitmap.new(64, 32)
  font = Struct.new(:color).new(RGSS::Color.new(1, 2, 3))
  drawn = []
  bitmap.define_singleton_method(:font) { font }
  bitmap.define_singleton_method(:_draw_text) { |*args| drawn << [font.color.red, *args] }
  info = [bitmap.object_id, 64, 32].pack("l!3")
  draw = Win32API.new("TRGSSX", "DrawTextFastA", "pllllpplpll", "l")
  colors = [0xFFC8_0000, 0, 0xFF00_0000, 0].pack("l!4")
  result = draw.call(info, 4, 5, 60, 20, "hi", nil, 22, colors, 1, 0x20)
  errors += check.call(result == 0 && drawn.size == 5 && drawn[0] == [0, 4, 4, 60, 20, "hi", 1] &&
                       drawn[4] == [200, 4, 5, 60, 20, "hi", 1] && font.color.red == 1,
                       "TRGSSX's framed text is drawn around, then over (#{result}, #{drawn.inspect})")
  size = [0, 0].pack("l!2")
  Win32API.new("TRGSSX", "GetTextSizeA", "pppllp", "l").call(info, "abc", nil, 22, 0, size)
  errors += check.call(size.unpack("l!2") == [30, 20], "TRGSSX's text size is the bitmap's (#{size.unpack('l!2')})")
  errors += check.call(draw.call([12_345, 1, 1].pack("l!3"), 0, 0, 1, 1, "x", nil, 22, colors, 0, 0) == -1,
                       "text on a bitmap nobody asked the id of is refused")
  errors + check_tktk_bitmap(check, bitmap) + check_trgssx_drawing(check, bitmap, info)
end

# The rest of TRGSSX.dll, and the gdi32 regions it clips to; host_test/trgssx_draw_test.cxx has the pixels.
def check_trgssx_drawing(check, bitmap, info)
  drawn = []
  %i[bitmap_copy bitmap_skew bitmap_draw_polygon bitmap_fill_polygon].each do |name|
    RGSS.define_singleton_method(name) { |*args| drawn << args }
  end
  dll = ->(library, name, *args) { Win32API.new(library, name, args.map { |arg| arg.is_a?(String) ? "p" : "l" }, "l").call(*args) }
  answers = [dll.call("TRGSSX", "BlendBlt", info, 1, 2, 3, 4, info, 5, 6, 3), dll.call("TRGSSX", "RopBlt", info, 1, 2, 3, 4, info, 5, 6, 3),
             dll.call("TRGSSX", "RopBlt", info, 1, 2, 3, 4, info, 5, 6, 0x660046), dll.call("TRGSSX", "BlendBlt", info, 1, 2, 0, 4, info, 5, 6, 3)]
  errors = check.call(answers == [0, 258, 0, 1] && drawn == [3, 0x660046].map { |op| [bitmap, 1, 2, 3, 4, bitmap, 5, 6, op, nil] },
                      "TRGSSX blends and does raster operations (#{answers}, #{drawn.inspect})")
  region = ->(name, *args) { dll.call("gdi32", name, *args) }
  square = region.call("CreateRectRgn", 0, 0, 4, 3)
  region.call("CombineRgn", square, square, region.call("CreatePolygonRgn", [1, 0, 3, 0, 3, 2, 1, 2].pack("l*"), 4, 1), 4)
  drawn.clear
  dll.call("TRGSSX", "ClipBlt", info, 0, 0, 9, 9, info, 0, 0, square)
  rows = drawn[0][9].unpack("l*").each_slice(3).to_a
  errors += check.call(rows == [[0, 0, 1], [0, 3, 4], [1, 0, 1], [1, 3, 4], [2, 0, 4]], "ClipBlt stays in a combined region (#{rows})")
  oval = region.call("CreateEllipticRgn", 2, 1, 10, 9)
  rows = Win32API::Region.rows(oval).unpack("l*").each_slice(3).to_a
  errors += check.call(rows == [[1, 4, 7], [2, 3, 8], [3, 2, 9], [4, 2, 9], [5, 2, 9], [6, 3, 8], [7, 4, 7]], "an ellipse is gdi32's (#{rows})")
  errors += check.call([region.call("DeleteObject", oval), region.call("DeleteObject", oval)] == [1, 0], "DeleteObject frees a region once")
  drawn.clear
  dll.call("TRGSSX", "SetSmoothingMode", 4)
  dll.call("TRGSSX", "DrawSpoke", info, 8, 8, 6, 5, -1, 1)
  dll.call("TRGSSX", "SetSmoothingMode", 0)
  dll.call("TRGSSX", "FillRegularPolygon", info, 8, 8, 12, 6, -1, -2, 1)
  spoke, hexagon = drawn.map { |args| args[1].unpack("l*").each_slice(2).to_a }
  errors += check.call(spoke == [[8, 8], [8, 2], [13, 7], [11, 12], [5, 12], [3, 7]] && drawn[0][2..] == [-1, 1, true, true] &&
                       hexagon == [[8, -4], [18, 2], [18, 14], [8, 20], [-2, 14], [-2, 3]] &&
                       drawn[1][2..] == [-1, -2, true, false, [8, 8, 12].pack("l3")], "corners are where the DLL has them (#{drawn.inspect})")
  drawn.clear
  dll.call("TRGSSX", "FillPolygon", info, [1, 2, 3, 4, 5, 6].pack("l!*"), 3, 7, 8, 0)
  errors + check.call(drawn == [[bitmap, [1, 2, 3, 4, 5, 6].pack("l*"), 7, 8, false, false, nil]], "a script's points reach FillPolygon")
end

# tktk_bitmap.dll's drawing without a host, called the way its script does; the pixels are render_probe's to check.
def check_tktk_bitmap(check, bitmap)
  calls = []
  RGSS.define_singleton_method(:bitmap_invert) { |*args| calls << args }
  RGSS.define_singleton_method(:bitmap_blend) { |*args| calls << args }
  light = RGSS::Bitmap.new(8, 8)
  Win32API.new("tktk_bitmap", "InvertColor", "n", "i").call(light.object_id)
  Win32API.new("tktk_bitmap", "BlendBlt", "n i i n i i i i i i", "i")
          .call(bitmap.object_id, 1, 2, light.object_id, 0, 0, 8, 8, 3, 255)
  check.call(calls == [[light], [bitmap, 1, 2, light, 0, 0, 8, 8, 3, 255]], "tktk_bitmap draws (#{calls.inspect})")
end

# The keyboard and mouse of user32.dll, over the keys the SDL backend reports.
def check_user32(check)
  keys = { 0x47 => 7, 0x41 => 4 }
  shown = nil
  RGSS.define_singleton_method(:_vkey) do |vkey, take|
    bits = keys.fetch(vkey, 0)
    keys[vkey] = bits & ~2 if take
    bits
  end
  RGSS.define_singleton_method(:_show_cursor) { |on| shown = on }
  async = Win32API.new("user32", "GetAsyncKeyState", "i", "i")
  answers = [async.call(0x47), async.call(0x47), async.call(0x41), Win32API.new("user32", "GetKeyState", "i", "i").call(0x47)]
  errors = check.call(answers == [-32_767, -32_768, 0, -127], "user32 answers for held, hit and toggled keys (#{answers})")
  state = "\0" * 256
  Win32API.new("user32", "GetKeyboardState", "p", "i").call(state)
  errors += check.call(state.bytesize == 256 && state.getbyte(0x47) == 0x81 && state.getbyte(0x41) == 1,
                       "GetKeyboardState fills all 256 keys")
  cursor = Win32API.new("user32", "ShowCursor", "i", "i")
  errors += check.call([cursor.call(0), shown, cursor.call(1), shown] == [-1, false, 0, true],
                       "ShowCursor counts, and hides the pointer below zero")
  # No keyboard: the RGSS buttons stand for their keys.
  RGSS.define_singleton_method(:_vkey) { |*| nil }
  RGSS::Input.const_set(:SYMBOL_KEYS, { C: 0, B: 1 })
  %i[@pressed @triggered].each { |name| RGSS::Input.instance_variable_set(name, [true, false]) }
  answers = [async.call(0x0D), async.call(0x1B), async.call(0x47)]
  RGSS::Input.send(:remove_const, :SYMBOL_KEYS)
  errors + check.call(answers == [-32_767, 0, 0], "a touch pad's C is the Enter key (#{answers})")
end

# kernel32.dll's INI functions on a real file, and its text conversion.
def check_kernel32(check)
  errors = 0
  Dir.mktmpdir do |dir|
    File.binwrite("#{dir}/Game.ini", "[Game]\r\nLibrary=RGSS104J.dll\r\n; Title=no\r\nTitle = \"My game\"\r\n\r\n[Keys]\r\nA=12x\r\n")
    read = lambda do |section, key, size = 32|
      buffer = "\xFF".b * 32
      length = Win32API.new("kernel32", "GetPrivateProfileStringA", "ppppip", "i")
                       .call(section, key, "none", buffer, size, "#{dir}\\GAME.INI")
      [length, buffer.byteslice(0, length), buffer.getbyte(length), buffer.bytesize]
    end
    got = [read.call("game", "TITLE"), read.call("Game", "x"), read.call("Game", "Title", 4), read.call(0, 0), read.call("Game", nil)]
    errors += check.call(got == [[7, "My game", 0, 32], [4, "none", 0, 32], [3, "My ", 0, 32], [10, "Game\0Keys\0", 0, 32],
                                 [14, "Library\0Title\0", 0, 32]], "GetPrivateProfileString reads an INI file (#{got})")
    int = Win32API.new("kernel32", "GetPrivateProfileInt", "ppip", "i")
    got = [int.call("Keys", "A", 5, "#{dir}/Game.ini"), int.call("Keys", "B", 5, "#{dir}/Game.ini"), int.call("Keys", "B", 5, "#{dir}/none.ini")]
    errors += check.call(got == [12, 5, 5], "GetPrivateProfileInt reads a number, or the default (#{got})")
    write = Win32API.new("kernel32", "WritePrivateProfileString", "pppp", "i")
    [["Game", "Title", "New"], %w[Game Full 1], ["Game", "Library", nil], ["Keys", nil, nil], %w[Window X 3]].each do |args|
      write.call(*args, "#{dir}/game.ini")
    end
    text = File.binread("#{dir}/Game.ini")
    errors += check.call(text == "[Game]\r\n; Title=no\r\nTitle=New\r\nFull=1\r\n\r\n[Window]\r\nX=3\r\n",
                         "WritePrivateProfileString changes, adds and removes (#{text.inspect})")
  end
  wide = "\0" * 16
  to = Win32API.new("kernel32", "MultiByteToWideChar", "ilpipi", "i")
  from = Win32API.new("kernel32", "WideCharToMultiByte", "ilpipipp", "i")
  size = to.call(65_001, 0, "aあ😀", -1, 0, 0)
  to.call(65_001, 0, "aあ😀", -1, wide, 8)
  back = "\0" * 16
  length = from.call(65_001, 0, wide, -1, back, 16, nil, nil)
  errors + check.call(size == 5 && wide.unpack("v5") == [0x61, 0x3042, 0xD83D, 0xDE00, 0] && length == 9 &&
                      back.byteslice(0, 8) == "aあ😀".b && to.call(65_001, 0, "abc", -1, wide, 2) == 0,
                      "text goes to UTF-16 and back (#{size}, #{wide.unpack('v8')}, #{length})")
end

# Project-independent: the RGSS standard library the player supplies
# (mruby-rpgxp/mrblib/rgss_library.rb). Driven against the fake native classes at
# the top of this file, so the *behaviour* a game's own engine depends on —
# not merely the existence of the constants — is checked on every run.
def check_rgss_library
  errors = 0
  check = lambda do |cond, msg|
    next 0 if cond
    warn "  FAIL #{msg}"
    1
  end

  # Win32API: a registered block or the DLL host answers a game's own DLL; anything else stays a stub answering 0.
  sent = []
  replies = ["B 0 4142\nR 2\n", "R p6869\n", "R n\n", "R 4294967295\n", "E fault\n", "U\n", nil]
  fake = Object.new
  fake.define_singleton_method(:dll_host_request) { |text| sent << text; replies.shift }
  Win32API::Host.transport = fake
  buffer = +"ab"
  errors += check.call(Win32API.new("System/My.DLL", "Up", "pl", "l").call(buffer, -1) == 2 && buffer == "AB" &&
                       sent[0] == "X System/My.DLL Up l p6162 i4294967295\n",
                       "Win32API sends a call to the DLL host and takes the buffer back (#{sent[0].inspect}, #{buffer})")
  name = Win32API.new("my", "Name", "", "p")
  errors += check.call(name.call == "hi" && name.Call.nil?, "Win32API returns a 'p' export as a String, null as nil")
  errors += check.call(Win32API.new("my", "Neg", "", "l").call == -1, "Win32API's integer result is signed")
  errors += check.call(Win32API.new("my", "Crash", "", "l").call == 0, "a faulted call answers 0")
  unserved = Win32API.new("user32", "GetScrollPos", "i", "i")
  errors += check.call(unserved.call(1) == 0 && unserved.call(1) == 0 && sent.size == 6,
                       "a function no host has is asked for once (#{sent.size} requests)")
  errors += check.call(Win32API.new("my", "Gone", "", "l").call == 0, "a host that is not there leaves the stub")
  Win32API.register("My.dll", "Add") { |a, b| a + b }
  errors += check.call(Win32API.new("System\\MY", "Add", "ll", "l").call(2, 3) == 5 && sent.size == 7,
                       "Win32API.register answers in Ruby, without the host")
  # A Ruby extension: the host asks for a module and a method while it loads, then runs the method's C function.
  sent.clear
  replies.replace(["Q module n #{'ExtProbe'.unpack1('H*')}\n", "Q def o1 m #{'twice'.unpack1('H*')} 4660 1\n", "R t\n",
                   "R i42\n", "B 0 s4142\nT o2\n"])
  Win32API.new("msvcrt-ruby191", "Init_LoadSo", "ii", "i").call(0, 0)
  loaded = load_so("./ext_probe.so", "Init_ext_probe")
  errors += check.call(loaded == true && sent[1] == "= o1:m:0\n" && sent[2] == "= n\n",
                       "load_so answers the host's questions (#{sent.inspect})")
  errors += check.call(ExtProbe.twice(21) == 42 && sent[3] == "M 4660 1 o1:m:0 n i21\n",
                       "an extension's method runs in the host (#{sent[3].inspect})")
  shout = +"ab"
  raised = begin
    ExtProbe.twice(shout, ArgumentError.new("from the extension"))
  rescue ArgumentError => e
    e.message
  end
  errors += check.call(raised == "from the extension" && shout == "AB" && sent[4] == "M 4660 1 o1:m:0 n s6162 o2:o:3\n",
                       "a changed argument and the extension's exception come back (#{raised.inspect}, #{shout})")
  Win32API::Host.transport = nil
  errors += check_trgssx(check)
  errors += check_user32(check)
  errors += check_kernel32(check)

  viewport = RGSS::Viewport.new(RGSS::Rect.new(0, 0, 640, 480))
  sprite = RPG::Sprite.new(viewport)
  sprite.x = 100
  sprite.y = 200

  # The battler transitions are timed effects: `effect?` is what a battle scene
  # waits on, so each has to start one and each has to end.
  errors += check.call(!sprite.effect?, "a fresh RPG::Sprite reports an effect")
  sprite.whiten
  errors += check.call(sprite.effect?, "whiten did not start an effect")
  16.times { sprite.update }
  errors += check.call(!sprite.effect?, "whiten never ended (16 frames)")
  sprite.appear
  16.times { sprite.update }
  errors += check.call(sprite.opacity == 255, "appear ended at opacity #{sprite.opacity}")
  sprite.escape
  32.times { sprite.update }
  errors += check.call(!sprite.effect?, "escape never ended (32 frames)")
  sprite.collapse
  48.times { sprite.update }
  errors += check.call(!sprite.effect?, "collapse never ended (48 frames)")

  # The damage pop-up: its own sprite at z 3000, the number drawn unsigned, a
  # recovery in green, CRITICAL above it, gone after 40 frames.
  sprite.damage(120, true)
  pop = sprite.instance_variable_get(:@_damage_sprite)
  errors += check.call(!pop.nil? && pop.z == 3000, "damage pop-up is not at z 3000")
  drawn = pop.nil? ? [] : pop.bitmap.texts.map { |t| t[4] }
  errors += check.call(drawn.include?("120"), "damage did not draw its value")
  errors += check.call(drawn.include?("CRITICAL"), "a critical did not draw CRITICAL")
  40.times { sprite.update }
  errors += check.call(!sprite.effect?, "the damage pop-up never expired")
  sprite.damage(-30, false)
  recovery = sprite.instance_variable_get(:@_damage_sprite)
  errors += check.call(!recovery.nil? &&
                       recovery.bitmap.texts.map { |t| t[4] }.include?("30"),
                       "recovery did not draw its value unsigned")
  sprite.dispose_damage

  sprite.blink_on
  errors += check.call(sprite.blink?, "blink_on did not turn blinking on")
  sprite.update
  errors += check.call(!sprite.effect?, "blinking must not count as an effect")
  sprite.blink_off
  errors += check.call(!sprite.blink?, "blink_off did not turn blinking off")

  # An animation over the sprite: 16 cell sprites aimed from the frame's cell
  # data, the timing's SE played and its flash fired. Full opacity first — the
  # collapse above faded the sprite out, and a cell's opacity is scaled by the
  # sprite's, so the cells would be invisible too (which is RGSS's own rule).
  sprite.opacity = 255
  RGSS::Audio.reset
  cells = FakeTable.new([[3, 10, -20, 200, 45, 1, 128, 1]] +
                        Array.new(15) { [-1, 0, 0, 100, 0, 0, 255, 0] })
  flash_color = RGSS::Color.new(255, 255, 255, 255)
  animation = FakeAnimation.new(
    2, "Anim1", 0, 1, [FakeFrame.new(cells), FakeFrame.new(cells)],
    [FakeTiming.new(0, 0, FakeSE.new("Hit", 80, 100), 1, flash_color, 5)]
  )
  sprite.animation(animation, true)
  cell_sprites = sprite.instance_variable_get(:@_animation_sprites)
  errors += check.call(cell_sprites.size == 16,
                       "#{cell_sprites.size} animation cell sprites, expected 16")
  cell = cell_sprites[0]
  errors += check.call(cell.visible, "the first animation cell is not visible")
  errors += check.call(cell.src_rect.x == 3 % 5 * 192 && cell.src_rect.width == 192,
                       "animation cell reads the wrong 192x192 patch")
  errors += check.call(cell.z == 2000, "animation cell is not at z 2000")
  errors += check.call(cell.zoom_x == 2.0, "animation cell zoom is #{cell.zoom_x}")
  errors += check.call(cell.angle == 45, "animation cell angle is #{cell.angle}")
  errors += check.call(cell.mirror, "animation cell is not mirrored")
  errors += check.call(cell.opacity == 128, "animation cell opacity is #{cell.opacity}")
  errors += check.call(!cell_sprites[1].visible, "an unused cell is visible")
  errors += check.call(RGSS::Audio.played == [["Audio/SE/Hit", 80, 100]],
                       "the timing's SE did not play (#{RGSS::Audio.played.inspect})")
  errors += check.call(sprite.flashes == [[flash_color, 10]],
                       "the timing's flash did not fire (#{sprite.flashes.inspect})")
  moved_from = cell.x
  sprite.x = sprite.x + 40
  errors += check.call(cell.x - moved_from == 40,
                       "animation cells did not follow the sprite")
  RGSS::Graphics.frame_count = 0
  sprite.update
  errors += check.call(sprite.effect?, "the animation ended a frame early")
  RGSS::Graphics.frame_count = 2
  sprite.update
  errors += check.call(!sprite.effect?, "the animation never ended")

  # Weather: 40 recycled drops, only `max` of them shown, each moving per frame.
  weather = RPG::Weather.new(viewport)
  errors += check.call(weather.type == 0 && weather.max == 0,
                       "weather does not start clear")
  weather.type = 1
  weather.max = 20
  drops = weather.instance_variable_get(:@sprites)
  errors += check.call(drops[1].visible && !drops[25].visible,
                       "weather shows the wrong number of drops")
  errors += check.call(drops[1].bitmap.width == 7, "rain drops use the wrong bitmap")
  weather.ox = 5
  errors += check.call(drops[0].ox == 5, "weather ox did not reach its sprites")
  before = [drops[1].x, drops[1].y]
  weather.update
  errors += check.call([drops[1].x, drops[1].y] != before, "no weather drop moved")

  # Errno, which every game's "Main" names in `rescue Errno::ENOENT` and mruby
  # does not ship. The clause is evaluated when an exception passes through it,
  # so a missing constant turned any exception leaving the game loop into a
  # NameError. CRuby has its own Errno, so what is checked here is the *shape*
  # our fill-in has to match (rgss_library.rb only defines what is absent).
  errors += check.call(Errno::ENOENT.ancestors.include?(StandardError),
                       "Errno::ENOENT is not a StandardError")
  errors += check.call(
    Errno::ENOENT.new("Data/Foo.rxdata").message ==
      "No such file or directory - Data/Foo.rxdata",
    "Errno::ENOENT's message is not RGSS's shape (the stock Main strips it)"
  )
  # The cache: one bitmap per path, a hue variant of its own, a blank for an
  # empty name, and — our deviation from RGSS — a blank for an asset that will
  # not load rather than a raise that would end the game.
  plain = RPG::Cache.character("Hero", 0)
  errors += check.call(plain.equal?(RPG::Cache.character("Hero", 0)),
                       "RPG::Cache reloaded a cached bitmap")
  hued = RPG::Cache.character("Hero", 120)
  errors += check.call(!hued.equal?(plain) && hued.hue == 120,
                       "RPG::Cache did not build a hue variant")
  # The variant is a *copy* of the cached bitmap, as RGSS's own version is
  # (`@cache[path].clone`), and hue_change rewrites pixels in place — so a copy
  # that shared them would recolour every later user of the plain charset too.
  # The native side is where that can actually go wrong (RGSS::Bitmap
  # #initialize_copy); this only holds the contract the cache is written to.
  errors += check.call(plain.hue.nil?,
                       "building a hue variant recoloured the cached original")
  errors += check.call(hued.equal?(RPG::Cache.character("Hero", 120)),
                       "RPG::Cache rebuilt a cached hue variant")
  errors += check.call(RPG::Cache.character("", 0).width == 32,
                       "an empty name did not give a blank bitmap")
  errors += check.call(RPG::Cache.picture("MissingOnPurpose").width == 32,
                       "a missing asset did not fall back to a blank bitmap")
  errors += check.call(RPG::Cache.tile("Grass", 384 + 9, 0).width == 32,
                       "RPG::Cache.tile did not cut a 32x32 tile")
  RPG::Cache.clear
  errors += check.call(!RPG::Cache.character("Hero", 0).equal?(plain),
                       "RPG::Cache.clear did not empty the cache")

  if errors.zero?
    puts "  RGSS standard library: RPG::Sprite effects/animation, RPG::Weather " \
         "and RPG::Cache behave"
  end
  errors
end

# Stand-ins for the RPG::Animation records the editor stores (the real ones come
# from rgss_data.rb, built by Marshal); `cell_data` is a Table, indexed [cell,
# field].
FakeTable = Struct.new(:rows) do
  def [](i, j); rows[i] ? rows[i][j] : nil; end
end
FakeFrame = Struct.new(:cell_data)
FakeTiming = Struct.new(:frame, :condition, :se, :flash_scope, :flash_color,
                        :flash_duration)
FakeSE = Struct.new(:name, :volume, :pitch)
FakeAnimation = Struct.new(:frame_max, :animation_name, :animation_hue,
                           :position, :frames, :timings)

# Project-independent: the per-frame watch the driver installs. It reports each
# scene a game moves to — read from the game's own `$scene`, which RGSS's Main
# loops on — as the marker scripts/rpgxp/boot_check.bash asserts a game got past
# its title with. Reported once per scene, not once per frame.
def check_scene_reporting
  errors = 0
  check = lambda do |cond, msg|
    next 0 if cond
    warn "  FAIL #{msg}"
    1
  end

  # Stand-ins for a game's own scene classes.
  Object.const_set(:HostCheckSceneTitle, Class.new) unless Object.const_defined?(:HostCheckSceneTitle)
  Object.const_set(:HostCheckSceneMap, Class.new) unless Object.const_defined?(:HostCheckSceneMap)

  lines = []
  previous_scene = $scene
  captured = $stderr
  begin
    $stderr = FakeErr.new(lines)
    $scene = HostCheckSceneTitle.new
    3.times { RPGXP::ScriptHost.watch_frame }
    $scene = HostCheckSceneMap.new
    RPGXP::ScriptHost.watch_frame
    $scene = nil
    RPGXP::ScriptHost.watch_frame
  ensure
    $stderr = captured
    $scene = previous_scene
  end

  markers = lines.grep(/\[RPGXP-HOST-SCENE\]/)
  errors += check.call(markers.size == 2,
                       "expected one marker per scene, got #{markers.inspect}")
  errors += check.call(markers[0].to_s.include?("HostCheckSceneTitle") &&
                       markers[1].to_s.include?("HostCheckSceneMap"),
                       "the markers do not name the scenes (#{markers.inspect})")
  # Without the native --rgss_host_new_game constant nothing is synthesised: a
  # normal boot must not press keys at the player.
  errors += check.call(RPGXP::ScriptHost.auto_new_game? == false,
                       "auto_new_game? is on without the flag")
  puts "  [RPGXP-HOST-SCENE] is reported once per scene the game reaches" if errors.zero?
  errors
end

# Collects what the host writes to stderr.
class FakeErr
  def initialize(lines); @lines = lines; end
  def puts(*args); args.flatten.each { |a| @lines << a.to_s }; end
  def write(s); @lines << s.to_s; end
  def print(*args); args.each { |a| @lines << a.to_s }; end
  def flush; end
end

# Project-independent: the host is the default boot path, and
# RGSS_SCRIPT_HOST is the opt-out that restores the built-in flow. Guarding it
# here as well as in mruby-rpgxp/test keeps the two spellings of the rule (the
# CRuby harness and the built engine) from drifting apart.
def check_enabled_default
  previous = ENV["RGSS_SCRIPT_HOST"]
  errors = 0
  check = lambda do |want, msg|
    next 0 if RPGXP::ScriptHost.enabled? == want
    warn "  FAIL #{msg}"
    1
  end

  ENV.delete("RGSS_SCRIPT_HOST")
  errors += check.call(true, "ScriptHost.enabled? is false with RGSS_SCRIPT_HOST unset")
  ENV["RGSS_SCRIPT_HOST"] = ""
  errors += check.call(true, "an empty RGSS_SCRIPT_HOST should leave the default (on)")
  RPGXP::ScriptHost::DISABLED_VALUES.each do |off|
    ENV["RGSS_SCRIPT_HOST"] = off
    errors += check.call(false, "RGSS_SCRIPT_HOST=#{off} did not switch the host off")
  end
  ENV["RGSS_SCRIPT_HOST"] = "1"
  errors += check.call(true, "RGSS_SCRIPT_HOST=1 did not keep the host on")

  # The native binary has no ENV to offer the Ruby side, so it resolves
  # --rgss_script_host / RGSS_SCRIPT_HOST itself and passes the answer down as a
  # constant (src/main.cxx). That channel wins over the environment.
  begin
    Object.const_set(:RGSS_SCRIPT_HOST, false)
    errors += check.call(false, "the RGSS_SCRIPT_HOST constant did not switch the host off")
    Object.send(:remove_const, :RGSS_SCRIPT_HOST)
    Object.const_set(:RGSS_SCRIPT_HOST, true)
    ENV["RGSS_SCRIPT_HOST"] = "0"
    errors += check.call(true, "the RGSS_SCRIPT_HOST constant should win over the environment")
  ensure
    Object.send(:remove_const, :RGSS_SCRIPT_HOST) if Object.const_defined?(:RGSS_SCRIPT_HOST)
  end

  puts "  ScriptHost.enabled? defaults on; #{RPGXP::ScriptHost::DISABLED_VALUES.join('/')} opt out " \
       "(env or the native RGSS_SCRIPT_HOST constant)" if errors.zero?
  errors
ensure
  previous.nil? ? ENV.delete("RGSS_SCRIPT_HOST") : ENV["RGSS_SCRIPT_HOST"] = previous
end

# Every XP project under `root` that carries scripts: an editor project (a loose
# Data/Scripts.rxdata) or a *released* one, which keeps Scripts.rxdata inside its
# encrypted Game.rgssad with no loose Data/ to glob for.
def discover_games(root)
  return [] unless Dir.exist?(root)
  loose = Dir.glob(File.join(root, "**", "Data", "Scripts.rxdata"))
              .map { |f| File.dirname(File.dirname(f)) }
  packed = Dir.glob(File.join(root, "**", "Game.rgssad"))
              .map { |f| File.dirname(f) }
  (loose + packed).sort.uniq
end

games = ARGV.dup
games = discover_games(File.expand_path("../../data", __dir__)) if games.empty?

# The project-independent checks run first, so they still guard the rules when
# no test bed has been downloaded.
# Ruby 1.8 source a later compiler refuses, as ScriptHost.eval_section rewrites it for a second try.
def check_ruby18_source
  source = "    super (0, 0, 160, 64)\n  unless $DEBUG\u3000# test play\n  alias old_name name unless $@\n"
  want = "    super(0, 0, 160, 64)\n  unless $DEBUG__wide # test play\n  alias old_name name unless $__rgss_backtrace\n"
  got = RPGXP::ScriptHost.ruby18_source(source)
  if got != want
    warn "  FAIL ruby18_source: #{got.inspect}"
    return 1
  end
  untouched = "super(1)\nx = $DEBUG ? 1 : 2\n"
  if RPGXP::ScriptHost.ruby18_source(untouched) != untouched
    warn "  FAIL ruby18_source changed source that needs nothing"
    return 1
  end
  puts "  ScriptHost.ruby18_source rewrites `super (`, a global before a full-width space, and $@"
  0
end

errors = check_enabled_default + check_run_defines_top_level + check_rgss_library + check_ruby18_source +
         check_scene_reporting

if games.empty?
  warn "no XP test-bed game found (run scripts/download/opengame-xp.bash first)"
  exit(errors.zero? ? 0 : 1)
end

checker = Checker.new
games.each { |g| checker.check_game(g) }
errors += checker.errors
if errors.zero?
  puts "OK: XP script host decodes, installs built-ins and evaluates real scripts"
else
  warn "#{errors} error(s)"
end
exit(errors.zero? ? 0 : 1)
