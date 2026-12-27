# Python library pieces games import, kept apart from expr.rb's interpreter
# (which reaches them through a few PyLib hooks):
# - `re`: match/search/fullmatch/sub/subn/findall/finditer/split/escape/
#   compile over Onigmo. Patterns are rewritten to Ruby syntax: (?P<n>...)
#   and (?P=n), \Z, and ^/$ anchored to the whole string unless re.M.
#   Differences: \w, \d and \s are ASCII-only, and an empty match at the very
#   end of the string is not found under mruby (sub/findall skip it).
# - `datetime`: date, datetime (today/now, fields, strftime's common codes,
#   isoformat, arithmetic and comparison) and timedelta.
# - `os` / `os.path`: join, basename, dirname, split, splitext and exists/
#   isfile/isdir against the game directory and its archives; os.environ
#   reads as empty. `time.time()`; pygame's event constants.
# - The Ren'Py classes user Python subclasses: Action, BarValue, InputValue
#   and renpy.Displayable (displayable.rb draws them), with ui.adjustment,
#   and what a screen does with their instances (an action is called, a
#   displayable rendered and sent events).
# Anything else these modules have raises UnsupportedCall, which is logged.
module Renpy
  # A value of one of those modules: kind names it (:re_pattern, :re_match,
  # :date, :datetime, :timedelta, :render, :disp, :solid, :canvas, :event,
  # :adjustment), data
  # holds its fields.
  class PyNative
    attr_reader :kind, :data

    def initialize(kind, data)
      @kind = kind
      @data = data
    end

    def to_s
      PyLib.native_repr(self)
    end

    def ==(other)
      other.is_a?(PyNative) && PyLib.native_cmp(self, other) == 0
    end

    def eql?(other)
      self == other
    end

    def hash
      PyLib.time_key(self).nil? ? object_id : PyLib.time_key(self).hash
    end

    # Dates and times order among their own kind; nil otherwise.
    def <=>(other)
      other.is_a?(PyNative) ? PyLib.native_cmp(self, other) : nil
    end
  end

  module PyLib
    # Python's flag values; Ruby's Regexp options differ.
    RE_FLAGS = { "I" => 2, "IGNORECASE" => 2, "M" => 8, "MULTILINE" => 8, "S" => 16, "DOTALL" => 16,
                 "X" => 64, "VERBOSE" => 64, "A" => 256, "ASCII" => 256, "U" => 32, "UNICODE" => 32 }.freeze
    # What re.escape backslashes (Python 3.7+).
    RE_SPECIAL = "()[]{}?*+-|^$\\.&~# \t\n\r\v\f"
    PYGAME = { "QUIT" => 256, "KEYDOWN" => 768, "KEYUP" => 769, "MOUSEMOTION" => 1024,
               "MOUSEBUTTONDOWN" => 1025, "MOUSEBUTTONUP" => 1026 }.freeze
    # What a displayable's event() gets for renpy.timeout (Ren'Py's TIMEEVENT).
    TIMEEVENT = 0x8003
    DAY_NAMES = %w[Monday Tuesday Wednesday Thursday Friday Saturday Sunday].freeze
    MONTH_NAMES = %w[January February March April May June July August September October November December].freeze
    # The Ren'Py classes user code subclasses, each with its default methods
    # (unbound builtins: none of the defaults needs self).
    BASES = { "Action" => %w[__init__ __call__ get_sensitive get_selected get_tooltip periodic predict unhovered],
              "BarValue" => %w[__init__ get_adjustment get_style get_tooltip periodic replaces],
              "InputValue" => %w[__init__ get_text set_text enter],
              "renpy.Displayable" => %w[__init__ render event visit visit_all per_interact focusable is_focused get_placement
                                        place predict predict_one set_transform_event find_focusable],
              # Its own methods are renpy.Displayable's; the class only adds the delay.
              "renpy.display.transition.Transition" => [] }.freeze
    CALLS = %w[re.compile re.match re.search re.fullmatch re.sub re.subn re.findall re.finditer re.split re.escape
               datetime.date datetime.datetime datetime.timedelta datetime.date.today datetime.datetime.now
               datetime.datetime.today os.path.join os.path.basename os.path.dirname os.path.split
               os.path.splitext os.path.exists os.path.isfile os.path.isdir os.path.normpath os.getenv
               shutil.copy shutil.copy2 shutil.copyfile shutil.move
               renpy.error renpy.python.py_eval renpy.seen_label
               time.time time.monotonic renpy.Render renpy.render renpy.version renpy.list_files renpy.redraw renpy.timeout
               renpy.restart_interaction renpy.register_statement renpy.register_shader renpy.curry renpy.IgnoreEvent ui.adjustment Solid MouseDisplayable Null achievement.has achievement.sync].freeze

    # Version tuple games gate features on; the headless SDK bed is the 8.3 series.
    RENPY_VERSION = [8, 3, 7].freeze

    @project = nil
    @hook = nil
    @restart = false

    AUDIO_CALLS = %w[play queue stop set_volume set_pause get_pause get_playing is_playing is_music get_pos get_duration
                     get_loop channel_defined register_channel].freeze

    # [module, function] of a renpy.music / renpy.sound call, else nil.
    def self.audio_call(name)
      m = name.match(/\Arenpy\.(music|sound)\.(\w+)\z/)
      m.nil? || !AUDIO_CALLS.include?(m[2]) ? nil : [m[1], m[2]]
    end

    # The playing scene, with the channels; outside of play only registering
    # them works.
    def self.bind_audio(scene)
      @audio = @sounds = scene
    end

    def self.scene
      @audio
    end

    # The menu screen open, as renpy.current_screen() has it there.
    class << self
      attr_accessor :menu_name, :in_replay
      # Who has the channels: the playing scene, or the title's Sounds.
      attr_writer :sounds
      # What the last focused button's `tooltip` said, and the actions with a
      # `periodic` of their own a layout met (nil: not collected).
      attr_accessor :tooltip, :last_tooltip, :tooltip_read, :periodics
    end

    # The title's own channels, a frame on.
    def self.title_tick
      @sounds.update if @audio.nil? && !@sounds.nil?
    end

    def self.title_host
      @sounds
    end

    def self.sounds?
      !@sounds.nil?
    end

    def self.leave_title
      @sounds.leave if @audio.nil? && !@sounds.nil?
    end

    # The end of a hover, for an action that listens for it (Tooltip.Action).
    def self.unhovered(it)
      [it.props["hovered"], it.action].compact.each do |src|
        (action_objects(src, it.scope) || []).each do |o|
          screen_call(Python.getattr(o, "unhovered"), [], it.scope, "#{o.cls.name}.unhovered") if own_method?(o, "unhovered")
        end
      end
    end

    # Whether a class below Action defines meth.
    def self.own_method?(o, meth)
      o.is_a?(PyInstance) && !o.cls.find(meth)[1].equal?(base_class("Action").find(meth)[1])
    end

    def self.project
      @project
    end

    def self.run_audio(mod, fn, args, kw)
      return @sounds.audio_request(mod, fn, args, kw) unless @sounds.nil?
      if fn == "register_channel"
        mixer = args[1] || kw["mixer"]
        loops = args.size > 2 ? args[2] : kw["loop"]
        Renpy.register_channel(args[0] || kw["name"], mixer, loops, kw["file_prefix"], kw["file_suffix"])
      elsif %w[play queue stop set_volume set_pause].include?(fn)
        $stderr.puts "[RENPY-AUDIO] renpy.#{mod}.#{fn}: no game is playing"
      end
      { "is_playing" => false, "get_pause" => false, "is_music" => false, "get_duration" => 0.0 }[fn]
    end

    # The running game's project (os.path against its files) and the scene's
    # Python hook (audio and the like from screen-side Python).
    def self.bind_scene(project, hook)
      @seen_labels = nil
      @audio = @sounds = nil
      @tooltip = @last_tooltip = @lit_rect = @drag_group = nil
      @focus_rects = {}
      @in_replay = nil
      @project = project
      Seen.bind(project.nil? ? nil : project.dir)
      Python.reset_modules
      @hook = hook
      # The play scene binds one that draws every kind of image.
      self.painter = RenpyVN::Painter.new(project, lambda { |src| RenpyVN.file_image(project, src) })
    end

    # A file of the game's, loose or in an archive.
    def self.game_bytes(rel)
      raise Renpy::Error, "#{rel}: no game to read it from" if @project.nil?
      @project.read("game/#{rel}")
    end

    def self.mark_label_seen(pc)
      @seen_labels[pc] = true unless @seen_labels.nil?
    end

    def self.call?(name)
      CALLS.include?(name) || name.start_with?("<") || WIDGET_CALLS.include?(name) || ALIASES.key?(name) ||
        !base_method(name).nil? || !warper(name).nil? || !audio_call(name).nil? || StdLib::CALLS.include?(name)
    end

    # The ATL warper `_warper.ease` names, or nil.
    def self.warper(name)
      return nil unless name.start_with?("_warper.")
      ATL::WARPERS.include?(name[8..]) ? name[8..] : nil
    end

    # "Action.__init__" and the like: [class, method], else nil.
    def self.base_method(name)
      dot = name.rindex(".")
      dot.nil? || !BASES.key?(name[0, dot]) ? nil : [name[0, dot], name[(dot + 1)..]]
    end

    # ---- names: modules' constants and Ren'Py's base classes

    # renpy.android/ios/emscripten/windows/macintosh/linux host booleans.
    # mruby has no Ruby-level target string; unknown hosts use the desktop profile.
    def self.platform_flags(p)
      s = p.to_s.downcase
      k = :linux
      if s.include?("emscripten") || s.include?("wasm")
        k = :emscripten
      elsif s.include?("android")
        k = :android
      elsif s.include?("ios") || s.include?("iphone") || s.include?("ipad")
        k = :ios
      elsif s.include?("mingw") || s.include?("mswin") || s.include?("windows")
        k = :windows
      elsif s.include?("darwin") || s.include?("mac")
        k = :macintosh
      end
      { "android" => k == :android, "ios" => k == :ios, "emscripten" => k == :emscripten,
        "windows" => k == :windows, "macintosh" => k == :macintosh, "linux" => k == :linux }.freeze
    end

    HOST_PLATFORM = platform_flags(Object.const_defined?(:RUBY_PLATFORM) ? RUBY_PLATFORM : "linux").freeze

    # renpy.session: kept until the program ends.
    def self.session
      @session = {} if @session.nil?
      @session
    end

    # [found, value] of a name nothing else defines.
    def self.lookup(name, store)
      name = ALIASES[name] || name
      return [true, base_class(name)] if BASES.key?(name)
      return [true, object_class] if OBJECTS.include?(name)
      mixin = name[((name.rindex(".") || -1) + 1)..]
      return [true, StdLib.value(mixin)] if StdLib.key?(mixin) && (mixin == name || name.start_with?("renpy."))
      return [true, function_value(name)] if name.start_with?("renpy.") && call?(name)
      return [true, ignore_event] if name == "renpy.IgnoreEvent"
      return [true, scene.nil?] if name == "main_menu"
      return [true, @in_replay] if name == "_in_replay"
      # What `menu` may be set to.
      return [true, function_value(name)] if name == "nvl_menu" || name == "renpy.display_menu"
      return [true, RENPY_VERSION.join(".")] if name == "renpy.version_only"
      return [true, "Ren'Py #{RENPY_VERSION.join('.')}"] if name == "renpy.version_string"
      return [true, "Second Star to the Right"] if name == "renpy.version_name"
      return [true, Renpy.language] if name == "_preferences.language" || name == "preferences.language"
      return Expr.resolve(name[1..], store) if name.start_with?("_preferences.")
      dot = name.index(".")
      return [false, nil] if dot.nil?
      mod = name[0, dot]
      rest = name[(dot + 1)..]
      case mod
      when "math" then return [true, Math::PI] if rest == "pi"
      when "re" then return [true, RE_FLAGS[rest]] if RE_FLAGS.key?(rest)
      when "_warper" then return [true, PyFunc.new(rest, [], {}, [], name)] unless warper(name).nil?
      when "pygame"
        return [true, PYGAME[rest]] if PYGAME.key?(rest)
        key = key_number(rest)
        return [true, key] unless key.nil?
      when "os"
        return [true, {}] if rest == "environ"
        return [true, "/"] if rest == "sep" || rest == "path.sep"
        return [true, "posix"] if rest == "name"
      when "datetime"
        return [true, PyFunc.new(rest, [], {}, [], name)] if %w[date datetime timedelta].include?(rest)
      when "renpy", "config"
        if mod == "renpy" && HOST_PLATFORM.key?(rest)
          return [true, HOST_PLATFORM[rest]]
        end
        key = mod == "config" ? rest : (rest.start_with?("config.") ? rest[7..] : nil)
        unless key.nil?
          return [true, game_dir] if key == "gamedir" && !@project.nil?
          return [true, @project.dir] if key == "basedir" && !@project.nil?
          return [true, Saves::CONFIG[key]] if Saves::CONFIG.key?(key) && !(PyRef.store || {}).key?("config.#{key}")
          return [true, Expr.lookup("config.#{key}", store)] if mod == "renpy"
        end
      end
      [false, nil]
    end

    # A renpy.* function as a value, one per name so two compare equal.
    def self.function_value(name)
      @functions = {} if @functions.nil?
      @functions[name] = PyFunc.new(name, [], {}, [], name) unless @functions.key?(name)
      @functions[name]
    end

    def self.base_class(name)
      @bases = {} if @bases.nil?
      return @bases[name] if @bases.key?(name)
      ns = {}
      BASES[name].each { |m| ns[m] = PyFunc.new(m, [], {}, [], "<#{name}>.#{m}") }
      @bases[name] = PyClass.new(name, name == TRANSITION_BASE ? [base_class("renpy.Displayable")] : [], ns, nil)
    end

    # The __init__s BASES gives classes that have none in Ren'Py.
    NO_INIT = ["<Action>.__init__", "<BarValue>.__init__", "<InputValue>.__init__"].freeze
    OBJECTS = %w[object python_object renpy.store.object renpy.revertable.RevertableObject renpy.python.RevertableObject].freeze

    def self.object_class
      @object_class = PyClass.new("object", [], {}, nil) if @object_class.nil?
      @object_class
    end

    def self.ignore_event
      @ignore_event = PyClass.new("renpy.IgnoreEvent", [], {}, "Exception") if @ignore_event.nil?
      @ignore_event
    end

    def self.subclass?(v, base)
      v.is_a?(PyInstance) && v.cls.subclass_of?(base_class(base))
    end

    def self.game_dir
      "#{@project.dir}/game"
    end

    # ---- calls

    def self.call(name, args, kwargs, store)
      kw = {}
      kwargs.each { |k, v| kw[k] = v }
      name = ALIASES[name] || name
      return native_call(name, args, kw, store) if name.start_with?("<")
      sound = audio_call(name)
      return run_audio(sound[0], sound[1], args, kw) unless sound.nil?
      return StdLib.call(name, args, kw, store) if StdLib::CALLS.include?(name)
      return widget_call(name, args, kw, store) if WIDGET_CALLS.include?(name)
      unless warper(name).nil?
        Expr.want_args(name, args, 1, 1)
        return ATL.warp(warper(name), Expr.num(args[0]))
      end
      bm = base_method(name)
      return native_call("<#{bm[0]}>.#{bm[1]}", args, kw, store) unless bm.nil?
      mod = name[0, name.index(".") || name.size]
      case mod
      when "re" then re_call(name[3..], args, kw, store)
      when "datetime" then datetime_call(name[9..], args, kw)
      when "os" then os_call(name[3..], args)
      when "shutil" then shutil_call(name[7..], args)
      when "time"
        Expr.want_args(name, args, 0, 0)
        Time.now.to_f
      when "ui" then adjustment(kw)
      when "Solid" then solid(args, kw)
      when "MouseDisplayable"
        # A cursor of the game's own: the system's is used, so it draws nothing.
        Expr.want_args(name, args, 1, 3)
        new_render(0, 0)
      when "Null"
        Expr.want_args(name, args, 0, 2)
        new_render(args[0] || kw["width"] || 0, args[1] || kw["height"] || 0)
      else renpy_call(name, args, kw, store)
      end
    end

    # A base class's default method, or a native value's method (args[0] is
    # the value).
    def self.native_call(name, args, kw, store)
      cls, meth = name[1..].split(">.")
      if BASES.key?(cls)
        return base_displayable(meth, args, kw, store) if cls == "renpy.Displayable"
        case meth
        when "get_sensitive", "focusable", "editable" then return true
        when "get_selected" then return false
        when "visit" then return []
        when "get_text" then return ""
        when "get_style" then return %w[bar vbar]
        when "render" then raise ExprError, "NotImplementedError: #{cls}.render"
        when "__call__" then raise ExprError, "NotImplementedError: #{cls}.__call__"
        end
        return nil
      end
      obj = args[0]
      rest = args[1, args.size - 1]
      case obj.kind
      when :lexer then Lexer.call(obj.data, meth, rest, kw, store)
      when :arguments then Lexer.evaluate(obj, rest[0] || kw["scope"] || store)
      when :re_pattern then pattern_method(obj, meth, rest, kw, store)
      when :re_match then match_method(obj, meth, rest)
      when :date, :datetime, :timedelta then time_method(obj, meth, rest, kw)
      when :render then render_method(obj, meth, rest, kw, store)
      when :canvas then canvas_method(obj, meth, rest, kw)
      when :disp then disp_method(obj, meth, rest, kw, store)
      when :adjustment
        Expr.want_args(meth, rest, 1, 1)
        obj.data["value"] = rest[0]
        nil
      else raise UnsupportedCall, "call to #{meth}() not supported on #{type_name(obj)}"
      end
    end

    def self.type_name(v)
      { re_pattern: "re.Pattern", re_match: "re.Match", date: "datetime.date", datetime: "datetime.datetime",
        timedelta: "datetime.timedelta", render: "renpy.Render", solid: "Solid", canvas: "Canvas", mesh: "Mesh2", disp: "Displayable", event: "pygame.event.Event",
        lexer: "renpy.lexer.Lexer", lexer_state: "LexerState", catch_error: "CatchError", arguments: "ArgumentInfo", adjustment: "ui.adjustment" }[v.kind]
    end

    METHODS = { re_pattern: %w[match search fullmatch sub subn findall finditer split],
                re_match: %w[group groups groupdict start end span],
                date: %w[strftime isoformat weekday isoweekday toordinal replace],
                datetime: %w[strftime isoformat weekday isoweekday toordinal replace date timestamp],
                timedelta: %w[total_seconds],
                lexer: Lexer::METHODS, arguments: %w[evaluate], adjustment: %w[change] }.freeze

    def self.methods_of(kind)
      case kind
      when :render then RENDER_METHODS
      when :canvas then CANVAS_METHODS
      when :disp then DISP_METHODS
      else METHODS[kind] || []
      end
    end

    def self.getattr(v, attr)
      return PyMethod.new(v, PyFunc.new(attr, [], {}, [], "<#{v.kind}>.#{attr}")) if methods_of(v.kind).include?(attr)
      d = v.data
      if v.kind == :disp && d[:type] == "Model" && MODEL_METHODS.include?(attr)
        return PyMethod.new(v, PyFunc.new(attr, [], {}, [], "<disp>.#{attr}"))
      end
      case v.kind
      when :re_pattern
        return d[:src] if attr == "pattern"
        return d[:flags] if attr == "flags"
        return d[:n] if attr == "groups"
      when :re_match
        return d[:md].string if attr == "string"
        return d[:pat] if attr == "re"
        return d[:last] if attr == "lastindex"
      when :date, :datetime
        y, mo, dd = civil(d[:days])
        return { "year" => y, "month" => mo, "day" => dd }[attr] if %w[year month day].include?(attr)
        if v.kind == :datetime
          s = d[:secs]
          return { "hour" => s / 3600, "minute" => s / 60 % 60, "second" => s % 60, "microsecond" => d[:us] }[attr] if %w[hour minute second microsecond].include?(attr)
        end
      when :timedelta
        return d[:days] if attr == "days"
        return d[:secs] if attr == "seconds"
        return d[:us] if attr == "microseconds"
      when :render
        return d[:w] if attr == "width"
        return d[:h] if attr == "height"
        return d[:clip] == true if attr == "xclipping" || attr == "yclipping"
        return d[:alpha].nil? ? 1.0 : d[:alpha] / 255.0 if attr == "alpha"
      when :disp
        return d[:child] if attr == "child"
        return d[:delay] if attr == "delay" && d.key?(:delay)
        return d[:props][attr] if d[:props].key?(attr)
        return d[:text] if attr == "text" && d[:type] == "Text"
        return { "zoom" => 1.0, "xzoom" => 1.0, "yzoom" => 1.0, "alpha" => 1.0 }[attr] if TRANSFORM_PROPS.include?(attr) || PLACE_PROPS.include?(attr)
      when :event, :adjustment
        return d[attr] if d.key?(attr)
      when :solid
        return d[:color] if attr == "color"
      when :lexer
        v = Lexer.attribute(d, attr)
        return v unless v.nil?
      end
      raise ExprError, "AttributeError: '#{type_name(v)}' object has no attribute '#{attr}'"
    end

    def self.setattr(v, attr, x)
      d = v.data
      if v.kind == :disp
        if attr == "child"
          d[:child] = x.nil? ? nil : to_displayable(x)
        else
          d[:props][attr] = x
        end
        return
      elsif v.kind == :render
        case attr
        when "width" then d[:w] = Expr.num(x)
        when "height" then d[:h] = Expr.num(x)
        when "alpha" then d[:alpha] = (alpha_of(x) * 255).round
        when "xclipping", "yclipping" then d[:clip] = Expr.truthy?(x)
        when "mesh"
          # A shader gets the Render as one flat picture either way.
          ok = x == true || x == false || x.nil?
          d[:mesh] = x.is_a?(PyNative) && x.kind == :mesh ? x.data : nil
          note_once("Render.mesh: #{Expr.type_name(x)} is no mesh; not applied") unless ok || !d[:mesh].nil?
        else note_once("Render.#{attr}: not applied")
        end
        return
      end
      raise ExprError, "AttributeError: '#{type_name(v)}' object attribute '#{attr}' is read-only" unless v.kind == :adjustment
      v.data[attr] = x
    end

    # A displayable's class for the log.
    def self.native_name(v)
      return v.cls.name if v.is_a?(PyInstance)
      v.kind == :disp ? v.data[:type] : type_name(v)
    end

    def self.native_repr(v)
      d = v.data
      case v.kind
      when :atl then "<ATLTransform #{d[:name]}>"
      when :matrix then "Matrix(#{Expr.repr(d[:m])})"
      when :re_pattern then "re.compile(#{Expr.repr(d[:src])})"
      when :re_match then "<re.Match object; span=(#{d[:md].begin(0)}, #{d[:md].end(0)}), match=#{Expr.repr(d[:md][0])}>"
      when :date then "datetime.date(#{civil(d[:days]).join(', ')})"
      when :datetime
        y, mo, dd = civil(d[:days])
        parts = [y, mo, dd, d[:secs] / 3600, d[:secs] / 60 % 60]
        parts.push(d[:secs] % 60) if d[:secs] % 60 != 0 || d[:us] != 0
        parts.push(d[:us]) if d[:us] != 0
        "datetime.datetime(#{parts.join(', ')})"
      when :timedelta then "datetime.timedelta(days=#{d[:days]}, seconds=#{d[:secs]}, microseconds=#{d[:us]})"
      when :solid then "Solid(#{Expr.repr(d[:color])})"
      when :render then "<renpy.Render #{d[:w]}x#{d[:h]}>"
      when :disp then d[:src].nil? ? "<#{d[:type]} object>" : d[:src]
      else "<#{type_name(v)} object>"
      end
    end

    # str(): dates and times show as Python's do.
    def self.native_str(v)
      case v.kind
      when :date then isoformat(v, "T")
      when :datetime then isoformat(v, " ")
      when :timedelta
        d = v.data
        s = "#{d[:secs] / 3600}:#{pad2(d[:secs] / 60 % 60)}:#{pad2(d[:secs] % 60)}"
        s += ".#{d[:us].to_s.rjust(6, '0')}" if d[:us] != 0
        d[:days] == 0 ? s : "#{d[:days]} day#{d[:days].abs == 1 ? '' : 's'}, #{s}"
      else native_repr(v)
      end
    end

    # ---- re

    def self.re_call(fn, args, kw, store)
      if fn == "escape"
        Expr.want_args("re.escape", args, 1, 1)
        out = ""
        Expr.to_str(args[0]).each_char { |c| out += RE_SPECIAL.include?(c) ? "\\#{c}" : c }
        return out
      end
      at = { "compile" => 1, "match" => 2, "search" => 2, "fullmatch" => 2, "findall" => 2, "finditer" => 2,
             "split" => 3, "sub" => 4, "subn" => 4 }[fn]
      Expr.want_args("re.#{fn}", args, 1, at + 1)
      flags = args.size > at ? args[at] : (kw["flags"] || 0)
      pat = compile(args[0], flags)
      return pat if fn == "compile"
      rest = args[1, at - 1]
      kw2 = {}
      kw2["count"] = kw["count"] if kw.key?("count")
      kw2["maxsplit"] = kw["maxsplit"] if kw.key?("maxsplit")
      pattern_method(pat, fn, rest, kw2, store)
    end

    def self.compile(src, flags)
      return src if src.is_a?(PyNative) && src.kind == :re_pattern
      raise ExprError, "TypeError: first argument must be string or compiled pattern" unless src.is_a?(String)
      flags = Expr.int_arg(flags)
      @re_cache = {} if @re_cache.nil?
      key = "#{flags}:#{src}"
      return @re_cache[key] if @re_cache.key?(key)
      ruby, names, n, flags = re_translate(src, flags)
      opts = (flags & 2 != 0 ? 1 : 0) | (flags & 64 != 0 ? 2 : 0) | (flags & 16 != 0 ? 4 : 0)
      begin
        rx = { search: Regexp.new(ruby, opts), match: Regexp.new("\\G(?:#{ruby})", opts),
               fullmatch: Regexp.new("\\G(?:#{ruby})\\z", opts) }
      rescue StandardError => e
        # RegexpError under CRuby; mruby-onig-regexp raises its own class.
        raise ExprError, "re.error: #{e.message}"
      end
      @re_cache[key] = PyNative.new(:re_pattern, { src: src, flags: flags, rx: rx, names: names, n: n })
    end

    # [Ruby source, group name => number, group count, flags] of a Python
    # pattern. Named groups become plain ones (Onigmo stops numbering the
    # unnamed groups once a pattern has a named one; Python does not).
    def self.re_translate(src, flags)
      lead = src.match(/\A\(\?([aiLmsux]+)\)/)
      unless lead.nil?
        lead[1].each_char { |c| flags |= { "i" => 2, "m" => 8, "s" => 16, "x" => 64, "a" => 256, "u" => 32, "L" => 0 }[c] }
        src = src[lead[0].size..]
      end
      multi = flags & 8 != 0
      out = ""
      names = {}
      n = 0
      i = 0
      cls = nil
      while i < src.size
        c = src[i]
        if c == "\\"
          nx = src[i + 1] || ""
          if cls.nil? && nx == "Z"
            out += "\\z"
          elsif cls.nil? && nx.match?(/\A[1-9]\z/)
            j = i + 2
            j += 1 if (src[j] || "").match?(/\A\d\z/)
            out += "\\k<#{src[(i + 1)...j]}>"
            i = j
            next
          else
            out += c + nx
          end
          i += 2
          next
        end
        if !cls.nil?
          out += c
          cls = nil if c == "]" && i > cls
        elsif c == "["
          out += c
          cls = i + 1
          cls += 1 if src[i + 1] == "^"
          # A ] right after [ or [^ is a literal.
          if src[cls] == "]"
            out += src[(i + 1)..cls]
            i = cls
            cls += 1
          end
        elsif c == "("
          if src[i + 1] != "?"
            n += 1
            out += c
          elsif (m = src[i..].match(/\A\(\?P?<([A-Za-z_]\w*)>/))
            n += 1
            names[m[1]] = n
            out += "("
            i += m[0].size
            next
          elsif (m = src[i..].match(/\A\(\?P=([A-Za-z_]\w*)\)/))
            raise ExprError, "re.error: unknown group name '#{m[1]}'" unless names.key?(m[1])
            out += "\\k<#{names[m[1]]}>"
            i += m[0].size
            next
          elsif (m = src[i..].match(/\A\(\?([aiLmsux]+)(-[imsx]+)?:/))
            on = m[1].delete("aLmu").tr("s", "m")
            off = m[2].nil? ? "" : m[2].delete("m").tr("s", "m")
            out += "(?#{on}#{off == '-' ? '' : off}:"
            i += m[0].size
            next
          else
            out += c
          end
        elsif c == "^"
          out += multi ? "^" : "\\A"
        elsif c == "$"
          out += multi ? "$" : "(?=\\n?\\z)"
        else
          out += c
        end
        i += 1
      end
      [out, names, n, flags]
    end

    def self.re_match(pat, md)
      last = nil
      k = pat.data[:n]
      while k > 0
        unless md[k].nil?
          last = k
          break
        end
        k -= 1
      end
      PyNative.new(:re_match, { md: md, pat: pat, last: last })
    end

    # Matches from pos on: [MatchData or nil].
    def self.re_scan(pat, s)
      out = []
      pos = 0
      rx = pat.data[:rx][:search]
      while pos <= s.size
        md = rx.match(s, pos)
        break if md.nil?
        out.push(md)
        b = md.begin(0)
        e = md.end(0)
        pos = e == b ? e + 1 : e
      end
      out
    end

    def self.pattern_method(pat, meth, args, kw, store)
      s = args[0]
      raise ExprError, "TypeError: expected string, got #{Expr.type_name(s)}" if meth != "sub" && meth != "subn" && !s.is_a?(String)
      case meth
      when "match", "search", "fullmatch"
        Expr.want_args(meth, args, 1, 1)
        md = pat.data[:rx][meth.to_sym].match(s, 0)
        md.nil? ? nil : re_match(pat, md)
      when "findall"
        Expr.want_args(meth, args, 1, 1)
        n = pat.data[:n]
        re_scan(pat, s).map do |md|
          if n == 0 then md[0]
          elsif n == 1 then md[1] || ""
          else (1..n).map { |g| md[g] || "" }
          end
        end
      when "finditer"
        Expr.want_args(meth, args, 1, 1)
        re_scan(pat, s).map { |md| re_match(pat, md) }
      when "split"
        Expr.want_args(meth, args, 1, 2)
        max = Expr.int_arg(args.size > 1 ? args[1] : (kw["maxsplit"] || 0))
        out = []
        pos = 0
        re_scan(pat, s).each do |md|
          break if max > 0 && out.size / (pat.data[:n] + 1) >= max
          out.push(s[pos...md.begin(0)])
          (1..pat.data[:n]).each { |g| out.push(md[g]) }
          pos = md.end(0)
        end
        out.push(s[pos..] || "")
        out
      else
        Expr.want_args(meth, args, 2, 3)
        repl = args[0]
        s = args[1]
        raise ExprError, "TypeError: expected string, got #{Expr.type_name(s)}" unless s.is_a?(String)
        count = Expr.int_arg(args.size > 2 ? args[2] : (kw["count"] || 0))
        out = ""
        pos = 0
        n = 0
        re_scan(pat, s).each do |md|
          break if count > 0 && n >= count
          r = if repl.is_a?(String)
                re_expand(repl, md, pat)
              else
                Expr.to_str(Python.call_value(repl, [re_match(pat, md)], [], store))
              end
          out += s[pos...md.begin(0)] + r
          pos = md.end(0)
          n += 1
        end
        out += s[pos..] || ""
        meth == "subn" ? [out, n] : out
      end
    end

    # A sub() template: \1, \g<1>, \g<name> and the string escapes.
    def self.re_expand(tpl, md, pat)
      out = ""
      i = 0
      while i < tpl.size
        c = tpl[i]
        if c != "\\" || i + 1 >= tpl.size
          out += c
          i += 1
          next
        end
        nx = tpl[i + 1]
        if nx.match?(/\A\d\z/)
          j = i + 2
          j += 1 if (tpl[j] || "").match?(/\A\d\z/)
          out += md[tpl[(i + 1)...j].to_i] || ""
          i = j
          next
        elsif nx == "g" && (m = tpl[i..].match(/\A\\g<(\w+)>/))
          g = m[1].match?(/\A\d+\z/) ? m[1].to_i : pat.data[:names][m[1]]
          raise ExprError, "IndexError: unknown group name '#{m[1]}'" if g.nil?
          out += md[g] || ""
          i += m[0].size
          next
        end
        esc = { "n" => "\n", "t" => "\t", "r" => "\r", "\\" => "\\", "a" => "\a", "f" => "\f", "v" => "\v" }[nx]
        out += esc.nil? ? c + nx : esc
        i += 2
      end
      out
    end

    def self.group_index(m, g)
      d = m.data
      k = if g.is_a?(String)
            d[:pat].data[:names][g]
          else
            g.is_a?(Integer) && g >= 0 && g <= d[:pat].data[:n] ? g : nil
          end
      raise ExprError, "IndexError: no such group" if k.nil?
      k
    end

    def self.match_method(m, meth, args)
      md = m.data[:md]
      case meth
      when "group"
        return md[0] if args.empty?
        return md[group_index(m, args[0])] if args.size == 1
        args.map { |g| md[group_index(m, g)] }
      when "groups"
        Expr.want_args(meth, args, 0, 1)
        (1..m.data[:pat].data[:n]).map { |g| md[g].nil? ? args[0] : md[g] }
      when "groupdict"
        Expr.want_args(meth, args, 0, 1)
        h = {}
        m.data[:pat].data[:names].each { |k, g| h[k] = md[g].nil? ? args[0] : md[g] }
        h
      else
        Expr.want_args(meth, args, 0, 1)
        g = group_index(m, args.empty? ? 0 : args[0])
        b = md[g].nil? ? -1 : md.begin(g)
        e = md[g].nil? ? -1 : md.end(g)
        { "start" => b, "end" => e, "span" => [b, e] }[meth]
      end
    end

    # ---- datetime

    # Days since 1970-01-01 of a proleptic Gregorian date, and back
    # (Howard Hinnant's civil algorithms; every value fits 32 bits).
    def self.days_of(y, m, d)
      y -= 1 if m <= 2
      era = (y >= 0 ? y : y - 399) / 400
      yoe = y - era * 400
      doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
      doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
      era * 146_097 + doe - 719_468
    end

    def self.civil(z)
      z += 719_468
      era = (z >= 0 ? z : z - 146_096) / 146_097
      doe = z - era * 146_097
      yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
      doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
      mp = (5 * doy + 2) / 153
      d = doy - (153 * mp + 2) / 5 + 1
      m = mp < 10 ? mp + 3 : mp - 9
      [yoe + era * 400 + (m <= 2 ? 1 : 0), m, d]
    end

    def self.make_date(y, m, d)
      [y, m, d].each { |v| raise ExprError, "TypeError: an integer is required (got #{Expr.type_name(v)})" unless v.is_a?(Integer) }
      raise ExprError, "ValueError: month must be in 1..12" unless m >= 1 && m <= 12
      raise ExprError, "ValueError: year #{y} is out of range" unless y >= 1 && y <= 9999
      days = days_of(y, m, d)
      raise ExprError, "ValueError: day is out of range for month" unless d >= 1 && civil(days) == [y, m, d]
      days
    end

    def self.make_datetime(days, secs, us)
      PyNative.new(:datetime, { days: days + secs / 86_400, secs: secs % 86_400, us: us })
    end

    # days, seconds and microseconds, normalized as Python's timedelta.
    def self.make_delta(days, secs, us)
      us = us.round
      secs += us / 1_000_000
      us %= 1_000_000
      days += secs / 86_400
      PyNative.new(:timedelta, { days: days, secs: secs % 86_400, us: us })
    end

    def self.datetime_call(fn, args, kw)
      case fn
      when "date"
        Expr.want_args("datetime.date", args, 0, 3)
        y, m, d = date_args(args, kw, %w[year month day])
        PyNative.new(:date, { days: make_date(y, m, d) })
      when "datetime"
        Expr.want_args("datetime.datetime", args, 0, 7)
        y, m, d, h, mi, s, us = date_args(args, kw, %w[year month day hour minute second microsecond])
        h ||= 0
        mi ||= 0
        s ||= 0
        us ||= 0
        raise ExprError, "ValueError: time out of range" unless h >= 0 && h < 24 && mi >= 0 && mi < 60 && s >= 0 && s < 60 && us >= 0 && us < 1_000_000
        make_datetime(make_date(y, m, d), h * 3600 + mi * 60 + s, us)
      when "timedelta"
        Expr.want_args("datetime.timedelta", args, 0, 7)
        v = date_args(args, kw, %w[days seconds microseconds milliseconds minutes hours weeks]).map { |x| x.nil? ? 0 : Expr.num(x) }
        days = v[0] + v[6] * 7
        secs = v[1] + v[4] * 60 + v[5] * 3600
        us = v[2] + v[3] * 1000
        whole = days.floor
        secs += (days - whole) * 86_400
        days = whole
        whole = secs.floor
        us += (secs - whole) * 1_000_000
        make_delta(days, whole, us)
      else
        Expr.want_args("datetime.#{fn}", args, 0, 0)
        t = local_time(Time.now)
        fn == "date.today" ? PyNative.new(:date, { days: t.data[:days] }) : t
      end
    end

    # The datetime of a Time or of seconds since the epoch.
    def self.local_time(t)
      t = Time.at(t) if t.is_a?(Numeric)
      make_datetime(days_of(t.year, t.month, t.day), t.hour * 3600 + t.min * 60 + t.sec, t.usec)
    end

    def self.date_args(args, kw, names)
      out = []
      names.each_with_index { |n, i| out.push(i < args.size ? args[i] : kw[n]) }
      out
    end

    def self.pad2(v)
      v.to_s.rjust(2, "0")
    end

    def self.isoformat(v, sep)
      d = v.data
      y, m, dd = civil(d[:days])
      s = "#{y.to_s.rjust(4, '0')}-#{pad2(m)}-#{pad2(dd)}"
      return s if v.kind == :date
      s += "#{sep}#{pad2(d[:secs] / 3600)}:#{pad2(d[:secs] / 60 % 60)}:#{pad2(d[:secs] % 60)}"
      d[:us] == 0 ? s : "#{s}.#{d[:us].to_s.rjust(6, '0')}"
    end

    def self.time_method(v, meth, args, kw)
      d = v.data
      case meth
      when "total_seconds" then d[:days] * 86_400.0 + d[:secs] + d[:us] / 1_000_000.0
      when "weekday" then (d[:days] + 3) % 7
      when "isoweekday" then (d[:days] + 3) % 7 + 1
      when "toordinal" then d[:days] + 719_163
      when "isoformat"
        Expr.want_args(meth, args, 0, 1)
        isoformat(v, args.empty? ? (kw["sep"] || "T") : args[0])
      when "strftime"
        Expr.want_args(meth, args, 1, 1)
        strftime(v, Expr.to_str(args[0]))
      when "date" then PyNative.new(:date, { days: d[:days] })
      when "timestamp"
        raise UnsupportedCall, "call to datetime.timestamp() not supported (no time zone)"
      else
        y, m, dd = civil(d[:days])
        y = kw["year"] if kw.key?("year")
        m = kw["month"] if kw.key?("month")
        dd = kw["day"] if kw.key?("day")
        days = make_date(y, m, dd)
        return PyNative.new(:date, { days: days }) if v.kind == :date
        hms = [d[:secs] / 3600, d[:secs] / 60 % 60, d[:secs] % 60]
        %w[hour minute second].each_with_index { |k, i| hms[i] = Expr.int_arg(kw[k]) if kw.key?(k) }
        make_datetime(days, hms[0] * 3600 + hms[1] * 60 + hms[2], kw.key?("microsecond") ? Expr.int_arg(kw["microsecond"]) : d[:us])
      end
    end

    # The codes games format dates with, in the C locale.
    def self.strftime(v, fmt)
      d = v.data
      y, m, dd = civil(d[:days])
      secs = v.kind == :datetime ? d[:secs] : 0
      h = secs / 3600
      wd = (d[:days] + 3) % 7
      out = ""
      i = 0
      while i < fmt.size
        c = fmt[i]
        if c != "%" || i + 1 >= fmt.size
          out += c
          i += 1
          next
        end
        code = fmt[i + 1]
        out += case code
               when "Y" then y.to_s
               when "y" then pad2(y % 100)
               when "m" then pad2(m)
               when "d" then pad2(dd)
               when "e" then dd.to_s.rjust(2, " ")
               when "H" then pad2(h)
               when "I" then pad2(h % 12 == 0 ? 12 : h % 12)
               when "M" then pad2(secs / 60 % 60)
               when "S" then pad2(secs % 60)
               when "f" then (v.kind == :datetime ? d[:us] : 0).to_s.rjust(6, "0")
               when "p" then h < 12 ? "AM" : "PM"
               when "A" then DAY_NAMES[wd]
               when "a" then DAY_NAMES[wd][0, 3]
               when "B" then MONTH_NAMES[m - 1]
               when "b", "h" then MONTH_NAMES[m - 1][0, 3]
               when "j" then (d[:days] - days_of(y, 1, 1) + 1).to_s.rjust(3, "0")
               when "w" then ((wd + 1) % 7).to_s
               when "x" then strftime(v, "%m/%d/%y")
               when "X" then strftime(v, "%H:%M:%S")
               when "c" then strftime(v, "%a %b %e %H:%M:%S %Y")
               when "%" then "%"
               else
                 $stderr.puts "[RENPY-PY] strftime %#{code}: not supported; kept as written"
                 "%#{code}"
               end
        i += 2
      end
      out
    end

    # [days, seconds, microseconds] ordering key of a date or time value.
    def self.time_key(v)
      return nil unless %i[date datetime timedelta].include?(v.kind)
      [v.data[:days], v.data[:secs] || 0, v.data[:us] || 0]
    end

    def self.native_cmp(a, b)
      ka = time_key(a)
      kb = time_key(b)
      return (a.equal?(b) ? 0 : nil) if ka.nil? || kb.nil?
      return nil unless a.kind == b.kind
      ka <=> kb
    end

    def self.binop(op, a, b)
      placing = op == "*" ? Stage.times(a, b) : nil
      return placing unless placing.nil?
      if op == "*" && a.is_a?(PyNative) && b.is_a?(PyNative) && a.kind == :matrix && b.kind == :matrix
        return PyNative.new(:matrix, { m: ColorMatrix.mul(a.data[:m], b.data[:m]) })
      end
      if a.is_a?(PyNative) && b.is_a?(PyNative) && b.kind == :timedelta && (op == "+" || op == "-")
        bd = b.data
        sign = op == "+" ? 1 : -1
        case a.kind
        when :date then return PyNative.new(:date, { days: a.data[:days] + sign * bd[:days] })
        when :datetime
          ad = a.data
          us = ad[:us] + sign * bd[:us]
          secs = ad[:secs] + sign * bd[:secs] + us / 1_000_000
          return make_datetime(ad[:days] + sign * bd[:days], secs, us % 1_000_000)
        when :timedelta
          ad = a.data
          return make_delta(ad[:days] + sign * bd[:days], ad[:secs] + sign * bd[:secs], ad[:us] + sign * bd[:us])
        end
      end
      if op == "+" && b.is_a?(PyNative) && a.is_a?(PyNative) && a.kind == :timedelta && b.kind != :timedelta
        return binop("+", b, a)
      end
      if op == "-" && a.is_a?(PyNative) && b.is_a?(PyNative) && a.kind == b.kind && (a.kind == :date || a.kind == :datetime)
        ad = a.data
        bd = b.data
        return make_delta(ad[:days] - bd[:days], (ad[:secs] || 0) - (bd[:secs] || 0), (ad[:us] || 0) - (bd[:us] || 0))
      end
      if op == "*" && a.is_a?(PyNative) && a.kind == :timedelta && b.is_a?(Integer)
        ad = a.data
        return make_delta(ad[:days] * b, ad[:secs] * b, ad[:us] * b)
      end
      return binop(op, b, a) if op == "*" && a.is_a?(Integer) && b.is_a?(PyNative)
      raise ExprError, "TypeError: unsupported operand type(s) for #{op}: '#{Expr.type_name(a)}' and '#{Expr.type_name(b)}'"
    end

    # ---- os

    def self.os_call(fn, args)
      if fn == "getenv"
        Expr.want_args("os.getenv", args, 1, 2)
        return args[1]
      end
      if fn == "path.join"
        out = ""
        args.each do |a|
          a = Expr.to_str(a)
          out = if a.start_with?("/") || out.empty? then a
                elsif out.end_with?("/") then out + a
                else "#{out}/#{a}"
                end
        end
        return out
      end
      Expr.want_args("os.#{fn}", args, 1, 1)
      p = args[0]
      raise ExprError, "TypeError: expected str, not #{Expr.type_name(p)}" unless p.is_a?(String)
      slash = p.rindex("/")
      head = slash.nil? ? "" : p[0...slash]
      head = "/" if head.empty? && !slash.nil?
      tail = slash.nil? ? p : p[(slash + 1)..]
      case fn
      when "path.basename" then tail
      when "path.dirname" then head
      when "path.split" then [head, tail]
      when "path.splitext"
        dot = tail.rindex(".")
        dot.nil? || tail[0, dot].delete(".").empty? ? [p, ""] : [p[0, p.size - tail.size + dot], tail[dot..]]
      when "path.normpath" then normpath(p)
      else game_file?(p, fn)
      end
    end

    def self.normpath(p)
      parts = []
      p.split("/").each do |s|
        next if s.empty? || s == "."
        if s == ".." && !parts.empty? && parts[-1] != ".."
          parts.pop
        else
          parts.push(s)
        end
      end
      out = (p.start_with?("/") ? "/" : "") + parts.join("/")
      out.empty? ? "." : out
    end

    # shutil's copies and moves, of the game's files to its own directory.
    def self.shutil_call(fn, args)
      Expr.want_args("shutil.#{fn}", args, 2, 2)
      from, to = args.map { |p| own_path(p, fn) }
      data = File.file?(from) ? File.open(from, "rb") { |f| f.read } : nil
      if data.nil? && fn != "move" && from.start_with?("#{game_dir}/")
        data = StdLib.file_data(@project, from[(game_dir.size + 1)..])
      end
      raise ExprError, "FileNotFoundError: #{args[0]}: no such game file" if data.nil?
      if File.directory?(to)
        raise ExprError, "IsADirectoryError: #{args[1]}" if fn == "copyfile"
        to = "#{to}/#{from.split('/')[-1]}"
      end
      raise ExprError, "OSError: #{args[0]} and #{args[1]} are the same file" if from == to && fn != "move"
      return args[1] if from == to
      begin
        File.open(to, "wb") { |f| f.write(data) }
        File.delete(from) if fn == "move"
      # StandardError: this mruby build defines no SystemCallError (CI).
      rescue StandardError => e
        raise ExprError, "OSError: shutil.#{fn} to #{args[1]}: #{e.message}"
      end
      $stderr.puts "[RENPY-PY] shutil.#{fn}: #{from} -> #{to}"
      to
    end

    # p under the base directory; any other path is refused.
    def self.own_path(p, fn)
      raise ExprError, "TypeError: expected str, not #{Expr.type_name(p)}" unless p.is_a?(String)
      raise UnsupportedCall, "shutil.#{fn}(#{Expr.repr(p)}): no game loaded" if @project.nil?
      base = normpath(@project.dir)
      full = normpath(p)
      full = normpath("#{base}/#{full}") unless full.start_with?("/") || full.start_with?("#{base}/")
      return full if full.start_with?("#{base}/")
      raise UnsupportedCall, "shutil.#{fn}(#{Expr.repr(p)}): outside the game's directory"
    end

    # exists/isfile/isdir: a path under the base directory, on disk or in an
    # archive; any other path is refused, logged.
    def self.game_file?(p, fn)
      if @project.nil?
        $stderr.puts "[RENPY-PY] os.#{fn}(#{Expr.repr(p)}): no game loaded; False"
        return false
      end
      base = @project.dir
      rel = if p.start_with?("#{base}/") then p[(base.size + 1)..]
            elsif !p.start_with?("/") then p
            end
      if rel.nil?
        $stderr.puts "[RENPY-PY] os.#{fn}(#{Expr.repr(p)}): outside the game; False"
        return false
      end
      rel = normpath(rel)
      full = "#{base}/#{rel}"
      return true if fn != "path.isfile" && File.directory?(full)
      return true if fn != "path.isdir" && File.exist?(full) && !File.directory?(full)
      # Archive members are named from the base or the game directory.
      names = rel.start_with?("game/") ? [rel, rel[5..]] : [rel]
      @project.archives.each_value do |a|
        names.each do |n|
          return true if fn != "path.isdir" && a.exist?(n)
          return true if fn != "path.isfile" && a.entries.keys.any? { |k| k.start_with?("#{n}/") }
        end
      end
      false
    end

    # renpy.list_files(): loose game/ files plus archive members, game-relative.
    # The walk mirrors Project.each_script; saves/cache are runtime dirs, not content.
    def self.each_game_file(game, prefix = "", &block)
      Dir.foreach("#{game}/#{prefix}") do |e|
        next if e.start_with?(".")
        rel = prefix + e
        path = "#{game}/#{rel}"
        if File.directory?(path)
          next if rel == "saves" || rel == "cache"
          next if File::ALT_SEPARATOR.nil? && File.symlink?(path)
          each_game_file(game, rel + "/", &block)
        else
          block.call(rel)
        end
      end
    end

    def self.list_game_files
      @project.nil? ? [] : game_files(@project)
    end

    def self.game_files(project)
      game = "#{project.dir}/game"
      out = []
      each_game_file(game) { |rel| out << rel }
      project.archives.each_value do |a|
        a.entries.each_key do |m|
          n = m.sub(%r{\Agame/}, "")
          out << n unless out.include?(n)
        end
      end
      out.uniq.sort
    end

    # ---- Ren'Py displayables and values

    def self.renpy_call(name, args, kw, store)
      case name
      when "renpy.register_statement"
        registry = store["__renpy_statements"]
        Renpy.register_statement(args, kw, registry) unless registry.nil?
        nil
      when "renpy.register_shader"
        if args[0].is_a?(String)
          Renpy::Shader.register(args[0], kw)
        else
          $stderr.puts "[RENPY-SHADER] register_shader: the name is not a string; left out"
        end
        nil
      when "renpy.IgnoreEvent" then Python.instantiate(ignore_event, args, [], store)
      when "renpy.Render"
        Expr.want_args(name, args, 2, 2)
        PyNative.new(:render, { w: Expr.num(args[0]), h: Expr.num(args[1]), blits: [], fill: nil, image: nil })
      when "renpy.render"
        Expr.want_args(name, args, 3, 5)
        render(args[0], args[1], args[2], args.size > 3 ? args[3] : 0.0, store, args[4])
      when "renpy.error"
        raise ExprError, args[0].to_s
      when "renpy.python.py_eval"
        Expr.want_args(name, args, 1, 2)
        Expr.evaluate(Expr.new(args[0].strip).parse, store)
      when "renpy.seen_label"
        Expr.want_args(name, args, 1, 1)
        return false if @project.nil?
        @seen_labels ||= Renpy.load_seen(@project.dir)
        @seen_labels.key?(@project.labels[args[0]])
      when "renpy.version"
        Expr.want_args(name, args, 0, 1)
        args[0] ? RENPY_VERSION : RENPY_VERSION.join(".")
      when "renpy.list_files"
        Expr.want_args(name, args, 0, 1)
        list_game_files
      when "achievement.has"
        Expr.want_args(name, args, 1, 1)
        false
      when "achievement.sync"
        Expr.want_args(name, args, 0, 0)
        nil
      when "renpy.curry"
        # Legacy lazy currying; the returned PyCurry binds on the first call
        # and invokes fn on the second, matching SDK Partial(Partial, fn).
        Expr.want_args(name, args, 1, 1)
        PyCurry.new(args[0])
      when "renpy.redraw"
        Expr.want_args(name, args, 1, 2)
        note_redraw(args[0], Expr.num(args[1] || kw["when"] || 0))
      when "renpy.timeout"
        Expr.want_args(name, args, 1, 1)
        note_timeout(Expr.num(args[0]))
      else
        @restart = true
        nil
      end
    end

    def self.solid(args, kw)
      Expr.want_args("Solid", args, 1, 1)
      w = kw["xsize"]
      h = kw["ysize"]
      w, h = kw["xysize"] if kw["xysize"].is_a?(Array)
      kw.each_key { |k| $stderr.puts "[RENPY-PY] Solid #{k}=: not applied" unless %w[xsize ysize xysize].include?(k) }
      PyNative.new(:solid, { color: Expr.to_str(args[0]), w: w, h: h })
    end

    def self.adjustment(kw)
      d = { "range" => 1, "value" => 0, "step" => nil, "page" => nil, "changed" => nil }
      kw.each do |k, v|
        raise ExprError, "ui.adjustment() got an unexpected keyword argument '#{k}'" unless d.key?(k) || k == "adjustable"
        d[k] = v
      end
      PyNative.new(:adjustment, d)
    end

    # A Python call from a screen (an action, a displayable's render or
    # event): no block waits there, so it runs under a task whose hook only
    # serves calls that return at once. [ok, value]; renpy.IgnoreEvent is ok
    # with :ignore; a failure is logged.
    def self.screen_call(fn, args, store, what, kwargs = [])
      in_screen(store, what) { Python.call_value(fn, args, kwargs, store) }
    end

    # The block's Python under screen_call's task.
    def self.in_screen(store, what)
      task = PyTask.new([], store, lambda { |text, scope| screen_hook(text, scope) })
      outer = Python.state
      Python.restore_state([nil, nil, nil, nil, task])
      begin
        [true, yield]
      rescue PyException => e
        return [true, :ignore] if e.names.include?("renpy.IgnoreEvent")
        $stderr.puts "[RENPY-PY] #{what}: #{e.message}"
        [false, nil]
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY-PY] #{what}: #{e.message}"
        [false, nil]
      ensure
        Python.restore_state(outer)
      end
    end

    # What screen-side Python may call of the running game: a jump or a call
    # ends the interaction; nothing else can wait there.
    def self.screen_hook(text, scope)
      m = text.match(/\Arenpy\.(jump|call|pause|say|call_screen|display_menu)\((.*)\)\z/m)
      return @hook.nil? ? nil : @hook.call(text, scope) if m.nil?
      lambda do
        raise UnsupportedCall, "renpy.#{m[1]}() cannot wait in a screen's action" unless m[1] == "jump" || m[1] == "call"
        pos, kw = Renpy.call_values(m[2], scope)
        raise ScreenLeave.new(m[1].to_sym, [pos.shift, pos, kw])
      end
    end

    # The Action object an action source names: `MyAction(args)` with
    # MyAction a class with __call__, or a name holding a callable object.
    def self.action_object(name, args, scope)
      found, f = Expr.resolve(name, scope)
      found, f = [true, StdLib.value(name)] if !found && StdLib.key?(name) && !StdLib::NATIVE.include?(name)
      return nil unless found
      if !args.nil? && (f.is_a?(PyFunc) || f.is_a?(PyMethod))
        # A function that makes the action (CycleVariable, a game's own).
        ok, obj = in_screen(scope, name) { Expr.value("#{name}(#{args.join(', ')})", scope) }
        return ok ? held_action(obj, scope) : nil
      end
      if args.nil?
        return held_action(f, scope)
      end
      return nil unless f.is_a?(PyClass) && f.find("__call__")[0]
      obj = Expr.value("#{name}(#{args.join(', ')})", scope)
      obj.is_a?(PyInstance) ? obj : nil
    end

    # A value as one action: a callable object, or a list of them.
    def self.held_action(v, scope)
      return Python.instantiate(StdLib.value("ActionList"), [v], [], scope) if v.is_a?(Array) && !v.empty?
      v.is_a?(PyInstance) && Python.callable?(v) ? v : nil
    end

    def self.action_objects(src, scope)
      out = []
      Renpy.screen_actions(src).each do |name, args|
        obj = action_object(name, args, scope)
        return nil if obj.nil?
        out.push(obj)
        note_periodic(obj) unless @periodics.nil?
      end
      out
    end

    def self.note_periodic(obj)
      held = obj.cls.name == "ActionList" ? Python.getattr(obj, "action") : [obj]
      held.each { |o| @periodics.push(o) if own_method?(o, "periodic") && @periodics.none? { |p| Python.getattr(p, "__dict__") == Python.getattr(o, "__dict__") } }
    end

    # The tooltip a button's actions give when it has none itself.
    def self.action_tooltip(src, scope)
      return nil if src.nil?
      objs = action_objects(src, scope) || []
      objs = objs.flat_map { |o| o.cls.name == "ActionList" ? Python.getattr(o, "action") : [o] }
      objs.each do |o|
        next unless own_method?(o, "get_tooltip")
        ok, v = screen_call(Python.getattr(o, "get_tooltip"), [], scope, "#{o.cls.name}.get_tooltip")
        return v if ok && !v.nil?
      end
      nil
    end

    def self.ask(obj, meth, scope)
      ok, v = screen_call(Python.getattr(obj, meth), [], scope, "#{obj.cls.name}.#{meth}")
      ok ? Expr.truthy?(v) : nil
    end

    # A button whose actions are all Python objects can run when each one's
    # get_sensitive() says so.
    def self.action_live?(src, scope)
      objs = scope.nil? ? nil : action_objects(src, scope)
      !objs.nil? && !objs.empty? && objs.all? { |o| ask(o, "get_sensitive", scope) }
    end

    def self.action_selected?(src, scope)
      objs = scope.nil? ? nil : action_objects(src, scope)
      !objs.nil? && !objs.empty? && objs.all? { |o| ask(o, "get_selected", scope) }
    end

    # Runs one action if it is a Python object: nil when it is not, else as
    # run_objects.
    def self.run_action(name, args, scope)
      obj = action_object(name, args, scope)
      obj.nil? ? nil : run_objects(obj, scope)
    end

    # Runs an action object or a list of them: [:done], [:return, value] (a
    # result ends the interaction) or [kind, value] of a ScreenLeave.
    def self.run_objects(action, scope)
      ok, v = in_screen(scope, action.is_a?(PyInstance) ? "#{action.cls.name}()" : "action") { StdLib.run(action, scope) }
      ok && !v.nil? ? [:return, v] : [:done]
    rescue ScreenLeave => e
      [e.kind, e.value]
    end

    # What `add src` shows when it is a displayable object, an image name
    # standing for one, or a Solid; nil for a plain image name.
    def self.displayable_of(src, scope)
      s = src.to_s.strip
      lit = Renpy.literal_of(s)
      return screen_widget(lit) if lit.is_a?(String)
      name = s[/\A[A-Za-z_][\w.]*/]
      return nil if name.nil?
      found, f = Expr.resolve(name, scope)
      found, f = [true, StdLib.value(name)] if !found && StdLib.key?(name)
      return nil unless found || DISP_CALLS.include?(name) || IMAGE_CALLS.include?(name) || name == "GLTFModel"
      return nil if found && !(f.is_a?(PyClass) || f.is_a?(PyInstance) || f.is_a?(PyFunc) || f.is_a?(PyMethod) || (f.is_a?(PyNative) && displayable?(f)))
      v = Expr.value(s, scope)
      v = screen_widget(v) if v.is_a?(String)
      displayable?(v) ? v : nil
    end

    # As image_widget, and a colour or an image of one, which fills the room
    # it gets.
    def self.screen_widget(name)
      return to_displayable(name) if name.start_with?("#")
      obj = image_widget(name)
      return obj if !obj.nil? || @project.nil? || name.include?(".")
      src = @project.images[name]
      spec = Renpy.image_spec(@project, name)
      return nil if spec.nil? || spec[0] != :solid
      obj = src.nil? ? nil : image_object(name, src)
      displayable?(obj) ? obj : to_displayable(spec[1])
    end

    # The plain position fields each position property sets, and which part
    # of its value (nil: all of it) or fixed value each takes.
    PLACE_FIELDS = {
      "xpos" => [["xpos", nil]], "ypos" => [["ypos", nil]], "xanchor" => [["xanchor", nil]], "yanchor" => [["yanchor", nil]],
      "xoffset" => [["xoffset", nil]], "yoffset" => [["yoffset", nil]],
      "xalign" => [["xpos", nil], ["xanchor", nil]], "yalign" => [["ypos", nil], ["yanchor", nil]],
      "xcenter" => [["xpos", nil], ["xanchor", 0.5]], "ycenter" => [["ypos", nil], ["yanchor", 0.5]],
      "pos" => [["xpos", 0], ["ypos", 1]], "anchor" => [["xanchor", 0], ["yanchor", 1]],
      "offset" => [["xoffset", 0], ["yoffset", 1]], "area" => [["xpos", 0], ["ypos", 1]],
      "align" => [["xpos", 0], ["xanchor", 0], ["ypos", 1], ["yanchor", 1]]
    }.freeze

    # props with d's own position in each field the `add` line leaves unset.
    def self.added_props(d, props)
      own = d.is_a?(PyInstance) ? d.attrs["_place"] : (d.kind == :disp ? d.data[:props] : nil)
      return props if own.nil? || own.empty?
      taken = props.keys.flat_map { |k| (PLACE_FIELDS[k] || []).map { |f| f[0] } }
      out = props
      own.each do |k, v|
        next if !PLACE_PROPS.include?(k) || v.nil?
        PLACE_FIELDS[k].each do |field, part|
          next if taken.include?(field)
          got = part.nil? ? v : (part.is_a?(Float) ? part : (v.is_a?(Array) ? v[part] : nil))
          next if got.nil?
          out = out.dup if out.equal?(props)
          out[field] = Expr.repr(got)
        end
      end
      out
    end

    def self.displayable_box(d, scope, props, aw, ah)
      w = aw
      h = ah
      if d.is_a?(PyNative) && d.kind == :solid
        w, h = [["x", 0, aw, :w], ["y", 1, ah, :h]].map do |ax, i, room, own|
          v = props["#{ax}size"] || props["xysize"]
          v = v.nil? ? d.data[own] : Expr.value(v, scope)
          length(v.is_a?(Array) ? v[i] : v, room) || room
        end
        d = PyNative.new(:solid, { color: d.data[:color], w: w, h: h })
      else
        # Laid out by the size it renders to; what it asks for meanwhile it
        # asks for again when it is drawn.
        r = safe_render(d, aw, ah, 0.0, scope)
        unless r.nil?
          w = r.data[:w].round
          h = r.data[:h].round
        end
      end
      props = added_props(d, props)
      ScreenBox.new(w, h, [ScreenItem.new(:cdd, 0, 0, w, h, nil, nil, scope, props, nil, nil, { cdd: d, aw: aw, ah: ah }, nil)])
    end

    # A bar value object's ui.adjustment (get_adjustment()) into spec; false
    # when src is not one.
    def self.bar_value(spec, src, scope)
      return false if src.nil?
      name = src.to_s.strip[/\A[A-Za-z_][\w.]*/]
      found, f = name.nil? ? [false, nil] : Expr.resolve(name, scope)
      found, f = [true, StdLib.value(name)] if !found && !name.nil? && StdLib.key?(name)
      return false unless found && (f.is_a?(PyClass) || f.is_a?(PyInstance))
      obj = Expr.value(src, scope)
      return false unless subclass?(obj, "BarValue")
      ok, adj = screen_call(Python.getattr(obj, "get_adjustment"), [], scope, "#{obj.cls.name}.get_adjustment")
      return true unless ok
      unless adj.is_a?(PyNative) && adj.kind == :adjustment
        $stderr.puts "[RENPY-SCREEN] bar value #{src}: get_adjustment gave #{Expr.type_name(adj)}; drawn empty"
        return true
      end
      spec[:value] = adj.data["value"]
      spec[:range] = adj.data["range"]
      spec[:step] = adj.data["step"]
      # Adjustable by the player, who tells `changed` the new value.
      unless adj.data["changed"].nil?
        spec[:var] = "_changed"
        spec[:changed] = adj.data["changed"]
      end
      true
    end

    # A moved bar's `changed`, told the value src: as run_objects.
    def self.tell_bar(changed, src, scope)
      ok, v = screen_call(changed, [Expr.value(src, scope)], scope, "bar changed")
      ok && !v.nil? ? [:return, v] : [:done]
    rescue ScreenLeave => e
      [e.kind, e.value]
    end

    # An input value object: [:py, object], else nil.
    def self.input_value(src, scope)
      name = src.to_s.strip[/\A[A-Za-z_][\w.]*/]
      found, f = name.nil? ? [false, nil] : Expr.resolve(name, scope)
      return nil unless found && (f.is_a?(PyClass) || f.is_a?(PyInstance))
      obj = Expr.value(src, scope)
      subclass?(obj, "InputValue") ? [:py, obj] : nil
    end

    def self.input_get(obj, scope)
      ok, v = screen_call(Python.getattr(obj, "get_text"), [], scope, "#{obj.cls.name}.get_text")
      ok ? v : nil
    end

    def self.input_set(obj, text, scope)
      screen_call(Python.getattr(obj, "set_text"), [text], scope, "#{obj.cls.name}.set_text")
    end

    # An input value's attribute (default, returnable), Ren'Py's class
    # defaults when the object has none.
    def self.input_flag(obj, attr, default)
      v = Python.getattr(obj, attr)
      Expr.truthy?(v)
    rescue ExprError
      default
    end

    def self.take_restart
      r = @restart
      @restart = false
      r
    end
  end
end

class RenpyVN
  class PlayScene
    private

    # A Python Action object's run (Renpy::PyLib.run_action): [handled,
    # ending], ending :return when its result ends a called screen.
    def run_py_action(name, args, scope)
      r = Renpy::PyLib.run_action(name, args, scope)
      r.nil? ? [false, nil] : [true, action_ending(r)]
    end
  end
end
