# Displayables made in Python (renpy.org/doc/html/cdd.html and
# displayables.html) and what draws them:
# - Renpy::PyLib's displayable constructors (Text, Transform, Composite,
#   Fixed, Tile, ...), renpy.render, and renpy.Render with blit, place, zoom,
#   subsurface, fill and canvas(). A Render is data: a size and the things
#   put into it, in order.
# - RenpyVN::Painter draws a Render onto a bitmap (alpha multiplies down the
#   tree, sizes scale, a clipped Render cuts what it holds), and draws the
#   transitions that need a whole picture a frame (Swing, compositions,
#   transitions written in Python).
# - PlayScene shows such displayables as images (`image x = MyWidget()`,
#   `show`, `scene`) and ScreenView as screen elements (`add`): each is drawn
#   again when renpy.redraw asks for it and gets the pointer's, the
#   keyboard's and renpy.timeout's events.
module Renpy
  # The source of a `show expression SRC [as tag] [at ...]`, with its tag:
  # [src, tag or nil]; nil for a plain image name.
  def self.show_expression(text)
    m = text.to_s.strip.match(/\Aexpression\s+(.+)\z/m)
    return nil if m.nil?
    words = expression_words(m[1])
    cut = words.index { |w| SHOW_PROPS.include?(w) } || words.size
    as = words.index("as")
    [words[0...cut].join(" "), as.nil? ? nil : words[as + 1]]
  end

  # text split at the spaces outside brackets and quotes.
  def self.expression_words(text)
    out = []
    buf = ""
    depth = 0
    quote = nil
    i = 0
    while i < text.size
      c = text[i]
      if !quote.nil?
        quote = nil if c == quote
      elsif c == '"' || c == "'"
        quote = c
      elsif "([{".include?(c)
        depth += 1
      elsif ")]}".include?(c)
        depth -= 1
      end
      if depth == 0 && quote.nil? && c.match?(/\s/)
        out.push(buf) unless buf.empty?
        buf = ""
      else
        buf += c
      end
      i += 1
    end
    out.push(buf) unless buf.empty?
    out
  end

  # The spec of a displayable's source text once Python made it:
  # [:python, object], what a string names, or nil when it is none.
  def self.python_spec(project, src, depth)
    v = PyLib.quiet_value(src)
    return displayable_spec(project, v, depth + 1) if v.is_a?(String)
    PyLib.displayable?(v) ? [:python, v] : nil
  end

  # Whether any part of a spec is a displayable object.
  def self.python_part?(spec)
    case spec[0]
    when :python then true
    when :composite then spec[3].any? { |part| python_part?(part[2]) }
    when :transform, :scale, :flip then python_part?(spec[1])
    else false
    end
  end

  # Ren'Py's own tiles under the blinds and squares transitions, 50 pixels
  # square: a ramp left to right, and one from corner to corner.
  TILE_SIZE = 50
  PATTERNS = { "_blindstile" => "blinds", "_squarestile" => "squares" }.freeze

  def self.pattern_level(kind, x, y)
    kind == "blinds" ? 255 - ((2 * x + 1) * 255 / (2 * TILE_SIZE)) : (x + y) * 255 / (2 * TILE_SIZE - 2)
  end

  module PyLib
    # Names of the same thing in Ren'Py's own modules.
    ALIASES = {
      "renpy.display.core.Displayable" => "renpy.Displayable",
      "renpy.display.displayable.Displayable" => "renpy.Displayable",
      "renpy.display.render.Render" => "renpy.Render",
      "renpy.display.render.render" => "renpy.render",
      "renpy.display.render.redraw" => "renpy.redraw",
      "renpy.display.core.IgnoreEvent" => "renpy.IgnoreEvent",
      "renpy.easy.displayable" => "renpy.displayable",
      "renpy.display.im.Image" => "Image",
      "renpy.display.image.Image" => "Image",
      "renpy.display.imagelike.Solid" => "Solid",
      "renpy.display.layout.Null" => "Null",
      "renpy.text.text.Text" => "Text",
      "renpy.display.motion.Transform" => "Transform"
    }.freeze
    TRANSITION_BASE = "renpy.display.transition.Transition"
    # Displayable constructors besides Solid, Null and MouseDisplayable.
    DISP_CALLS = %w[Image Text Transform Composite LiveComposite Fixed HBox VBox Crop LiveCrop Flatten Tile LiveTile
                    Frame DynamicDisplayable Model renpy.displayable im.Scale im.FactorScale im.Flip im.Crop].freeze
    WIDGET_CALLS = (DISP_CALLS + ColorMatrix::NAMES + Stage::CALLS + Model::CALLS +
                    %w[_widget renpy.map_event renpy.get_mouse_pos renpy.get_physical_size define.move_transitions
                       im.Grayscale im.Sepia]).freeze
    # Where a displayable goes in the space it is given.
    PLACE_PROPS = %w[xpos ypos xanchor yanchor xalign yalign xcenter ycenter xoffset yoffset pos anchor align offset].freeze
    # pygame's key numbers by Ren'Py's K_ names, for the keys read here.
    KEYS = { "K_BACKSPACE" => 8, "K_TAB" => 9, "K_RETURN" => 13, "K_ESCAPE" => 27, "K_SPACE" => 32, "K_DELETE" => 127,
             "K_RIGHT" => 0x4000004F, "K_LEFT" => 0x40000050, "K_DOWN" => 0x40000051, "K_UP" => 0x40000052,
             "K_HOME" => 0x4000004A, "K_END" => 0x4000004D, "K_PAGEUP" => 0x4000004B, "K_PAGEDOWN" => 0x4000004E,
             "K_LSHIFT" => 0x400000E1, "K_LCTRL" => 0x400000E0, "K_KP_ENTER" => 0x40000058 }.freeze
    # What renpy.map_event's names stand for in Ren'Py's default keymap.
    KEYMAP = { "dismiss" => %w[mouseup_1 K_RETURN K_SPACE K_KP_ENTER], "button_select" => %w[mouseup_1 K_RETURN K_KP_ENTER],
               "game_menu" => %w[K_ESCAPE mouseup_3], "focus_left" => %w[K_LEFT], "focus_right" => %w[K_RIGHT],
               "focus_up" => %w[K_UP], "focus_down" => %w[K_DOWN], "drag_activate" => %w[mousedown_1],
               "drag_deactivate" => %w[mouseup_1], "viewport_drag_start" => %w[mousedown_1],
               "viewport_drag_end" => %w[mouseup_1], "viewport_wheelup" => %w[mousedown_4],
               "viewport_wheeldown" => %w[mousedown_5], "bar_activate" => %w[mousedown_1 K_RETURN K_KP_ENTER],
               "bar_deactivate" => %w[mouseup_1 K_RETURN K_KP_ENTER], "rollforward" => %w[mousedown_5 K_PAGEDOWN],
               "rollback" => %w[mousedown_4 K_PAGEUP] }.freeze
    OBJECTS_KEPT = 512

    @painter = nil
    @redraws = []
    @timeout_in = nil
    @objects = []
    @object_base = 0
    @widgets = {}

    def self.painter
      @painter
    end

    def self.painter=(p)
      @painter.dispose unless @painter.nil?
      @painter = p
      @widgets = {}
      @redraws = []
      @timeout_in = nil
    end

    # pygame.K_a and the like: letters and digits are their characters.
    def self.key_number(name)
      return KEYS[name] if KEYS.key?(name)
      return KEYMAP_F + name[3..].to_i - 1 if name.match?(/\AK_F([1-9]|1[0-2])\z/)
      name.match?(/\AK_[a-z0-9]\z/) ? name[2].ord : nil
    end
    KEYMAP_F = 0x4000003A

    # ---- objects in a transition's text

    # An object a transition's text can only name: `_widget(n)`. The list
    # holds the last ones, so text older than that (or from another run's
    # save) finds nothing and is logged.
    def self.object_text(v)
      i = @objects.index { |o| o.equal?(v) }
      if i.nil?
        @objects.push(v)
        if @objects.size > OBJECTS_KEPT
          @objects.shift
          @object_base += 1
        end
        i = @objects.size - 1
      end
      "_widget(#{@object_base + i})"
    end

    def self.object_at(n)
      i = n.is_a?(Integer) ? n - @object_base : -1
      raise ExprError, "_widget(#{n}): that object is gone" if i < 0 || i >= @objects.size
      @objects[i]
    end

    # A transition argument as text transition_spec reads back.
    def self.arg_text(v)
      if v.is_a?(PyFunc) && !v.builtin.nil?
        return v.builtin
      elsif v.is_a?(PyRef)
        return v.src
      elsif v.is_a?(PyInstance) || v.is_a?(PyFunc) || v.is_a?(PyMethod) || v.is_a?(PyPartial) || v.is_a?(PyClass)
        return object_text(v)
      elsif v.is_a?(PyNative) && (v.kind == :disp || v.kind == :render)
        return v.kind == :disp && !v.data[:src].nil? ? v.data[:src] : object_text(v)
      elsif v.is_a?(Array) && !v.is_a?(PySet) && v.any? { |e| !(e.nil? || e == true || e == false || e.is_a?(Numeric)) }
        return "[#{v.map { |e| arg_text(e) }.join(', ')}]"
      end
      Expr.repr(v)
    end

    # The value of src in the play store, nil (nothing logged) when it does
    # not evaluate.
    def self.quiet_value(src)
      Expr.evaluate(Expr.new(src).parse, PyRef.store || {})
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError
      nil
    end

    # quiet_value against a scope (a function's locals over the store).
    def self.quiet_scoped(src, scope)
      Expr.evaluate(Expr.new(src).parse, scope || PyRef.store || {})
    rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError
      nil
    end

    # The one object an image statement's source makes, kept for the scene.
    def self.image_object(name, src)
      @widgets[name] = quiet_value(src) unless @widgets.key?(name)
      @widgets[name]
    end

    # ---- values

    def self.disp(type, data)
      data[:type] = type
      data[:props] = {} if data[:props].nil?
      PyNative.new(:disp, data)
    end

    def self.displayable?(v)
      subclass?(v, "renpy.Displayable") || (v.is_a?(PyNative) && %i[disp solid render].include?(v.kind))
    end

    # Whether a displayable's picture can change or it takes events.
    def self.live?(v)
      return subclass?(v, "renpy.Displayable") if v.is_a?(PyInstance)
      return false unless v.is_a?(PyNative) && v.kind == :disp
      d = v.data
      return true if d[:type] == "DynamicDisplayable" || !d[:props]["function"].nil?
      return true if d[:type] == "Transition"
      return Renpy::Model.moving?(d[:shaders], d[:uniforms]) if d[:type] == "GLTFModel"
      return true if Renpy::Shader.clocked?(d[:type] == "Model" ? d[:shaders] : d[:props]["shader"])
      return true if d[:type] == "Transform" && d[:props].any? { |k, x| k.start_with?("u_") && live?(x) }
      children(v).any? { |c| live?(c) }
    end

    # Whether anything a displayable hands its events to has an event() of
    # the game's own.
    def self.takes_events?(v)
      return own_method?(v, "event") if v.is_a?(PyInstance)
      children(v).any? { |c| takes_events?(c) }
    end

    def self.children(v)
      return [] unless v.is_a?(PyNative) && v.kind == :disp
      d = v.data
      return d[:parts].map { |part| part[0] } unless d[:parts].nil?
      d[:child].nil? ? [] : [d[:child]]
    end

    # renpy.displayable(x): a displayable as it is, a string's image.
    def self.to_displayable(v)
      return v if displayable?(v)
      raise ExprError, "TypeError: #{Expr.repr(v)} is not a displayable" unless v.is_a?(String)
      return PyNative.new(:solid, { color: v, w: nil, h: nil }) if v.start_with?("#")
      obj = image_widget(v)
      obj.nil? ? disp("Image", { image: v, src: Expr.repr(v) }) : obj
    end

    # The displayable object an image name shows; nil for a plain picture.
    def self.image_widget(name)
      return nil if @project.nil? || name.include?(".") || !@project.images.key?(name)
      spec = Renpy.image_spec(@project, name)
      !spec.nil? && spec[0] == :python ? spec[1] : nil
    end

    def self.split_props(kw)
      props = {}
      rest = {}
      kw.each { |k, v| (PLACE_PROPS.include?(k) ? props : rest)[k] = v }
      [props, rest]
    end

    def self.pair(v, what)
      raise ExprError, "TypeError: #{what} must be a pair of numbers" unless v.is_a?(Array) && v.size == 2
      [Expr.num(v[0]), Expr.num(v[1])]
    end

    # A displayable constructor's value.
    def self.disp_call(name, args, kw, store)
      props, rest = split_props(kw)
      case name
      when "renpy.displayable"
        Expr.want_args(name, args, 1, 1)
        to_displayable(args[0])
      when "Image"
        Expr.want_args(name, args, 1, 1)
        disp("Image", { image: args[0].to_s, props: props, src: "Image(#{Expr.repr(args[0].to_s)})" })
      when "im.Scale", "im.FactorScale", "im.Flip", "im.Crop"
        manipulated(name, args, rest, props)
      when "Text"
        raise ExprError, "Text() needs its text" if args.empty?
        disp("Text", { text: args[0], props: props, look: rest })
      when "Model"
        size = args[0] || rest["size"]
        disp("Model", { parts: [], fits: [], size: size.nil? ? nil : pair(size, "Model size"), shaders: [], uniforms: {}, props: props })
      when "Transform"
        child = args.empty? ? rest.delete("child") : args[0]
        rest.each { |k, v| props[k] = v }
        disp("Transform", { child: child.nil? ? nil : to_displayable(child), props: props })
      when "Composite", "LiveComposite"
        raise ExprError, "Composite needs a size and position/image pairs" unless args.size.odd?
        size = pair(args[0], "Composite size")
        parts = []
        i = 1
        while i < args.size
          at = pair(args[i], "Composite position")
          parts.push([to_displayable(args[i + 1]), at])
          i += 2
        end
        disp("Composite", { parts: parts, w: size[0], h: size[1], props: props })
      when "Fixed", "HBox", "VBox"
        disp(name, { parts: args.map { |a| [to_displayable(a), nil] }, props: props, w: rest["xsize"] || rest["xmaximum"],
                     h: rest["ysize"] || rest["ymaximum"], spacing: rest["spacing"] || 0 })
      when "Crop", "LiveCrop"
        Expr.want_args(name, args, 2, 2)
        disp("Transform", { child: to_displayable(args[1]), props: props.merge("crop" => args[0]) })
      when "Flatten"
        Expr.want_args(name, args, 1, 1)
        disp("Transform", { child: to_displayable(args[0]), props: props })
      when "Tile", "LiveTile"
        Expr.want_args(name, args, 1, 4)
        src = args[0].is_a?(String) ? "Tile(#{Expr.repr(args[0])})" : nil
        disp("Tile", { child: to_displayable(args[0]), props: props, src: src })
      when "Frame"
        raise ExprError, "Frame() needs an image" if args.empty?
        parts = args.map { |a| Expr.repr(a) }
        rest.each { |k, v| parts.push("#{k}=#{Expr.repr(v)}") }
        disp("Frame", { frame: "Frame(#{parts.join(', ')})", props: props })
      else # DynamicDisplayable
        raise ExprError, "DynamicDisplayable() needs a function" if args.empty?
        disp("DynamicDisplayable", { fn: args[0], args: args[1, args.size - 1], kw: rest.to_a, props: props, store: store })
      end
    end

    # im.Scale(im, w, h), im.FactorScale(im, f[, f]), im.Flip(im,
    # horizontal=, vertical=) and im.Crop(im, rect) as Transforms.
    def self.manipulated(name, args, rest, props)
      raise ExprError, "#{name}() needs an image" if args.empty?
      p = props
      case name
      when "im.Scale" then p = p.merge("xsize" => args[1] || rest["width"], "ysize" => args[2] || rest["height"])
      when "im.FactorScale"
        p = p.merge("xzoom" => args[1] || rest["width"], "yzoom" => args[2] || rest["height"] || args[1] || rest["width"])
      when "im.Flip"
        p = p.merge("xzoom" => Expr.truthy?(args[1] || rest["horizontal"]) ? -1.0 : 1.0,
                    "yzoom" => Expr.truthy?(args[2] || rest["vertical"]) ? -1.0 : 1.0)
      else
        q = args[1].is_a?(Array) ? args[1] : args[1, 4]
        p = p.merge("crop" => q)
      end
      disp("Transform", { child: to_displayable(args[0]), props: p })
    end

    # A colour matrix constructor's value (matrixcolor takes it; * joins two).
    def self.color_matrix(name, args, kw)
      m = ColorMatrix.build(name, args, kw)
      raise ExprError, "TypeError: #{name}() cannot take these arguments" if m.nil?
      PyNative.new(:matrix, { m: m })
    end

    # A widget call besides the constructors.
    def self.widget_call(name, args, kw, store)
      return disp_call(name, args, kw, store) if DISP_CALLS.include?(name)
      return color_matrix(name, args, kw) if ColorMatrix::NAMES.include?(name)
      return Stage.call(name, args, kw) if Stage::CALLS.include?(name)
      return Model.call(name, args, kw) if Model::CALLS.include?(name)
      case name
      when "im.Grayscale", "im.Sepia"
        Expr.want_args(name, args, 1, 1)
        m = ColorMatrix.build(name == "im.Sepia" ? "SepiaMatrix" : "SaturationMatrix", [name == "im.Sepia" ? nil : 0.0], {})
        disp("Transform", { child: to_displayable(args[0]), props: { "matrixcolor" => PyNative.new(:matrix, { m: m }) } })
      when "_widget" then object_at(args[0])
      when "define.move_transitions" then move_transitions(args, kw, store)
      when "renpy.map_event"
        Expr.want_args(name, args, 2, 2)
        maps_event?(args[0], args[1])
      when "renpy.get_mouse_pos" then [RenpyVN::Pointer.x, RenpyVN::Pointer.y]
      else [RGSS::Graphics.width, RGSS::Graphics.height]
      end
    end

    # define.move_transitions(prefix, delay, time_warp, in_time_warp,
    # out_time_warp, old, layers): the nine transitions Ren'Py's own move and
    # ease sets are, under the game's prefix.
    def self.move_transitions(args, kw, store)
      a = %w[prefix delay time_warp in_time_warp out_time_warp old].each_with_index.map { |k, i| args.size > i ? args[i] : kw[k] }
      base = [["old", a[5] == true ? true : nil], ["time_warp", a[2]]]
      sets = [["", []]]
      %w[right left top bottom].each do |side|
        edge = PyRef.new(:transition, "_move#{side}")
        sets.push(["in#{side}", [["enter", edge], ["enter_time_warp", a[3]]]])
        sets.push(["out#{side}", [["leave", edge], ["leave_time_warp", a[4]]]])
      end
      sets.each do |name, more|
        given = (base + more).reject { |_k, v| v.nil? }
        store["#{a[0]}#{name}"] = PyRef.transition_call("MoveTransition", [a[1]], given)
      end
      nil
    end

    # renpy.map_event(ev, name): whether ev is one a keymap name, or a
    # keysym like "K_LEFT", "a" or "mousedown_1", stands for.
    def self.maps_event?(ev, name)
      return name.any? { |n| maps_event?(ev, n) } if name.is_a?(Array)
      return false unless ev.is_a?(PyNative) && ev.kind == :event
      d = ev.data
      (KEYMAP[name] || [name.to_s]).any? do |sym|
        if (m = sym.match(/\Amouse(down|up)_(\d)\z/))
          d["type"] == PYGAME[m[1] == "down" ? "MOUSEBUTTONDOWN" : "MOUSEBUTTONUP"] && d["button"] == m[2].to_i
        else
          sym = sym.sub(/\A(repeat_|any_|keydown_)+/, "")
          num = key_number(sym) || (sym.size == 1 ? sym.ord : nil)
          !num.nil? && d["type"] == PYGAME["KEYDOWN"] && d["key"] == num
        end
      end
    end

    # A transition called with its screens in Python: the displayable of
    # it, with its delay.
    def self.transition_object(ref, args, kwargs)
      kw = {}
      kwargs.each { |k, v| kw[k] = v }
      old = args.size > 1 ? args[1] : kw["old_widget"]
      new = args.size > 0 && !kw.key?("new_widget") ? args[0] : kw["new_widget"]
      spec = Renpy.transition_spec(ref.src, @project.nil? ? nil : @project.defines)
      raise UnsupportedCall, "#{ref.src} not supported" if spec.nil?
      total = Renpy.transition_total(spec)
      $stderr.puts "[RENPY-WITH] #{ref.src} inside Python: moves are not drawn" if spec[:kind] == "move" || spec[:kind] == "multiple"
      disp("Transition", { spec: spec, parts: [[to_displayable(old), nil], [to_displayable(new), nil]],
                           delay: total / TRANSITION_FPS.to_f, props: {} })
    end

    # ---- placement

    # [xpos, ypos, xanchor, yanchor, xoffset, yoffset] a displayable's own
    # properties give; nil for each it leaves out. A Transform without one
    # takes its child's.
    def self.placement(d)
      p = d.is_a?(PyInstance) ? d.attrs["_place"] : nil
      p = d.data[:props] if d.is_a?(PyNative) && d.kind == :disp
      # A camera's place moves its view, not itself.
      return [0, 0, 0, 0, 0, 0] if d.is_a?(PyNative) && d.kind == :disp && d.data[:type] == "Transform" && p["perspective"]
      out = place_of(p || {})
      return out unless d.is_a?(PyNative) && d.kind == :disp && d.data[:type] == "Transform" && !d.data[:child].nil?
      inner = placement(d.data[:child])
      out.each_with_index.map { |v, i| v.nil? ? inner[i] : v }
    end

    def self.place_of(p)
      out = [nil, nil, nil, nil, nil, nil]
      %w[pos anchor offset].each_with_index do |k, i|
        out[2 * i], out[2 * i + 1] = p[k] if p[k].is_a?(Array)
      end
      out[0], out[1], out[2], out[3] = [p["align"][0], p["align"][1], p["align"][0], p["align"][1]] if p["align"].is_a?(Array)
      %w[x y].each_with_index do |c, i|
        out[i] = p["#{c}pos"] unless p["#{c}pos"].nil?
        out[i + 2] = p["#{c}anchor"] unless p["#{c}anchor"].nil?
        out[i + 4] = p["#{c}offset"] unless p["#{c}offset"].nil?
        out[i] = out[i + 2] = p["#{c}align"] unless p["#{c}align"].nil?
        unless p["#{c}center"].nil?
          out[i] = p["#{c}center"]
          out[i + 2] = 0.5
        end
      end
      out.map { |v| v.is_a?(Numeric) ? v : nil }
    end

    # Top-left of a w x h thing placed so in an area of aw x ah.
    def self.place_at(p, w, h, aw, ah)
      [[p[0], p[2], p[4], w, aw], [p[1], p[3], p[5], h, ah]].map do |pos, anchor, off, size, area|
        pos = 0 if pos.nil?
        anchor = 0 if anchor.nil?
        pos = pos * area if pos.is_a?(Float)
        anchor = anchor * size if anchor.is_a?(Float)
        pos - anchor + (off || 0)
      end
    end

    # ---- rendering

    def self.new_render(w, h, more = nil)
      d = { w: w, h: h, blits: [], fill: nil, image: nil }
      more.each { |k, v| d[k] = v } unless more.nil?
      PyNative.new(:render, d)
    end

    # renpy.render(d, w, h, st, at): what d looks like now.
    def self.render(d, w, h, st, store, at = nil)
      at = st if at.nil?
      return d if d.is_a?(PyNative) && d.kind == :render
      if d.is_a?(PyNative) && d.kind == :solid
        dd = d.data
        return new_render(length(dd[:w], w) || w, length(dd[:h], h) || h, fill: dd[:color])
      end
      return render(to_displayable(d), w, h, st, store, at) if d.is_a?(String) && (d.start_with?("#") || !image_widget(d).nil?)
      return image_render(d) if d.is_a?(String)
      return render_native(d, w, h, st, at, store) if d.is_a?(PyNative) && d.kind == :disp
      unless subclass?(d, "renpy.Displayable")
        raise UnsupportedCall, "renpy.render of #{Expr.type_name(d)} not supported"
      end
      r = Python.call_value(Python.getattr(d, "render"), [w, h, st, at], [], store)
      raise ExprError, "#{d.cls.name}.render returned #{Expr.type_name(r)}, not a Render" unless r.is_a?(PyNative) && r.kind == :render
      r
    end

    # A size property: a Float is a fraction of the area.
    def self.length(v, area)
      return nil unless v.is_a?(Numeric)
      v.is_a?(Float) && v <= 1.0 ? v * area : v
    end

    def self.image_render(src)
      w, h = @painter.nil? ? [0, 0] : @painter.image_size(src)
      new_render(w, h, image: src)
    end

    def self.render_native(v, w, h, st, at, store)
      d = v.data
      case d[:type]
      when "Image" then image_render(d[:image])
      when "Text"
        tw, th = @painter.nil? ? [0, 0] : @painter.text_size(d, w)
        new_render(tw, th, text: d, wrap: w)
      when "Frame"
        new_render(w, h, frame: d[:frame])
      when "Tile"
        r = render(d[:child], w, h, st, store, at)
        out = new_render(w, h, clip: true)
        cw = r.data[:w]
        ch = r.data[:h]
        return out if cw < 1 || ch < 1
        y = 0
        while y < h
          x = 0
          while x < w
            out.data[:blits].push([r, x, y])
            x += cw
          end
          y += ch
        end
        out
      when "Composite", "Fixed"
        out = new_render(d[:w] || w, d[:h] || h)
        d[:parts].each do |child, pos|
          r = render(child, out.data[:w], out.data[:h], st, store, at)
          x, y = pos || place_at(placement(child), r.data[:w], r.data[:h], out.data[:w], out.data[:h])
          x = x * out.data[:w] if x.is_a?(Float) && !pos.nil?
          y = y * out.data[:h] if y.is_a?(Float) && !pos.nil?
          out.data[:blits].push([r, x.round, y.round])
        end
        out
      when "HBox", "VBox" then render_box(d, w, h, st, at, store)
      when "DynamicDisplayable"
        pair = Python.call_value(d[:fn], [st, at] + d[:args], d[:kw], store)
        raise ExprError, "DynamicDisplayable's function must return (displayable, delay)" unless pair.is_a?(Array) && pair.size == 2
        note_redraw(v, Expr.num(pair[1])) unless pair[1].nil?
        render(to_displayable(pair[0]), w, h, st, store, at)
      when "Transition"
        note_redraw(v, 0) if st < d[:delay]
        olds = d[:parts].map { |part| render(part[0], w, h, st, store, at) }
        new_render(w, h, transition: [d, st, olds[0], olds[1]])
      when "Bitmap" then new_render(d[:w], d[:h], bitmap: d[:bitmap])
      when "Model" then render_model(v, w, h, st, at, store)
      when "GLTFModel"
        note_redraw(v, 0) if Renpy::Model.moving?(d[:shaders], d[:uniforms])
        new_render(0, 0, model: d)
      else render_transform(v, w, h, st, at, store)
      end
    end

    # A Model: its first texture over its whole size, the others for its
    # shaders to read as tex1, tex2, ...
    def self.render_model(v, w, h, st, at, store)
      d = v.data
      w, h = d[:size] unless d[:size].nil?
      parts = d[:parts].map { |part| render(part[0], w, h, st, store, at) }
      parts.each_with_index { |r, i| w, h = [r.data[:w], r.data[:h]] if d[:fits][i] }
      out = new_render(w, h)
      first = parts[0]
      unless first.nil?
        cw = first.data[:w]
        ch = first.data[:h]
        first = new_render(w, h, zoom: [w / cw.to_f, h / ch.to_f], blits: [[first, 0, 0]]) if cw > 0 && ch > 0 && (cw != w || ch != h)
        out.data[:blits].push([first, 0, 0])
      end
      return out if d[:shaders].empty?
      note_redraw(v, 0) if Renpy::Shader.clocked?(d[:shaders])
      out.data[:shaders] = (parts.empty? ? ["-renpy.texture"] : []) + d[:shaders]
      out.data[:uniforms] = d[:uniforms].dup
      parts.each_with_index { |r, i| out.data[:uniforms]["tex#{i}"] = r if i > 0 }
      out
    end

    def self.render_box(d, w, h, st, at, store)
      down = d[:type] == "VBox"
      along = 0
      across = 0
      out = new_render(0, 0)
      d[:parts].each do |child, _|
        r = render(child, w, h, st, store, at)
        along += d[:spacing] unless out.data[:blits].empty?
        out.data[:blits].push([r, down ? 0 : along, down ? along : 0])
        along += down ? r.data[:h] : r.data[:w]
        side = down ? r.data[:w] : r.data[:h]
        across = side if side > across
      end
      out.data[:w] = down ? across : along
      out.data[:h] = down ? along : across
      out
    end

    # What ATL's player works out for a Transform, in the order it needs
    # them: a fraction of the image is one of the image once tiled.
    SHAPE_PROPS = (%w[crop_relative xtile ytile xpan ypan xysize size xsize ysize maxsize fit corner1 corner2 crop
                      zoom xzoom yzoom zzoom] + Renpy::Stage::NUMBERS + Renpy::Stage::VALUES).freeze
    # Transform properties read here; others are logged once.
    TRANSFORM_PROPS = (SHAPE_PROPS + %w[rotate rotate_pad alpha subpixel function transform_anchor additive blend fps nearest
                                        matrixcolor blur shader mesh mesh_pad events show_cancels_hide]).freeze

    # The ATL player that holds a Transform's shape properties, over a child
    # cw x ch drawn in a w x h area; nil without any.
    def self.shape_player(p, w, h, cw, ch)
      return nil if SHAPE_PROPS.all? { |k| p[k].nil? }
      keys = SHAPE_PROPS
      # A camera's own place moves its view.
      keys += PLACE_PROPS + ["rotate"] if p["perspective"]
      pairs = []
      keys.each do |k|
        v = p[k]
        next if v.nil?
        got = v.is_a?(Numeric) && ATL::LAYOUT.key?(k) ? [[k, v]] : ATL.object_pairs(k, v)
        got.nil? ? note_once("Transform #{k}=#{Expr.repr(v)}: not applied") : pairs.concat(got)
      end
      ATL.new([[:set, pairs]], nil, w, h, cw, ch, "topleft").advance(0.0)
    end

    # A Transform's Render r stood in 3D: the box stays as large, and what
    # leaves it still draws. The painter puts it through the matrices around
    # it, the layer's camera with them (Painter#put_space). ox, oy: where a
    # flip or a turn put the child's corner, which Ren'Py adds after the
    # matrices.
    def self.staged_render(v, pl, r, w, h, store, ox, oy)
      stage = Renpy::Stage
      rw = r.data[:w].to_f
      rh = r.data[:h].to_f
      lens = pl.lens(store)
      if lens.nil?
        x, y = place_at(placement(v).map { |n| n.nil? ? 0 : n }, rw, rh, w, h)
        eye = [w / 2.0, h / 2.0, stage.lens(true, w, store)[1]]
      else
        x = y = 0
      end
      m = pl.stand(x, y, rw, rh, nil, eye, [ox, oy])
      m = stage.mul(stage.offset(-x, -y, 0), stage.mul(m, stage.offset(x, y, 0)))
      new_render(rw, rh, stand: [m, lens], cull: pl.space("gl_cull_face"), blits: [[r, 0, 0]])
    end

    # How a displayable is drawn over what is under it, [ATL#blend_mode,
    # ATL#additive]; nil when it only covers.
    def self.blending(v)
      return nil unless v.is_a?(PyNative) && v.kind == :disp && v.data[:type] == "Transform"
      p = v.data[:props]
      mode = ATL::BLENDS[p["blend"]]
      note_once("Transform blend=#{Expr.repr(p['blend'])}: not applied") unless p["blend"].nil? || ATL::BLENDS.key?(p["blend"])
      share = p["additive"].is_a?(Numeric) ? p["additive"].to_f : 0.0
      mode.nil? && share <= 0 ? nil : [mode, share]
    end

    # A Transform: its child tiled, panned, cropped, sized, zoomed, turned,
    # coloured, placed in 3D and faded, in that order. function(transform,
    # st, at) sets its properties first and returns when to run again.
    def self.render_transform(v, w, h, st, at, store)
      d = v.data
      p = d[:props]
      if p["fps"].is_a?(Numeric) && p["fps"] > 0
        st = ATL.frame_time(st, p["fps"])
        at = ATL.frame_time(at, p["fps"])
      end
      unless p["function"].nil?
        wait = Python.call_value(p["function"], [v, st, at], [], store)
        note_redraw(v, Expr.num(wait)) unless wait.nil?
      end
      p.each_key do |k|
        next if TRANSFORM_PROPS.include?(k) || PLACE_PROPS.include?(k) || Renpy::Shader.input?(k) || Renpy::Shader::MOOT.include?(k)
        note_once("Transform #{k}=: not applied")
      end
      return new_render(0, 0) if d[:child].nil?
      r = render(d[:child], w, h, st, store, at)
      pl = shape_player(p, w, h, r.data[:w], r.data[:h])
      tiles = pl&.layout
      r = new_render(tiles[0], tiles[1], clip: true, blits: tiles[2].map { |x, y| [r, x, y] }) unless tiles.nil?
      q = pl&.crop_box
      r = new_render(q[2], q[3], clip: true, blits: [[r, -q[0], -q[1]]]) unless q.nil?
      zx = zy = 1.0
      unless pl.nil?
        zx = pl.mirror? == pl.mirror_y ? pl.zoom_x : -pl.zoom_x
        zy = pl.mirror_y ? -pl.zoom_y : pl.zoom_y
      end
      ox = oy = 0.0
      ox, oy = -q[0] * zx, -q[1] * zy unless q.nil? || (p["rotate"].is_a?(Numeric) && !p["perspective"])
      if zx != 1 || zy != 1
        ox += r.data[:w] * -zx if zx < 0
        oy += r.data[:h] * -zy if zy < 0
        r = new_render(r.data[:w] * zx.abs, r.data[:h] * zy.abs, zoom: [zx, zy], blits: [[r, 0, 0]])
      end
      deg = p["rotate"]
      if deg.is_a?(Numeric) && !p["perspective"]
        bw, bh = Renpy.rotate_extent(r.data[:w], r.data[:h], deg, p["rotate_pad"] != false)
        ox, oy = Renpy::Model.moved(Renpy::Stage.rotate(0, 0, deg), [ox - r.data[:w] / 2.0, oy - r.data[:h] / 2.0, 0])
        ox += bw / 2.0
        oy += bh / 2.0
        r = new_render(bw, bh, rotate: deg, blits: [[r, (bw - r.data[:w]) / 2.0, (bh - r.data[:h]) / 2.0]]) if deg % 360 != 0
      end
      mc = p["matrixcolor"]
      note_once("Transform matrixcolor=: not a colour matrix; not applied") unless mc.nil? || (mc.is_a?(PyNative) && mc.kind == :matrix)
      mc = mc.is_a?(PyNative) && mc.kind == :matrix ? mc.data[:m] : nil
      blur = p["blur"].is_a?(Numeric) ? p["blur"].to_f : 0.0
      sh = shader_effect(p)
      note_redraw(v, 0) if !sh.nil? && sh[3]
      r = new_render(r.data[:w], r.data[:h], matrix: [mc, blur, sh], blits: [[r, 0, 0]]) unless mc.nil? && blur <= 0 && sh.nil?
      r = staged_render(v, pl, r, w, h, store, ox, oy) if pl&.staged?
      how = blending(v)
      add = how.nil? ? 0 : ATL.blend_type(*how)
      if add != 0 || !p["nearest"].nil?
        more = r.data.dup
        more[:add] = add if add != 0
        more[:nearest] = Expr.truthy?(p["nearest"]) unless p["nearest"].nil?
        r = PyNative.new(:render, more)
      end
      alpha = p["alpha"]
      return r if !alpha.is_a?(Numeric) && r.data[:alpha].nil?
      faded = r.data.dup
      faded[:alpha] = (alpha_level(r.data[:alpha]) * alpha_of(alpha)).round
      PyNative.new(:render, faded)
    end

    def self.alpha_level(v)
      v.nil? ? 255 : v
    end

    def self.alpha_of(v)
      return 1.0 unless v.is_a?(Numeric)
      v < 0 ? 0.0 : (v > 1 ? 1.0 : v)
    end

    # A Transform's shader= and u_...= as Shader.effect; nil without one.
    def self.shader_effect(p)
      return nil if p["shader"].nil?
      names = Renpy::Shader.names(p["shader"])
      if names.nil?
        note_once("Transform shader=: not a name or a list of names; not applied")
        return nil
      end
      uniforms = {}
      p.each do |k, v|
        next unless Renpy::Shader.input?(k)
        f = Renpy::Shader.value(k, v)
        f.nil? ? note_once("Transform #{k}=: not a number, tuple, colour or image; not applied") : uniforms[k] = f
      end
      Renpy::Shader.effect(names, uniforms)
    end

    def self.note_once(msg)
      @noted = {} if @noted.nil?
      return if @noted.key?(msg)
      @noted[msg] = true
      $stderr.puts "[RENPY-PY] #{msg}"
    end

    # ---- Render and canvas methods

    RENDER_METHODS = %w[blit subpixel_blit absolute_blit fill get_size canvas place zoom subsurface add_focus depends_on
                        add_shader add_uniform add_property].freeze
    CANVAS_METHODS = %w[rect polygon circle ellipse arc line lines aaline aalines get_surface].freeze
    DISP_METHODS = %w[render event visit visit_all get_placement place per_interact update set_text set_child take_state
                      take_execution_state add].freeze

    def self.want_render(v, what)
      raise ExprError, "TypeError: #{what} needs a Render" unless v.is_a?(PyNative) && v.kind == :render
      v
    end

    def self.render_method(r, meth, args, kw = {}, store = nil)
      d = r.data
      case meth
      when "blit", "subpixel_blit", "absolute_blit"
        Expr.want_args(meth, args, 1, 5)
        want_render(args[0], meth)
        pos = args[1] || kw["pos"]
        raise ExprError, "TypeError: blit position must be (x, y)" unless pos.is_a?(Array) && pos.size == 2
        x = Expr.num(pos[0])
        y = Expr.num(pos[1])
        d[:blits].push(meth == "blit" ? [args[0], x.round, y.round] : [args[0], x, y])
        nil
      when "fill"
        Expr.want_args(meth, args, 1, 1)
        color = color_text(args[0])
        # Over what is there already: Ren'Py's fill blits a Solid.
        if d[:blits].empty?
          d[:fill] = color
        else
          d[:blits].push([new_render(d[:w], d[:h], fill: color), 0, 0])
        end
        nil
      when "get_size" then [d[:w], d[:h]]
      when "canvas"
        c = new_render(d[:w], d[:h], canvas: [])
        d[:blits].push([c, 0, 0])
        PyNative.new(:canvas, { render: c, ops: c.data[:canvas] })
      when "place"
        raise ExprError, "place() needs a displayable" if args.empty?
        st = args[5] || kw["st"] || 0
        at = args[6] || kw["at"] || st
        w = args[3] || kw["width"] || d[:w]
        h = args[4] || kw["height"] || d[:h]
        child = args[0]
        cr = args[7] || kw["render"] || render(child, w, h, st, store || PyRef.store || {}, at)
        x, y = place_at(placement(child), cr.data[:w], cr.data[:h], w, h)
        d[:blits].push([want_render(cr, meth), x + (args[1] || kw["x"] || 0), y + (args[2] || kw["y"] || 0)])
        nil
      when "zoom"
        Expr.want_args(meth, args, 2, 2)
        z = d[:zoom] || [1.0, 1.0]
        d[:zoom] = [z[0] * Expr.num(args[0]), z[1] * Expr.num(args[1])]
        nil
      when "subsurface"
        q = args[0]
        raise ExprError, "TypeError: subsurface needs (x, y, width, height)" unless q.is_a?(Array) && q.size == 4
        new_render(q[2], q[3], clip: true, blits: [[r, -q[0], -q[1]]])
      when "add_shader"
        Expr.want_args(meth, args, 1, 1)
        names = Renpy::Shader.names(args[0])
        raise ExprError, "TypeError: add_shader() needs a shader's name" if names.nil?
        d[:shaders] = (d[:shaders] || []) + names
        nil
      when "add_uniform"
        Expr.want_args(meth, args, 2, 2)
        d[:uniforms] = {} if d[:uniforms].nil?
        take_input(d[:uniforms], args[0].to_s, args[1], "Render.add_uniform")
      when "add_property"
        Expr.want_args(meth, args, 2, 2)
        d[:uniforms] = {} if d[:uniforms].nil?
        take_input(d[:uniforms], gl_name(args[0]), args[1], "Render.add_property")
      else nil # add_focus, depends_on
      end
    end

    # A colour Python gives (a string or an (r, g, b[, a]) tuple) as "#rrggbbaa".
    def self.color_text(v)
      return v if v.is_a?(String)
      raise ExprError, "TypeError: #{Expr.repr(v)} is not a color" unless v.is_a?(Array) && (v.size == 3 || v.size == 4)
      "#" + v.map { |n| Expr.num(n).round.to_s(16).rjust(2, "0") }.join
    end

    def self.canvas_method(c, meth, args, kw)
      # Ren'Py's own pygame raises "Not implemented." for arcs too.
      raise UnsupportedCall, "canvas().arc() not supported" if meth == "arc"
      if meth == "get_surface"
        note_once("canvas().get_surface(): pygame surfaces are not modelled")
        raise UnsupportedCall, "canvas().get_surface() not supported"
      end
      width = kw["width"]
      a = args.dup
      a[0] = color_text(a[0])
      kw.each { |k, _v| note_once("canvas().#{meth}() #{k}=: not applied") unless k == "width" }
      c.data[:ops].push([meth, a, width])
      nil
    end

    MODEL_METHODS = %w[grid_mesh texture child shader uniform property].freeze

    # A GL property's name as a transform spells it.
    def self.gl_name(name)
      name.to_s.start_with?("gl_") ? name.to_s : "gl_#{name}"
    end

    # One input of a shader into a Render's or Model's table of them.
    def self.take_input(table, name, v, what)
      return nil if Renpy::Shader::MOOT.include?(name)
      f = Renpy::Shader.input?(name) ? Renpy::Shader.value(name, v) : nil
      f.nil? ? note_once("#{what}(#{name}): not applied") : table[name] = f
      nil
    end

    # Each returns the Model, so calls chain.
    def self.model_method(v, meth, args, kw)
      d = v.data
      case meth
      when "grid_mesh"
        Expr.want_args(meth, args, 2, 2)
        raise ExprError, "The width and height of a grid_mesh must be >= 2." if args.any? { |n| Expr.num(n) < 2 }
        d[:uniforms]["mesh"] = args.map { |n| n.to_f }
      when "texture", "child"
        Expr.want_args(meth, args, 1, 6)
        d[:parts].push([to_displayable(args[0]), nil])
        d[:fits].push(Expr.truthy?(kw["fit"] || args[meth == "child" ? 1 : 3]))
        wrap = kw["texture_wrap"] || (meth == "child" ? nil : args[4])
        take_input(d[:uniforms], "gl_texture_wrap_tex#{d[:parts].size - 1}", wrap, "Model.texture") unless wrap.nil?
        note_once("Model.texture(premultiply=False): not applied") if kw["premultiply"] == false
      when "shader"
        names = Renpy::Shader.names(args[0])
        raise ExprError, "TypeError: shader() needs a shader's name" if names.nil?
        d[:shaders] += names
      else
        Expr.want_args(meth, args, 2, 2)
        take_input(d[:uniforms], meth == "property" ? gl_name(args[0]) : args[0].to_s, args[1], "Model.#{meth}")
      end
      v
    end

    def self.disp_method(v, meth, args, kw, store)
      d = v.data
      return model_method(v, meth, args, kw) if d[:type] == "Model" && MODEL_METHODS.include?(meth)
      case meth
      when "render" then render(v, args[0], args[1], args[2] || 0, store, args[3])
      when "event" then forward_event(v, args, store)
      when "visit" then children(v)
      when "visit_all"
        children(v).each { |c| Python.call_value(args[0], [c], [], store) }
        Python.call_value(args[0], [v], [], store)
        nil
      when "get_placement" then placement(v) + [false]
      when "place"
        # place(dest, x, y, width, height, surf)
        render_method(args[0], "place", [v, args[1], args[2], args[3], args[4], 0, 0, args[5]], {}, store)
      when "set_text" then d[:text] = args[0]
      when "set_child" then d[:child] = to_displayable(args[0])
      when "add" then d[:parts].push([to_displayable(args[0]), nil]) unless d[:parts].nil?
      end
      nil unless %w[render event visit get_placement].include?(meth)
    end

    # A wrapper's event goes to what it holds, topmost first.
    def self.forward_event(v, args, store)
      children(v).reverse.each do |c|
        next unless live?(c)
        r = c.is_a?(PyNative) ? forward_event(c, args, store) : Python.call_value(Python.getattr(c, "event"), args, [], store)
        return r unless r.nil?
      end
      nil
    end

    # renpy.Displayable's own methods; self is args[0].
    def self.base_displayable(meth, args, kw, store)
      obj = args[0]
      case meth
      when "__init__"
        return nil unless obj.is_a?(PyInstance)
        if obj.cls.subclass_of?(base_class(TRANSITION_BASE)) && (args.size > 1 || kw.key?("delay"))
          obj.attrs["delay"] = args.size > 1 ? args[1] : kw["delay"]
          obj.attrs["events"] = true
        end
        obj.attrs["_place"] = split_props(kw)[0]
        nil
      when "visit" then []
      when "visit_all"
        Python.call_value(Python.getattr(obj, "visit"), [], [], store).each { |c| Python.call_value(args[1], [c], [], store) unless c.nil? }
        Python.call_value(args[1], [obj], [], store)
        nil
      when "get_placement" then placement(obj) + [false]
      when "place" then render_method(args[1], "place", [obj, args[2], args[3], args[4], args[5], 0, 0, args[6]], {}, store)
      when "focusable" then true
      when "is_focused" then false
      when "render" then raise ExprError, "NotImplementedError: renpy.Displayable.render"
      end
    end

    # ---- redraws, timeouts and events

    # renpy.redraw(d, when) and renpy.timeout(n): what is asked for while a
    # displayable renders or handles an event is its own (take_redraws).
    def self.note_redraw(d, secs)
      @redraws.push([d, secs])
      nil
    end

    def self.note_timeout(secs)
      @timeout_in = secs if @timeout_in.nil? || secs < @timeout_in
      nil
    end

    def self.take_redraws
      r = @redraws
      @redraws = []
      r
    end

    # The soonest redraw asked for since the last call, or nil.
    def self.take_redraw
      take_redraws.map { |_d, secs| secs }.min
    end

    def self.take_timeout
      t = @timeout_in
      @timeout_in = nil
      t
    end

    # This frame's input as pygame events (type and fields; pos is set per
    # displayable): the pointer's, the keys the runtime reads, typed text.
    def self.frame_events
      out = []
      ptr = RenpyVN::Pointer
      out.push({ "type" => PYGAME["MOUSEMOTION"], "rel" => ptr.rel, "buttons" => [ptr.down? ? 1 : 0, 0, 0] }) if ptr.moved?
      out.push({ "type" => PYGAME["MOUSEBUTTONDOWN"], "button" => 1 }) if ptr.click?
      out.push({ "type" => PYGAME["MOUSEBUTTONUP"], "button" => 1 }) if ptr.up?
      wheel = RGSS::Input.scroll_y
      out.push({ "type" => PYGAME["MOUSEBUTTONDOWN"], "button" => wheel > 0 ? 4 : 5 }) if wheel != 0
      key_events(out)
      out
    end

    def self.key_events(out)
      @held = {} if @held.nil?
      text = RGSS::Input.text
      i = RGSS::Input
      [[i::UP, "K_UP"], [i::DOWN, "K_DOWN"], [i::LEFT, "K_LEFT"], [i::RIGHT, "K_RIGHT"], [i::C, "K_RETURN"],
       [i::B, "K_ESCAPE"], [i::SHIFT, "K_LSHIFT"], [i::CTRL, "K_LCTRL"]].each do |key, name|
        down = i.press?(key)
        # A space confirms as Enter does; the typed text tells them apart.
        name = "K_SPACE" if key == i::C && (text == " " || @held[key] == "K_SPACE")
        if i.trigger?(key)
          out.push({ "type" => PYGAME["KEYDOWN"], "key" => KEYS[name], "unicode" => name == "K_SPACE" ? " " : "", "mod" => 0,
                     "repeat" => false })
          @held[key] = name
        elsif down && i.repeat?(key)
          out.push({ "type" => PYGAME["KEYDOWN"], "key" => KEYS[name], "unicode" => "", "mod" => 0, "repeat" => true })
        elsif !down && @held.key?(key)
          out.push({ "type" => PYGAME["KEYUP"], "key" => KEYS[@held[key]], "mod" => 0 })
          @held.delete(key)
        end
      end
      text.each_char do |c|
        next if c == " " || c == "\n" || c == "\r"
        num = c == "\b" ? 8 : c.downcase.ord
        out.push({ "type" => PYGAME["KEYDOWN"], "key" => num, "unicode" => c == "\b" ? "" : c, "mod" => 0, "repeat" => false })
      end
    end

    # One event to one displayable at (ox, oy): [:none], [:ignore] (it
    # raised renpy.IgnoreEvent) or [:end, value].
    def self.send_event(obj, ev, ox, oy, st, scope)
      x = RenpyVN::Pointer.x - ox
      y = RenpyVN::Pointer.y - oy
      e = ev.dup
      e["pos"] = [RenpyVN::Pointer.x, RenpyVN::Pointer.y]
      native = PyNative.new(:event, e)
      name = obj.is_a?(PyInstance) ? "#{obj.cls.name}.event" : "event"
      ok, r = screen_call(Python.getattr(obj, "event"), [native, x, y, st], scope, name)
      return [:none] if !ok || r.nil?
      r == :ignore ? [:ignore] : [:end, r]
    end

    # d's Render with failures logged; nil then.
    def self.safe_render(d, w, h, st, scope)
      task = PyTask.new([], scope, lambda { |text, sc| @hook.nil? ? nil : @hook.call(text, sc) })
      outer = Python.state
      Python.restore_state([nil, nil, nil, nil, task])
      begin
        render(d, w, h, st, scope)
      rescue ExprError, TypeError, ArgumentError, NoMethodError, RangeError => e
        $stderr.puts "[RENPY-PY] #{d.is_a?(PyInstance) ? d.cls.name : type_name(d)}: render failed: #{e.message}"
        nil
      ensure
        Python.restore_state(outer)
      end
    end

    # per_interact on d and what its visit() names, as Ren'Py does at the
    # start of an interaction.
    def self.interact(d, scope, depth = 0)
      return if depth > 8
      if d.is_a?(PyNative)
        children(d).each { |c| interact(c, scope, depth + 1) }
        return
      end
      return unless subclass?(d, "renpy.Displayable")
      # The base class's do nothing: only a game's own are worth a call.
      if own_method?(d, "visit")
        ok, kids = screen_call(Python.getattr(d, "visit"), [], scope, "#{d.cls.name}.visit")
        kids.each { |c| interact(c, scope, depth + 1) unless c.nil? } if ok && kids.is_a?(Array)
      end
      screen_call(Python.getattr(d, "per_interact"), [], scope, "#{d.cls.name}.per_interact") if own_method?(d, "per_interact")
    end

    def self.own_method?(obj, name)
      found, f = obj.cls.find(name)
      found && f.is_a?(PyFunc) && f.builtin.nil?
    end

    # ---- transitions written in Python

    # A `with` value (what a name or an expression gave) as a spec: a
    # transition, None, {"master": t}, or a callable taking old_widget and
    # new_widget and returning a displayable with a delay. nil when none.
    def self.transition_value(v, src, defs, store)
      if v.is_a?(PyRef)
        return v.character? ? nil : Renpy.transition_spec(v.src, defs)
      elsif v.is_a?(Hash)
        layer = v.key?("master") ? "master" : v.keys[0]
        return nil if layer.nil?
        spec = v[layer].nil? ? { kind: "none" } : transition_value(v[layer], src, defs, store)
        return spec if spec.nil?
        # Dissolve and Fade of the master layer run under the screens (run_transition).
        return spec.merge(layer: "master") if layer == "master" && %w[dissolve fade none].include?(spec[:kind])
        return spec.merge(approx: "layer transitions: the #{layer} layer's runs on the whole screen")
      end
      return nil unless Python.callable?(v)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      old = disp("Bitmap", { w: w, h: h, bitmap: nil })
      new = disp("Bitmap", { w: w, h: h, bitmap: nil })
      ok, d = screen_call(v, [], store, src, [["old_widget", old], ["new_widget", new]])
      return nil unless ok
      unless displayable?(d)
        $stderr.puts "[RENPY-WITH] #{src}: gave #{Expr.type_name(d)}, not a displayable"
        return nil
      end
      delay = transition_delay(d)
      { kind: "widget", frames: (delay * TRANSITION_FPS).round, obj: d, old: old, new: new, name: src }
    end

    def self.transition_delay(d)
      v = d.is_a?(PyInstance) ? d.attrs["delay"] : (d.is_a?(PyNative) && d.kind == :disp ? d.data[:delay] : nil)
      if v.nil? && d.is_a?(PyInstance)
        found, x = d.cls.find("delay")
        v = x if found
      end
      v.is_a?(Numeric) ? v.to_f : 0.0
    end
  end
end

class RenpyVN
  # b scaled to w x h onto out, a clear bitmap of that size: smoothly, as
  # Ren'Py does, or by whole pixels.
  def self.scale_onto(out, b, w, h, crisp)
    out._warp_blt(b, 0, 0, b.width, b.height, b.width / w.to_f, 0.0, 0.0, 0.0, b.height / h.to_f, 0.0, 0.0, 0.0, 1.0, 0.5, 2.0, crisp)
    out
  end

  # Draws Renders and whole-picture transitions onto bitmaps. load turns an
  # image's source text (a file, an image name) into a bitmap or nil; the
  # painter keeps those, and gives their sizes to renpy.render.
  class Painter
    TEXT_KEPT = 64
    TURNED_KEPT = 24
    # How far the viewer stands from a turning screen (config.perspective).
    PERSPECTIVE = 1000.0

    def initialize(project, load)
      @project = project
      @load = load
      @images = {}
      @texts = {}
      @turned = {}
      @plates = {}
      @temps = []
    end

    def dispose
      [@images, @texts, @turned, @plates].each { |h| h.each_value { |b| b.dispose unless b.nil? } }
      @images = {}
      @texts = {}
      @turned = {}
      @plates = {}
      drop_temps
    end

    def image(src)
      @images[src] = @load.call(src) unless @images.key?(src)
      @images[src]
    end

    def image_size(src)
      b = image(src)
      b.nil? ? [0, 0] : [b.width, b.height]
    end

    # ---- drawing a Render

    # r onto dst with its top-left at x, y.
    def paint(dst, r, x = 0, y = 0)
      @whole = r
      crisp = crisp_default
      if crisp || Painter.space?(r)
        put_space(dst, r, View.new(Renpy::Model.place(Renpy::Stage.offset(x, y, 0)), crisp), 255, nil)
      else
        put(dst, r, x, y, 1.0, 1.0, 255, nil)
      end
      drop_temps
    end

    # r, stood in the space of a layer, onto a screen-sized dst less the
    # (x, y) of its corner. place: as Model.place gives it.
    def paint_space(dst, r, place, cull, x, y)
      @whole = r
      place = place.merge({ proj: Renpy::Stage.mul(Renpy::Stage.offset(-x, -y, 0), place[:proj]) })
      v = View.new(place, crisp_default)
      v.cull = cull
      put_space(dst, r, v, 255, nil)
      drop_temps
    end

    # Whether r holds what put_space draws: a picture stood in 3D or one
    # scaled by its nearest pixels.
    def self.space?(r)
      d = r.data
      !d[:stand].nil? || !d[:nearest].nil? || d[:blits].any? { |b| space?(b[0]) }
    end

    def self.stands?(r)
      !r.data[:stand].nil? || r.data[:blits].any? { |b| stands?(b[0]) }
    end

    # What a Render draws besides the Renders put into it.
    DRAWN = %i[fill image bitmap text canvas frame transition mesh].freeze

    # Where r's pictures land through m, [x * w, y * w, w] each.
    def self.spread(r, m, out = [])
      d = r.data
      stage = Renpy::Stage
      if !d[:model].nil?
        box = Renpy::Model.box(d[:model])
        Renpy::Model.corners(box).each { |c| q = Renpy::Model.moved(m, c); out.push([q[0], q[1], q[3]]) } unless box.nil?
      elsif d[:blits].empty? || DRAWN.any? { |k| !d[k].nil? }
        [[0, 0], [d[:w], 0], [d[:w], d[:h]], [0, d[:h]]].each { |x, y| q = Renpy::Model.moved(m, [x, y, 0]); out.push([q[0], q[1], q[3]]) }
      end
      own = inner(d)
      m = stage.mul(m, own) unless own.nil?
      d[:blits].each { |child, x, y| spread(child, stage.mul(m, stage.offset(x, y, 0)), out) }
      out
    end

    # Whether r holds a model whose shader reads the clock.
    def self.ticking?(r)
      d = r.data
      (!d[:model].nil? && Renpy::Model.ticking?(d[:model])) || d[:blits].any? { |b| ticking?(b[0]) }
    end

    # The matrix a Render puts its children through, nil for none.
    def self.inner(d)
      stage = Renpy::Stage
      return d[:stand][0] unless d[:stand].nil?
      return stage.about(stage.rotate(0, 0, d[:rotate]), d[:w] / 2.0, d[:h] / 2.0) unless d[:rotate].nil?
      z = d[:zoom]
      return nil if z.nil?
      stage.mul(stage.offset(z[0] < 0 ? d[:w] : 0, z[1] < 0 ? d[:h] : 0, 0), stage.scale(z[0], z[1], 1))
    end

    # What put_space draws through: the matrix to [x * w, y * w, z, w], the
    # same before the projection, the lens (nil: none, so only what lies
    # within a pixel of the screen's plane shows), the side culled away and
    # whether pixels are taken whole.
    class View
      attr_reader :m, :place
      attr_accessor :cull, :crisp

      def initialize(place, crisp)
        @place = place
        @m = Renpy::Stage.mul(place[:proj], Renpy::Stage.mul(place[:view], place[:model]))
        @cull = nil
        @crisp = crisp
      end

      def lens
        @place[:lens]
      end

      def through(own, lens = nil)
        model = own.nil? ? @place[:model] : Renpy::Stage.mul(@place[:model], own)
        out = View.new(@place.merge({ model: model, lens: lens || @place[:lens] }), @crisp)
        out.cull = @cull
        out
      end
    end

    # from into dst, the same size, through sh (Shader.effect); false, and
    # dst as it was, when it cannot run.
    def shade(dst, from, sh)
      ok = run_shader(dst, from, sh)
      drop_temps
      ok
    end

    # r alone on a new w x h bitmap.
    def picture(r, w, h)
      b = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
      paint(b, r)
      b
    end

    # config.nearest_neighbor: pictures are scaled by whole pixels.
    def crisp_default
      Renpy::Expr.truthy?((Renpy::PyRef.store || {})["config.nearest_neighbor"])
    end

    private

    def drop_temps
      @temps.each(&:dispose)
      @temps = []
    end

    # A scratch bitmap that lives until the paint in progress is done.
    def temp(w, h)
      b = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
      @temps.push(b)
      b
    end

    # clip: [x, y, right, bottom] in dst's pixels, or nil.
    def put(dst, r, x, y, zx, zy, alpha, clip)
      d = r.data
      alpha = alpha * d[:alpha] / 255 unless d[:alpha].nil?
      return if alpha <= 0
      return put_blended(dst, r) { |out, own| put(out, own, x, y, zx, zy, alpha, clip) } if blended?(r)
      if d[:clip]
        box = [x.round, y.round, (x + d[:w] * zx).round, (y + d[:h] * zy).round]
        clip = clip.nil? ? box : [greater(clip[0], box[0]), greater(clip[1], box[1]), lesser(clip[2], box[2]), lesser(clip[3], box[3])]
        return if clip[2] <= clip[0] || clip[3] <= clip[1]
      end
      sh = d[:shaders].nil? ? nil : Renpy::Shader.effect(d[:shaders], d[:uniforms] || {})
      return put_body(dst, d, x, y, zx, zy, alpha, clip) if sh.nil?
      w = (d[:w] * zx).round
      h = (d[:h] * zy).round
      return if w < 1 || h < 1
      flat = temp(w, h)
      put_body(flat, d, 0, 0, zx, zy, 255, nil)
      put_effect(dst, flat, [nil, 0.0, sh], x, y, alpha, clip)
    end

    # A Render without the shader Render.add_shader gave it.
    def put_body(dst, d, x, y, zx, zy, alpha, clip)
      return put_mesh(dst, d, x, y, zx, zy, alpha, clip) unless d[:mesh].nil? && d[:model].nil?
      return put_turned(dst, d, x, y, zx, zy, alpha, clip) unless d[:rotate].nil?
      return put_matrixed(dst, d, x, y, zx, zy, alpha, clip) unless d[:matrix].nil?
      unless d[:stand].nil?
        m = Renpy::Stage.mul(Renpy::Stage.offset(x, y, 0), Renpy::Stage.scale(zx, zy, 1))
        return put_space(dst, Renpy::PyNative.new(:render, d.reject { |k, _| k == :alpha }), View.new(Renpy::Model.place(m), crisp_default), alpha, clip)
      end
      z = d[:zoom]
      return put_mirrored(dst, d, x, y, zx, zy, alpha, clip) if !z.nil? && (z[0] < 0 || z[1] < 0)
      put_box(dst, x, y, d[:w] * zx, d[:h] * zy, d[:fill], alpha, clip) unless d[:fill].nil?
      own = own_bitmap(d)
      put_bitmap(dst, own, x, y, zx, zy, alpha, clip) unless own.nil?
      unless z.nil?
        zx *= z[0]
        zy *= z[1]
      end
      d[:blits].each { |child, bx, by| put(dst, child, x + bx * zx, y + by * zy, zx, zy, alpha, clip) }
    end

    def greater(a, b)
      a > b ? a : b
    end

    def lesser(a, b)
      a < b ? a : b
    end

    # What a Render draws itself, under the Renders put into it.
    def own_bitmap(d)
      if !d[:image].nil?
        image(d[:image])
      elsif d.key?(:bitmap)
        d[:bitmap]
      elsif !d[:text].nil?
        text_bitmap(d[:text], d[:wrap])
      elsif !d[:canvas].nil?
        d[:canvas].empty? ? nil : canvas_bitmap(d)
      elsif !d[:frame].nil?
        frame_bitmap(d)
      elsif !d[:transition].nil?
        transition_bitmap(d)
      end
    end

    def put_box(dst, x, y, w, h, color, alpha, clip)
      rgba = Renpy.style_rgba(color)
      return if rgba.nil?
      x0 = x.round
      y0 = y.round
      x1 = (x + w).round
      y1 = (y + h).round
      unless clip.nil?
        x0 = greater(x0, clip[0])
        y0 = greater(y0, clip[1])
        x1 = lesser(x1, clip[2])
        y1 = lesser(y1, clip[3])
      end
      return if x1 <= x0 || y1 <= y0
      if alpha == 255 && rgba[3] == 255
        dst.fill_rect(x0, y0, x1 - x0, y1 - y0, RGSS::Color.new(rgba[0], rgba[1], rgba[2], 255))
        return
      end
      # fill_rect replaces; a blend needs a blit of the colour.
      dst.stretch_blt(RGSS::Rect.new(x0, y0, x1 - x0, y1 - y0), plate(rgba), RGSS::Rect.new(0, 0, 8, 8), alpha)
    end

    def plate(rgba)
      key = rgba.join(",")
      b = @plates[key]
      if b.nil?
        b = RGSS::Bitmap.new(8, 8)
        b.fill_rect(0, 0, 8, 8, RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3]))
        @plates[key] = b
      end
      b
    end

    def put_bitmap(dst, b, x, y, zx, zy, alpha, clip)
      x0 = x.round
      y0 = y.round
      w = b.width
      h = b.height
      dw = zx == 1.0 ? w : (x + w * zx).round - x0
      dh = zy == 1.0 ? h : (y + h * zy).round - y0
      return if dw < 1 || dh < 1
      cx0 = 0
      cy0 = 0
      cx1 = dw
      cy1 = dh
      unless clip.nil?
        cx0 = greater(0, clip[0] - x0)
        cy0 = greater(0, clip[1] - y0)
        cx1 = lesser(dw, clip[2] - x0)
        cy1 = lesser(dh, clip[3] - y0)
        return if cx1 <= cx0 || cy1 <= cy0
      end
      if dw == w && dh == h
        dst.blt(x0 + cx0, y0 + cy0, b, RGSS::Rect.new(cx0, cy0, cx1 - cx0, cy1 - cy0), alpha)
      else
        whole = RenpyVN.scale_onto(temp(dw, dh), b, dw, dh, crisp_default)
        dst.blt(x0 + cx0, y0 + cy0, whole, RGSS::Rect.new(cx0, cy0, cx1 - cx0, cy1 - cy0), alpha)
      end
    end

    # A negative zoom: drawn straight, then turned over.
    def put_mirrored(dst, d, x, y, zx, zy, alpha, clip)
      w = (d[:w] * zx).round
      h = (d[:h] * zy).round
      return if w < 1 || h < 1
      b = temp(w, h)
      z = d[:zoom]
      d[:blits].each { |child, bx, by| put(b, child, bx * zx, by * zy, zx * z[0].abs, zy * z[1].abs, 255, nil) }
      put_bitmap(dst, mirrored(b, z[0] < 0, z[1] < 0), x, y, 1.0, 1.0, alpha, clip)
    end

    # b turned over a column (row) at a time: Bitmap has no flipped blit.
    def mirrored(b, horiz, vert)
      w = b.width
      h = b.height
      if horiz
        out = temp(w, h)
        w.times { |i| out.blt(w - 1 - i, 0, b, RGSS::Rect.new(i, 0, 1, h)) }
        b = out
      end
      if vert
        out = temp(w, h)
        h.times { |i| out.blt(0, h - 1 - i, b, RGSS::Rect.new(0, i, w, 1)) }
        b = out
      end
      b
    end

    # A Render under [colour matrix, blur]: its child drawn flat, blurred and
    # then put through the matrix.
    def put_matrixed(dst, d, x, y, zx, zy, alpha, clip)
      w = (d[:w] * zx).round
      h = (d[:h] * zy).round
      return if w < 1 || h < 1
      flat = temp(w, h)
      put(flat, d[:blits][0][0], 0, 0, zx, zy, 255, nil)
      put_effect(dst, flat, d[:matrix], x, y, alpha, clip)
    end

    # flat onto dst through m, [matrix, blur, Shader.effect].
    def put_effect(dst, flat, m, x, y, alpha, clip)
      w = flat.width
      h = flat.height
      out = temp(w, h)
      from = flat
      if m[1] > 0
        out._blur_blt(flat, m[1])
        from = out
      end
      sh = m[2]
      unless sh.nil?
        from = out if run_shader(out, from, sh)
      end
      out._matrix_blt(from, *m[0]) unless m[0].nil?
      put_bitmap(dst, m[0].nil? ? from : out, x, y, 1.0, 1.0, alpha, clip)
    end

    def run_shader(dst, from, sh)
      sizes = { "tex0" => [from.width, from.height] }
      textures = []
      sh[4].each do |name, v|
        b = texture(v)
        next if b.nil?
        textures.push(name, b)
        sizes[name] = [b.width, b.height]
      end
      return true if dst._shader_blt(from, sh[0], sh[1], Renpy::Shader.standard(sh, sizes), textures)
      Renpy::PyLib.note_once("a shader did not run (no GL here, or it does not build); drawn without")
      false
    end

    # The picture a sampler reads: an image's name, a displayable or a
    # Render. What it asks to be redrawn for is not the asker's.
    def texture(v)
      py = Renpy::PyLib
      unless v.is_a?(Renpy::PyNative) && v.kind == :render
        asked = py.take_redraws
        v = py.safe_render(py.to_displayable(v), RGSS::Graphics.width, RGSS::Graphics.height, Renpy::Shader.time, Renpy::PyRef.store || {})
        py.take_redraws
        asked.each { |d, secs| py.note_redraw(d, secs) }
      end
      return nil if v.nil?
      d = v.data
      return image(d[:image]) if !d[:image].nil? && d[:blits].empty? && d[:shaders].nil?
      b = temp(d[:w].round, d[:h].round)
      put(b, v, 0, 0, 1.0, 1.0, 255, nil)
      b
    end

    # Whether r blends with what is under it in the same picture; what the
    # picture shows whole blends as a sprite.
    def blended?(r)
      !r.data[:add].nil? && !r.equal?(@whole)
    end

    # What the block draws of r, given without its blending and opacity, on
    # dst by r's blending.
    def put_blended(dst, r)
      out = temp(dst.width, dst.height)
      yield out, Renpy::PyNative.new(:render, r.data.reject { |k, _| k == :add || k == :alpha })
      dst._blend_blt(0, 0, out, 255, r.data[:add])
    end

    # r through v onto dst: what stands in 3D inside it goes through its own
    # matrix and all those around it at once, so no box cuts it.
    def put_space(dst, r, v, alpha, clip)
      d = r.data
      alpha = alpha * d[:alpha] / 255 unless d[:alpha].nil?
      return if alpha <= 0
      return put_blended(dst, r) { |out, own| put_space(out, own, v, alpha, clip) } if blended?(r)
      unless d[:nearest].nil? && d[:cull].nil?
        v = v.through(nil)
        v.crisp = d[:nearest] unless d[:nearest].nil?
        v.cull = d[:cull] unless d[:cull].nil?
      end
      d = d.reject { |k, _| %i[alpha nearest cull add].include?(k) }
      r = Renpy::PyNative.new(:render, d)
      return put_space_model(dst, d[:model], v, alpha, clip) unless d[:model].nil?
      # What needs its picture whole, or is one: drawn flat, then put.
      m = d[:matrix]
      flat = !d[:mesh].nil? || !d[:shaders].nil? || (!m.nil? && (m[1] > 0 || !m[2].nil?))
      flat = true if d[:blits].empty?
      return put_plane(dst, r, v, alpha, clip) if flat
      unless m.nil?
        out = temp(dst.width, dst.height)
        put_space(out, d[:blits][0][0], v, 255, clip)
        done = temp(dst.width, dst.height)
        done._matrix_blt(out, *m[0])
        put_bitmap(dst, done, 0, 0, 1.0, 1.0, alpha, nil)
        return
      end
      if d[:clip]
        box = space_box(d, v)
        return put_plane(dst, r, v, alpha, clip) if box.nil?
        clip = clip.nil? ? box : [greater(clip[0], box[0]), greater(clip[1], box[1]), lesser(clip[2], box[2]), lesser(clip[3], box[3])]
        return if clip[2] <= clip[0] || clip[3] <= clip[1]
      end
      own = d.reject { |k, _| k == :stand || k == :zoom || k == :rotate }
      own[:blits] = []
      put_plane(dst, Renpy::PyNative.new(:render, own), v, alpha, clip) if !d[:fill].nil? || !own_bitmap(d).nil?
      v = v.through(Painter.inner(d), d[:stand].nil? ? nil : d[:stand][1])
      d[:blits].each { |child, x, y| put_space(dst, child, x == 0 && y == 0 ? v : v.through(Renpy::Stage.offset(x, y, 0)), alpha, clip) }
    end

    # The box of d on the screen, nil when v turns or tilts it.
    def space_box(d, v)
      map = Renpy::Stage.plane(v.m, UNMOVED)
      up = Renpy::Stage.upright(map, d[:w], d[:h])
      return nil if up.nil? || up[2].abs > 0.01 || up[3]
      x, y, k = Renpy::Stage.point(map, 0, 0)
      x /= k
      y /= k
      [x.round, y.round, (x + d[:w] * up[0]).round, (y + d[:h] * up[1]).round]
    end

    UNMOVED = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0].freeze

    # A Render drawn flat and then seen through v.
    def put_plane(dst, r, v, alpha, clip)
      d = r.data
      stage = Renpy::Stage
      w = d[:w].round
      h = d[:h].round
      src = d[:blits].empty? && d[:fill].nil? && d[:shaders].nil? && d[:mesh].nil? ? own_bitmap(d) : nil
      w, h = [src.width, src.height] unless src.nil?
      return if w < 1 || h < 1
      map = stage.plane(v.m, UNMOVED)
      return if stage.culled?(v.cull, map)
      near, far = stage.range(v.lens)
      z = stage.heights(v.m, UNMOVED)
      # Tilted with no lens, a picture only looks upright.
      box = v.lens.nil? && z.any? { |n| n.abs > 1e-6 } ? nil : space_box(d, v)
      if !box.nil? && !v.crisp && !Painter.space?(r)
        return if map[8] < near || map[8] > far
        x, y, k = stage.point(map, 0, 0)
        up = stage.upright(map, w, h)
        return put(dst, r, x / k, y / k, up[0], up[1], alpha, clip)
      end
      l, t, right, b = stage.reach(map, w, h, near, dst.width, dst.height)
      unless clip.nil?
        l = greater(l, clip[0])
        t = greater(t, clip[1])
        right = lesser(right, clip[2])
        b = lesser(b, clip[3])
      end
      inv = right <= l || b <= t ? nil : stage.inverse(map)
      return if inv.nil?
      if src.nil?
        src = temp(w, h)
        Painter.space?(r) || v.crisp ? put_flat_space(src, d, v.crisp) : put(src, r, 0, 0, 1.0, 1.0, 255, nil)
      end
      out = temp(right - l, b - t)
      from = stage.from(inv, l, t)
      depth = v.lens.nil? ? stage.depth_row(z, from) : []
      out._warp_blt(src, 0, 0, w, h, *from, near, far, v.crisp, *depth)
      dst.blt(l, t, out, RGSS::Rect.new(0, 0, right - l, b - t), alpha)
    end

    # d on a bitmap of its own box, what is inside it by put_space.
    def put_flat_space(src, d, crisp)
      inside = View.new(Renpy::Model.place(Renpy::Stage::IDENTITY), crisp)
      fx = d[:matrix] || (d[:shaders].nil? ? nil : [nil, 0.0, Renpy::Shader.effect(d[:shaders], d[:uniforms] || {})])
      if fx.nil?
        return put_body(src, d, 0, 0, 1.0, 1.0, 255, nil) if !d[:mesh].nil? || d[:blits].empty?
        return put_space(src, Renpy::PyNative.new(:render, d), inside, 255, nil)
      end
      flat = temp(src.width, src.height)
      plain = d.reject { |k, _| k == :matrix || k == :shaders || k == :uniforms }
      put_space(flat, Renpy::PyNative.new(:render, plain), inside, 255, nil)
      put_effect(src, flat, fx, 0, 0, 255, nil)
    end

    def put_space_model(dst, model, v, alpha, clip)
      out = temp(dst.width, dst.height)
      draw_model(out, model, v.place, [[], {}], 0, 0)
      put_bitmap(dst, out, 0, 0, 1.0, 1.0, alpha, clip)
    end

    # A turned Render: its one child drawn flat, turned about its middle and
    # put in the middle of the box. A plain picture's last angles are kept.
    def put_turned(dst, d, x, y, zx, zy, alpha, clip)
      child = d[:blits][0][0]
      cd = child.data
      w = (cd[:w] * zx).round
      h = (cd[:h] * zy).round
      return if w < 1 || h < 1
      deg = (d[:rotate] * 4).round / 4.0
      key = turned_key(cd, w, h, deg)
      b = key.nil? ? nil : @turned[key]
      if b.nil?
        flat = temp(w, h)
        put(flat, child, 0, 0, zx, zy, 255, nil)
        b = turn_bitmap(flat, deg)
        if key.nil?
          @temps.push(b)
        else
          @turned.delete(@turned.keys[0]).dispose if @turned.size >= TURNED_KEPT
          @turned[key] = b
        end
      end
      cx = x + d[:w] * zx / 2.0
      cy = y + d[:h] * zy / 2.0
      put_bitmap(dst, b, cx - b.width / 2.0, cy - b.height / 2.0, 1.0, 1.0, alpha, clip)
    end

    def turned_key(d, w, h, deg)
      d = d[:blits][0][0].data if d[:image].nil? && !d[:zoom].nil? && d[:blits].size == 1 && d[:alpha].nil?
      return nil if d[:image].nil? || !d[:blits].empty? || !d[:alpha].nil?
      "#{d[:image]}|#{w}x#{h}|#{deg}"
    end

    # src turned deg clockwise on a bitmap that holds it whole: a half turn
    # by turning it over, and the rest in three shears, each a row or a
    # column at a time.
    def turn_bitmap(src, deg)
      deg %= 360.0
      deg -= 360.0 if deg > 180.0
      if deg.abs > 90.0
        src = mirrored(src, true, true)
        deg += deg > 0 ? -180.0 : 180.0
      end
      a = deg * Math::PI / 180.0
      t = -Math.tan(a / 2.0)
      s = Math.sin(a)
      w = src.width
      h = src.height
      side = w + h + 4
      ox = (side - w) / 2
      oy = (side - h) / 2
      one = temp(side, side)
      h.times { |y| one.blt(ox + (t * (y + 0.5 - h / 2.0)).round, oy + y, src, RGSS::Rect.new(0, y, w, 1)) }
      two = temp(side, side)
      side.times { |x| two.blt(x, (s * (x + 0.5 - side / 2.0)).round, one, RGSS::Rect.new(x, 0, 1, side)) }
      bw = (w * Math.cos(a).abs + h * s.abs).ceil + 2
      bh = (w * s.abs + h * Math.cos(a).abs).ceil + 2
      left = (side - bw) / 2
      top = (side - bh) / 2
      out = RGSS::Bitmap.new(bw, bh)
      bh.times do |y|
        out.blt((t * (top + y + 0.5 - side / 2.0)).round - left, y, two, RGSS::Rect.new(0, top + y, side, 1))
      end
      out
    end

    def frame_bitmap(d)
      w = d[:w].round
      h = d[:h].round
      return nil if w < 1 || h < 1
      b = temp(w, h)
      spec = Renpy.style_background(d[:frame], Renpy::PyRef.store || {}, "")
      RenpyVN.paint(b, spec, 0, 0, w, h, lambda { |n| image(n) }) ? b : nil
    end

    def transition_bitmap(d)
      t, st, old, new = d[:transition]
      w = d[:w].round
      h = d[:h].round
      return nil if w < 1 || h < 1
      # A node per transition value, so its masks are drawn once.
      n = t[:node] ||= node(t[:spec])
      olds = temp(w, h)
      put(olds, old, 0, 0, 1.0, 1.0, 255, nil)
      news = temp(w, h)
      put(news, new, 0, 0, 1.0, 1.0, 255, nil)
      out = temp(w, h)
      f = st * Renpy::TRANSITION_FPS
      blend(out, n, f > n[:total] ? n[:total] : f, olds, news)
      out
    end

    # ---- text

    public

    # [w, h] of a Text in a width.
    def text_size(d, width)
      b = text_bitmap(d, width)
      [b.width, b.height]
    end

    private

    def text_bitmap(d, width)
      look = d[:look]
      s = d[:text]
      s = s.map { |e| Renpy::Expr.to_str(e) }.join if s.is_a?(Array)
      s = Renpy::Expr.to_str(s)
      limit = look["xsize"] || look["xmaximum"] || width
      key = "#{Renpy::Expr.repr(look)}|#{limit}|#{s}"
      b = @texts[key]
      return b unless b.nil?
      b = draw_text(s, look, limit)
      @texts.delete(@texts.keys[0]).dispose if @texts.size >= TEXT_KEPT
      @texts[key] = b
    end

    TEXT_LOOK = %w[size color font bold italic outlines text_align textalign xsize xmaximum line_spacing style antialias
                   slow layout].freeze

    def draw_text(s, look, limit)
      store = Renpy::PyRef.store || {}
      look.each_key { |k| Renpy::PyLib.note_once("Text #{k}=: not applied") unless TEXT_LOOK.include?(k) }
      s = Renpy.interpolate(s, store) if s.include?("[")
      s = Renpy.expand_text(s).select { |seg| seg[1].is_a?(Hash) }.map { |seg| seg[0] }.join
      size = look["size"] || store["gui.text_size"]
      size = 22 unless size.is_a?(Numeric)
      rgba = Renpy.style_rgba(look["color"].is_a?(Array) ? Renpy::PyLib.color_text(look["color"]) : look["color"] || "#fff")
      font = Renpy.font_path(@project, look["font"] || store["gui.text_font"])
      probe = RGSS::Bitmap.new(1, 1)
      set_font(probe.font, look, size, rgba, font)
      lines = []
      s.split("\n", -1).each { |l| wrap(probe, l, limit, lines) }
      row = (size * 1.25).ceil + (look["line_spacing"].is_a?(Numeric) ? look["line_spacing"].round : 0)
      widths = lines.map { |l| probe.text_size(l).width + 2 }
      w = widths.max || 1
      probe.dispose
      out = RGSS::Bitmap.new(w < 1 ? 1 : w, row * lines.size < 1 ? 1 : row * lines.size)
      set_font(out.font, look, size, rgba, font)
      align = look["text_align"] || look["textalign"] || 0.0
      align = 0.0 unless align.is_a?(Numeric)
      lines.each_with_index { |l, i| out.draw_text(((w - widths[i]) * align).round, i * row, widths[i] + 2, row, l) }
      out
    end

    def set_font(f, look, size, rgba, font_path = nil)
      f.path = font_path unless font_path.nil?
      f.size = size.round
      f.embolden = Renpy::Expr.truthy?(look["bold"])
      f.italic = Renpy::Expr.truthy?(look["italic"])
      f.color = RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3]) unless rgba.nil?
      ol = Renpy.style_outline(look["outlines"])
      f.outline = ol.is_a?(Array)
      f.out_color = RGSS::Color.new(ol[0], ol[1], ol[2], ol[3]) if ol.is_a?(Array)
    end

    def wrap(probe, line, limit, lines)
      if !limit.is_a?(Numeric) || limit <= 0 || probe.text_size(line).width <= limit
        lines.push(line)
        return
      end
      cur = ""
      line.split(" ").each do |word|
        more = cur.empty? ? word : "#{cur} #{word}"
        if !cur.empty? && probe.text_size(more).width > limit
          lines.push(cur)
          cur = word
        else
          cur = more
        end
      end
      lines.push(cur)
    end

    # ---- canvas

    # The canvas operations of a Render (pygame.draw's), drawn without
    # smoothing.
    def canvas_bitmap(d)
      b = temp(d[:w].ceil, d[:h].ceil)
      d[:canvas].each do |op, a, width|
        rgba = Renpy.style_rgba(a[0])
        next if rgba.nil?
        c = RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3])
        case op
        when "rect" then canvas_rect(b, c, a[1], a[2] || width || 0)
        when "polygon"
          w = a[2] || width || 0
          w > 0 ? strokes(b, c, a[1], true, w) : fill_polygon(b, c, a[1])
        when "circle" then ring(b, c, a[1][0], a[1][1], a[2], a[2], a[3] || width || 0)
        when "ellipse"
          # Ren'Py's pygame reads the rect as the middle and the radii.
          q = a[1]
          ring(b, c, q[0], q[1], q[2], q[3], a[2] || width || 0)
        when "line", "aaline" then stroke(b, c, a[1], a[2], op == "line" ? a[3] || width || 1 : 1)
        else strokes(b, c, a[2], Renpy::Expr.truthy?(a[1]), op == "lines" ? a[3] || width || 1 : 1)
        end
      end
      b
    end

    def canvas_rect(b, c, q, width)
      q = [q[0][0], q[0][1], q[1][0], q[1][1]] if q.size == 2
      x, y, w, h = q.map(&:to_i)
      if width <= 0 || width * 2 >= lesser(w, h)
        b.fill_rect(x, y, w, h, c) if w > 0 && h > 0
        return
      end
      b.fill_rect(x, y, w, width, c)
      b.fill_rect(x, y + h - width, w, width, c)
      b.fill_rect(x, y + width, width, h - 2 * width, c)
      b.fill_rect(x + w - width, y + width, width, h - 2 * width, c)
    end

    # The span x0...x1 of row y.
    def span(b, c, y, x0, x1)
      a = (x0 - 0.5).ceil
      z = (x1 - 0.5).ceil
      b.fill_rect(a, y, z - a, 1, c) if z > a
    end

    def fill_polygon(b, c, pts)
      return if pts.size < 3
      ys = pts.map { |pt| pt[1] }
      y = greater(ys.min.floor, 0)
      last = lesser(ys.max.ceil, b.height)
      while y < last
        at = y + 0.5
        xs = []
        pts.each_with_index do |p, i|
          q = pts[(i + 1) % pts.size]
          next if (p[1] <= at) == (q[1] <= at)
          xs.push(p[0] + (at - p[1]) * (q[0] - p[0]) / (q[1] - p[1]).to_f)
        end
        xs.sort!
        i = 0
        while i + 1 < xs.size
          span(b, c, y, xs[i], xs[i + 1])
          i += 2
        end
        y += 1
      end
    end

    # An ellipse, or its rim width pixels wide.
    def ring(b, c, cx, cy, rx, ry, width)
      return if rx <= 0 || ry <= 0
      inner = width > 0 && width < lesser(rx, ry)
      y = greater((cy - ry).floor, 0)
      last = lesser((cy + ry).ceil, b.height)
      while y < last
        half = chord(rx, ry, y + 0.5 - cy)
        hole = inner ? chord(rx - width, ry - width, y + 0.5 - cy) : 0
        if hole > 0
          span(b, c, y, cx - half, cx - hole)
          span(b, c, y, cx + hole, cx + half)
        elsif half > 0
          span(b, c, y, cx - half, cx + half)
        end
        y += 1
      end
    end

    # Half the width of an ellipse at dy from its middle.
    def chord(rx, ry, dy)
      k = 1.0 - dy * dy / (ry * ry).to_f
      k <= 0 ? 0 : rx * Math.sqrt(k)
    end

    def strokes(b, c, pts, closed, width)
      i = 0
      while i + 1 < pts.size
        stroke(b, c, pts[i], pts[i + 1], width)
        i += 1
      end
      stroke(b, c, pts[-1], pts[0], width) if closed && pts.size > 2
    end

    # A line width pixels wide, both end pixels in it.
    def stroke(b, c, p, q, width)
      width = 1 if width < 1
      x0 = p[0].to_f
      y0 = p[1].to_f
      x1 = q[0].to_f
      y1 = q[1].to_f
      half = (width - 1) / 2
      if y0 == y1
        b.fill_rect(lesser(x0, x1).to_i, y0.to_i - half, (x1 - x0).abs.to_i + 1, width, c)
      elsif x0 == x1
        b.fill_rect(x0.to_i - half, lesser(y0, y1).to_i, width, (y1 - y0).abs.to_i + 1, c)
      elsif width == 1
        n = greater((x1 - x0).abs, (y1 - y0).abs).round
        (0..n).each { |i| b.fill_rect((x0 + (x1 - x0) * i / n).round, (y0 + (y1 - y0) * i / n).round, 1, 1, c) }
      else
        len = Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0))
        nx = -(y1 - y0) / len * width / 2.0
        ny = (x1 - x0) / len * width / 2.0
        fill_polygon(b, c, [[x0 + nx + 0.5, y0 + ny + 0.5], [x1 + nx + 0.5, y1 + ny + 0.5],
                            [x1 - nx + 0.5, y1 - ny + 0.5], [x0 - nx + 0.5, y0 - ny + 0.5]])
      end
    end

    # ---- transitions drawn as whole pictures

    public

    # What drawing a spec needs to keep: scratch screens, masks and the
    # parts of a composition.
    def node(spec)
      { spec: spec, total: Renpy.transition_total(spec), before: spec[:before].nil? ? nil : node(spec[:before]),
        after: spec[:after].nil? ? nil : node(spec[:after]), trans: spec[:trans].nil? ? nil : node(spec[:trans]), bmps: {} }
    end

    def free_node(n)
      n[:bmps].each_value { |b| b.dispose unless b.nil? }
      n[:bmps] = {}
      [n[:before], n[:after], n[:trans]].each { |k| free_node(k) unless k.nil? }
    end

    # Frame f of node n from old to new onto dst, all of one size.
    def draw_node(dst, n, f, old, new)
      blend(dst, n, f, old, new)
      drop_temps
    end

    # A mask as _transition_alpha's map: its red over black, drawn unscaled
    # from the top left as Ren'Py does. inverted: one less that, for shaping
    # what is on its way out. nil, logged, when it does not draw.
    def mask_map(spec, inverted)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      r = mask_render(spec[:mask], w, h)
      return nil if r.nil?
      # Clear parts count as black, or as white where reverse reads the mask
      # as its alpha less its red.
      out = level_plate(w, h, 0)
      put(out, r, 0, 0, 1.0, 1.0, 255, nil)
      out = inverse(out) if inverted != spec[:reverse]
      if spec[:reverse]
        cover = alpha_map(r, w, h, true)
        out = darkened(out, cover, !inverted)
      end
      out
    ensure
      drop_temps
    end

    # A displayable's text ready to render: [:ok, value] or nil after
    # logging what is wrong with it.
    def control_of(spec)
      mask_value(spec[:control], "AlphaDissolve")
    end

    # How much of the new screen (inverted: of the old one) an
    # AlphaDissolve's control lets through at st: its alpha.
    def control_map(control, st, inverted)
      return nil if control.nil?
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      r = Renpy::PyLib.safe_render(control, w, h, st, Renpy::PyRef.store || {})
      return nil if r.nil?
      alpha_map(r, w, h, inverted)
    ensure
      drop_temps
    end

    # A warp name's value at k; "=text" is a function of the game's own
    # (Renpy.warp_name), called with k.
    def warp_value(name, k)
      return Renpy::ATL.warp(name, k) unless name.to_s.start_with?("=")
      store = Renpy::PyRef.store || {}
      unless @warps.key?(name)
        fn = Renpy::PyLib.quiet_value(name[1..])
        @warps[name] = Renpy::Python.callable?(fn) ? fn : nil
        $stderr.puts "[RENPY-WITH] time_warp #{name[1..]}: not a function; linear" if @warps[name].nil?
      end
      fn = @warps[name]
      return k if fn.nil?
      ok, v = Renpy::PyLib.screen_call(fn, [k], store, "time_warp")
      return v.to_f if ok && v.is_a?(Numeric)
      @warps[name] = nil
      k
    end

    private

    def level_plate(w, h, v)
      b = RGSS::Bitmap.new(w, h)
      b.fill_rect(0, 0, w, h, RGSS::Color.new(v, v, v, 255))
      b
    end

    # 255 less map's red, in place of map: black let through by map on white.
    def inverse(map)
      w = map.width
      h = map.height
      black = level_plate(w, h, 0)
      out = level_plate(w, h, 255)
      out.blt(0, 0, black, RGSS::Rect.new(0, 0, w, h)) if black._transition_alpha(map, 0.0, 1.0)
      black.dispose
      map.dispose
      out
    end

    # r's alpha as a grey map (inverted: 255 less it).
    def alpha_map(r, w, h, inverted)
      raw = RGSS::Bitmap.new(w, h)
      put(raw, r, 0, 0, 1.0, 1.0, 255, nil)
      flat = RGSS::Bitmap.new(w, h)
      v = inverted ? -255 : 255
      flat.tone_blt(raw, RGSS::Tone.new(v, v, v, 0))
      out = level_plate(w, h, inverted ? 255 : 0)
      out.blt(0, 0, flat, RGSS::Rect.new(0, 0, w, h))
      raw.dispose
      flat.dispose
      out
    end

    # map with the parts cover (white: clear) marks turned to black
    # (dark) or white; map and cover go.
    def darkened(map, cover, dark)
      w = map.width
      h = map.height
      p = level_plate(w, h, dark ? 0 : 255)
      map.blt(0, 0, p, RGSS::Rect.new(0, 0, w, h)) if p._transition_alpha(cover, 0.0, 1.0)
      p.dispose
      cover.dispose
      map
    end

    def mask_value(src, what)
      ds = Renpy.displayable_spec(@project, src, 0)
      bad = Renpy.image_unsupported(ds)
      unless bad.nil?
        $stderr.puts "[RENPY-WITH] #{what} #{src}: #{bad}; dissolving instead"
        return nil
      end
      return ds[1] if ds[0] == :python
      return Renpy::PyLib.disp("Image", { image: src }) unless image(src).nil?
      $stderr.puts "[RENPY-WITH] #{what} #{src} failed to load; dissolving instead"
      nil
    end

    def mask_render(src, w, h)
      v = mask_value(src, "ImageDissolve")
      v.nil? ? nil : Renpy::PyLib.safe_render(v, w, h, 0.0, Renpy::PyRef.store || {})
    end

    def copy(dst, src, opacity = 255)
      dst.blt(0, 0, src, RGSS::Rect.new(0, 0, src.width, src.height), opacity)
    end

    def progress(n, f)
      warp_value(n[:spec][:warp] || "linear", Renpy.progress(f, n[:total]))
    end

    def level(k)
      v = (255 * k).round
      v < 0 ? 0 : (v > 255 ? 255 : v)
    end

    def scratch(n, key, like)
      n[:bmps][key] ||= RGSS::Bitmap.new(like.width, like.height)
    end

    # What a side of a composition shows at f; `none` without one.
    def side(n, key, f, old, new, none)
      return none if n[key].nil?
      b = scratch(n, "#{key} side", old)
      k = n[key]
      blend(b, k, f > k[:total] ? k[:total] : f, old, new)
      b
    end

    def blend(dst, n, f, old, new)
      sp = n[:spec]
      w = dst.width
      h = dst.height
      if n[:total] <= 0 || f >= n[:total] && sp[:kind] != "compose"
        copy(dst, new)
        return
      end
      case sp[:kind]
      when "compose"
        a = side(n, :before, f, old, new, old)
        b = side(n, :after, f, old, new, new)
        blend(dst, n[:trans], f, a, b)
      when "dissolve"
        copy(dst, old)
        copy(dst, new, level(progress(n, f)))
      when "fade" then blend_fade(dst, sp, f, old, new)
      when "crop"
        dst.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
        at = Renpy.crop_at(sp, f / n[:total].to_f, w, h)
        copy(dst, new) if at[1].nil?
        place(dst, old, at[0]) unless at[0].nil?
        place(dst, new, at[1]) unless at[1].nil?
      when "punch"
        x, y = sp[:axis].nil? ? Renpy.shake_offset(sp[:motion], n[:total], f, w, h) : [0, 0]
        x = Renpy.punch_offset(f.to_i, Renpy::PUNCH_AMPLITUDE["x"]) if sp[:axis] == "x"
        y = Renpy.punch_offset(f.to_i, Renpy::PUNCH_AMPLITUDE["y"]) if sp[:axis] == "y"
        dst.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
        dst.blt(x, y, new, RGSS::Rect.new(0, 0, w, h))
      when "pixellate"
        blk = Renpy.pixellate_block(f.to_i, n[:total], sp[:steps])
        dst.mosaic_blt(blk[0] ? new : old, blk[1])
      when "imagedissolve"
        n[:bmps]["map"] = mask_map(sp, false) unless n[:bmps].key?("map")
        c = progress(n, f)
        r = (sp[:ramp] < 1 ? 1 : sp[:ramp]) / 256.0
        blend_mask(dst, n, old, new, n[:bmps]["map"], 1.0 - (1.0 + r) * c, r, c)
      when "alphadissolve"
        n[:control] = control_of(sp) unless n.key?(:control)
        map = control_map(n[:control], f / Renpy::TRANSITION_FPS.to_f, sp[:reverse])
        blend_mask(dst, n, old, new, map, 0.0, 1.0, progress(n, f))
        map.dispose unless map.nil?
      when "swing" then blend_swing(dst, sp, f / n[:total].to_f, old, new)
      when "widget"
        sp[:old].data[:bitmap] = old
        sp[:new].data[:bitmap] = new
        r = Renpy::PyLib.safe_render(sp[:obj], w, h, f / Renpy::TRANSITION_FPS.to_f, Renpy::PyRef.store || {})
        Renpy::PyLib.take_redraws
        dst.clear
        put(dst, r, 0, 0, 1.0, 1.0, 255, nil) unless r.nil?
        copy(dst, new) if r.nil?
      else # move, hold and multiple inside a picture: the new screen
        copy(dst, new)
      end
    end

    def place(dst, src, at)
      dst.blt(at[0], at[1], src, RGSS::Rect.new(at[2], at[3], at[4], at[5])) if at[4] > 0 && at[5] > 0
    end

    def blend_mask(dst, n, old, new, map, from, span, done)
      copy(dst, old)
      top = scratch(n, "top", new)
      # The alpha the last frame shaped must not thin this one's colours.
      top.fill_rect(0, 0, top.width, top.height, RGSS::Color.new(0, 0, 0))
      copy(top, new)
      return copy(dst, top) if !map.nil? && top._transition_alpha(map, from, span)
      copy(dst, new, level(done))
    end

    def blend_fade(dst, sp, f, old, new)
      if f < sp[:out]
        copy(dst, old)
        k = f / sp[:out].to_f
      elsif f < sp[:out] + sp[:hold]
        k = 1.0
      else
        copy(dst, new)
        k = 1.0 - (f - sp[:out] - sp[:hold]) / sp[:in].to_f
      end
      put_box(dst, 0, 0, dst.width, dst.height, sp[:color], level(k), nil)
      return if sp[:widget].nil?
      v = mask_value(sp[:widget], "Fade")
      r = v.nil? ? nil : Renpy::PyLib.safe_render(v, dst.width, dst.height, 0.0, Renpy::PyRef.store || {})
      put(dst, r, 0, 0, 1.0, 1.0, level(k), nil) unless r.nil?
    end

    # The old screen turned edge on about its middle, then the new one on
    # from there, a column (vertical: a row) at a time.
    def blend_swing(dst, sp, p, old, new)
      w = dst.width
      h = dst.height
      put_box(dst, 0, 0, w, h, Renpy.literal_of(sp[:background]) || "#000", 255, nil)
      first = p < 0.5
      deg = first ? 180.0 * p : 180.0 * p - 180.0
      # Ren'Py turns the top edge away first, the left one towards the viewer.
      deg = -deg if sp[:reverse] != sp[:vertical]
      a = deg * Math::PI / 180.0
      c = Math.cos(a)
      s = Math.sin(a)
      return if c < 0.001
      src = first ? old : new
      along = sp[:vertical] ? h : w
      across = sp[:vertical] ? w : h
      along.times do |i|
        x = i + 0.5 - along / 2.0
        u = x * PERSPECTIVE / (c * PERSPECTIVE - x * s)
        k = (u + along / 2.0).floor
        next if k < 0 || k >= along
        z = PERSPECTIVE / (PERSPECTIVE + u * s)
        next if z <= 0
        size = (across * z).round
        at = ((across - across * z) / 2.0).round
        if sp[:vertical]
          dst.stretch_blt(RGSS::Rect.new(at, i, size, 1), src, RGSS::Rect.new(0, k, across, 1))
        else
          dst.stretch_blt(RGSS::Rect.new(i, at, 1, size), src, RGSS::Rect.new(k, 0, 1, across))
        end
      end
    end
  end

  # ---- displayables shown as images

  class PlayScene
    # The `with` expression text no define or built-in name reads, by its
    # value now: a variable, Dissolve(t), a dict, a transition written in
    # Python. Kept until it runs, so its object is made once.
    def python_transition(src)
      return @trans_made[1] if !@trans_made.nil? && @trans_made[0] == src
      return nil if @trans_unknown == src
      v = Renpy::PyLib.quiet_value(src)
      # A define that did not evaluate reads None too; only a value the
      # script made is no transition.
      spec = if v.nil?
               src.match?(/\A[A-Za-z_][\w.]*\z/) && @store.key?(src) && !@project.defines.key?(src) ? { kind: "none" } : nil
             else
               Renpy::PyLib.transition_value(v, src, @project.defines, @store)
             end
      return nil if spec.nil?
      @trans_made = [src, spec]
      spec
    end

    private

    def painter
      Renpy::PyLib.painter
    end

    # The painter's images: any image source PlayScene#build_image draws.
    def bind_painter
      Renpy::PyLib.painter = Painter.new(@project, lambda { |src| painter_image(src) })
    end

    def painter_image(src)
      spec = Renpy.displayable_spec(@project, src, 0)
      bad = Renpy.image_unsupported(spec)
      unless bad.nil?
        $stderr.puts "[RENPY-PY] image #{src}: #{bad}; not drawn"
        return nil
      end
      build_image(spec, RGSS::Graphics.width, RGSS::Graphics.height)
    rescue StandardError => e
      $stderr.puts "[RENPY-PY] image #{src} failed to load: #{e.message}"
      nil
    end

    # A displayable object's picture now, at the size it renders to.
    def widget_bitmap(obj, w, h, st = 0.0)
      r = Renpy::PyLib.safe_render(obj, w, h, st, @store)
      @space_made = r.nil? || !Painter.stands?(r) ? nil : r
      return RGSS::Bitmap.new(1, 1) if r.nil? || !r.data[:model].nil?
      bw = r.data[:w].round
      bh = r.data[:h].round
      # An empty size still shows what is put into it, up to the screen.
      bw = r.data[:blits].empty? ? 1 : w if bw < 1
      bh = r.data[:blits].empty? ? 1 : h if bh < 1
      painter.picture(r, bw, bh)
    end

    # The tag's sprite now shows (or no longer shows) a displayable object:
    # its clock starts, and what it asked for while build_image rendered it
    # counts from now.
    def note_widget(tag, spec, spr)
      note_movie(spr)
      note_model(spr, spec) unless tag == :bg
      note_space(tag, spr, spec)
      @widgets ||= {}
      @widgets.delete(tag)
      wait = Renpy::PyLib.take_redraw
      timeout = Renpy::PyLib.take_timeout
      note_added(spr, spec[0] == :python ? Renpy::PyLib.blending(spec[1]) : nil)
      return unless spec[0] == :python
      $stderr.puts "[RENPY-PY] #{tag} shows a #{widget_name(spec[1])} #{spr.bitmap.width}x#{spr.bitmap.height}"
      # In the store, so saves and rollback keep the object (restored_image).
      (@store["_shown_widgets"] ||= {})[tag.inspect] = spec[1] if spec[1].is_a?(Renpy::PyInstance)
      return unless Renpy::PyLib.live?(spec[1])
      @widgets[tag] = { obj: spec[1], spr: spr, st: 0.0, due: wait, timeout: timeout, screen: tag == :bg,
                        events: Renpy::PyLib.takes_events?(spec[1]) }
    end

    # The sprite now shows spec: its Render is kept when something in it
    # stands in 3D, for the stage to draw (stage_space). A record is
    # [sprite, Render, its bitmap, x and y of the Render on it].
    def note_space(tag, spr, spec)
      r = @space_made
      @space_made = nil
      return if r.nil? && (@spaces || []).empty?
      @spaces ||= []
      @spaces.reject! { |q| q[0].disposed? || q[0].equal?(spr) }
      return if r.nil? || spec[0] != :python
      x, y = tag == :bg ? screen_place(spec[1], r, spr.bitmap) : [0, 0]
      @spaces.push([spr, r, spr.bitmap, x, y])
    end

    # What the sprite's picture asks for (PyLib.blending); blend_sprite reads
    # it too. A record is [sprite, mode, additive].
    def note_added(spr, how)
      @added ||= []
      return if how.nil? && @added.empty?
      @added.reject! { |r| r[0].disposed? || r[0].equal?(spr) }
      @added.push([spr, *how]) unless how.nil?
      blend = how.nil? ? 0 : Renpy::ATL.blend_type(*how)
      spr.blend_type = blend unless (spr.blend_type || 0) == blend
    end

    def added(spr)
      @added.nil? ? nil : @added.find { |r| r[0].equal?(spr) }
    end

    def widget_name(obj)
      obj.is_a?(Renpy::PyInstance) ? obj.cls.name : (obj.kind == :disp ? obj.data[:type] : obj.kind.to_s)
    end

    # A frame of the shown displayable objects: the ones whose redraw is due
    # are drawn again.
    def tick_widgets
      @widgets.keys.each do |tag|
        g = @widgets[tag]
        live = tag == :bg ? @bg : @shown[tag]
        unless live.equal?(g[:spr])
          @widgets.delete(tag)
          next
        end
        g[:st] += Renpy::ATL::FRAME
        next if g[:due].nil? || g[:st] < g[:due]
        draw_widget(tag, g)
      end
    end

    def draw_widget(tag, g)
      g[:due] = nil
      r = Renpy::PyLib.safe_render(g[:obj], RGSS::Graphics.width, RGSS::Graphics.height, g[:st], @store)
      wait = Renpy::PyLib.take_redraw
      # At most once a frame, however soon it asks.
      g[:due] = g[:st] + (wait > 0 ? wait : 0) unless wait.nil?
      took = Renpy::PyLib.take_timeout
      g[:timeout] = g[:st] + took unless took.nil?
      if r.nil?
        $stderr.puts "[RENPY-PY] #{tag}: drawn as it last was from here on"
        @widgets.delete(tag)
        return
      end
      note_added(g[:spr], Renpy::PyLib.blending(g[:obj])) unless g[:screen]
      rec = (@spaces || []).find { |q| q[0].equal?(g[:spr]) }
      rec[1] = r unless rec.nil?
      if rec.nil? && Painter.stands?(r)
        @space_made = r
        note_space(tag, g[:spr], [:python, g[:obj]])
      end
      if g[:screen]
        g[:spr].bitmap.clear
        put_on_screen(g[:spr].bitmap, g[:obj], r)
        return
      end
      old = g[:spr].bitmap
      w = r.data[:w].round
      h = r.data[:h].round
      if (w < 1 || w == old.width) && (h < 1 || h == old.height)
        old.clear
        painter.paint(old, r)
        return
      end
      g[:spr].bitmap = painter.picture(r, w < 1 ? old.width : w, h < 1 ? old.height : h)
      rec = (@spaces || []).find { |q| q[0].equal?(g[:spr]) }
      rec[2] = g[:spr].bitmap unless rec.nil?
      old.dispose
      # Another size: placed again where its transform puts it.
      if @atl.key?(tag)
        at = @shown_at[tag]
        $stderr.puts "[RENPY-PY] #{tag}: size changed under #{at}; its place is kept"
      else
        x, y = place_turned(tag, @shown_at[tag], g[:spr].bitmap, RGSS::Graphics.width, RGSS::Graphics.height)
        g[:spr].x = x
        g[:spr].y = y
        place_widget(tag, g[:spr], [:python, g[:obj]], false)
      end
    end

    # A `scene` displayable on the screen-size background, placed as its
    # own properties say, else at the bottom centre as Ren'Py's default.
    def put_on_screen(b, obj, r)
      painter.paint(b, r, *screen_place(obj, r, b))
    end

    def screen_place(obj, r, b)
      p = Renpy::PyLib.placement(obj)
      d = [0.5, 1.0, 0.5, 1.0, 0, 0]
      Renpy::PyLib.place_at(p.each_with_index.map { |v, i| v.nil? ? d[i] : v }, r.data[:w], r.data[:h], b.width, b.height)
    end

    # A shown displayable's own position properties, when no `at` gives one.
    def place_widget(tag, spr, spec, log = true)
      return unless spec[0] == :python && @shown_at[tag] == "default"
      p = Renpy::PyLib.placement(spec[1])
      return if p.all?(&:nil?)
      d = [0.5, 1.0, 0.5, 1.0, 0, 0]
      x, y = Renpy::PyLib.place_at(p.each_with_index.map { |v, i| v.nil? ? d[i] : v }, spr.bitmap.width, spr.bitmap.height,
                                   RGSS::Graphics.width, RGSS::Graphics.height)
      spr.x = x.round
      spr.y = y.round
      $stderr.puts "[RENPY-AT] #{tag} own place #{spr.x},#{spr.y}" if log
    end

    # An interaction begins: per_interact on what is shown.
    def widgets_interact
      return if @widgets.nil? || @widgets.empty?
      @widgets.each_value { |g| Renpy::PyLib.interact(g[:obj], @store) }
    end

    # This frame's events to the shown displayable objects, the last shown
    # first. True when the frame's input is used up: one raised
    # renpy.IgnoreEvent on a press, or returned a value, which ends the line
    # or the pause. Ren'Py's click is the button coming up, so while one
    # listens a press that no screen button takes waits for that, and an
    # IgnoreEvent for the press alone does not stop the click.
    def widget_events
      return false if @widgets.nil? || !@widgets.any? { |_tag, g| g[:events] }
      return false unless @waiting || @pausing || !@choices_win.nil?
      if Pointer.up? && @held_click
        @held_click = false
        used = send_widget_events
        Pointer.click_now unless used
        return used
      end
      used = send_widget_events
      return used unless Pointer.click? && (@waiting || @pausing || !@choices_win.nil?)
      return true if used == :ended || scroll_or_adjust_screens || overlay_pick
      @held_click = true
    end

    # widget_events' round: true when an event was used up, :ended when one
    # ended the interaction.
    def send_widget_events
      evs = Renpy::PyLib.frame_events
      used = false
      @widgets.keys.reverse.each do |tag|
        g = @widgets[tag]
        next unless g[:events]
        ended = nil
        mine = evs
        if !g[:timeout].nil? && g[:st] >= g[:timeout]
          g[:timeout] = nil
          mine = evs + [{ "type" => Renpy::PyLib::TIMEEVENT }]
        end
        next if mine.empty?
        ox = g[:screen] ? 0 : g[:spr].x
        oy = g[:screen] ? 0 : g[:spr].y
        mine.each do |e|
          r = Renpy::PyLib.send_event(g[:obj], e, ox, oy, g[:st], @store)
          next if r[0] == :none
          press = e["type"] != Renpy::PyLib::PYGAME["MOUSEMOTION"] && e["type"] != Renpy::PyLib::TIMEEVENT
          used = true if press
          ended = r if r[0] == :end
          break
        end
        wait = Renpy::PyLib.take_redraw
        g[:due] = g[:st] + (wait > 0 ? wait : 0) if !wait.nil? && (g[:due].nil? || g[:st] + wait < g[:due])
        took = Renpy::PyLib.take_timeout
        g[:timeout] = g[:st] + took unless took.nil?
        unless ended.nil?
          Renpy::PyLib.take_restart
          end_interaction(tag, ended[1])
          return :ended
        end
        break if used
      end
      Renpy::PyLib.take_restart
      used
    end

    def end_interaction(tag, value)
      $stderr.puts "[RENPY-PY] #{tag} returned #{Renpy::Expr.repr(value)}"
      @store["_return"] = value
      @constants.delete("_return")
      if @pausing
        @py_result = value
        @pausing = false
        advance
      elsif @waiting
        finish_say
      end
    end
  end

  class ScreenView
    def cdd?
      !@items.nil? && @items.any? { |it| it.kind == :cdd && Renpy::PyLib.live?(it.extra[:cdd]) }
    end

    private

    # A frame of the displayable objects shown: this frame's input (and a
    # renpy.timeout due) goes to event(); a non-None result comes back as a
    # Return item. What renpy.redraw asked for is drawn when due,
    # restart_interaction re-lays.
    def step_cdds
      return nil if @items.nil?
      items = @items.select { |it| it.kind == :cdd && Renpy::PyLib.live?(it.extra[:cdd]) }
      return nil if items.empty?
      @cdd_frames = (@cdd_frames || 0) + 1
      st = @cdd_frames * Renpy::ATL::FRAME
      evs = Renpy::PyLib.frame_events
      took = Renpy::PyLib.take_timeout
      @cdd_timeout = st + took unless took.nil?
      if !@cdd_timeout.nil? && st >= @cdd_timeout
        @cdd_timeout = nil
        evs.push({ "type" => Renpy::PyLib::TIMEEVENT })
      end
      ended = nil
      items.reverse.each do |it|
        # Where the pointer is on the item itself, for send_event.
        px, py = pointer_at(it)
        evs.each do |e|
          next unless ended.nil?
          r = Renpy::PyLib.send_event(it.extra[:cdd], e, Pointer.x - px + it.x, Pointer.y - py + it.y, st, it.scope)
          ended = r if r[0] == :end
        end
      end
      unless ended.nil?
        $stderr.puts "[RENPY-SCREEN] #{@name}: displayable returned #{Renpy::Expr.repr(ended[1])}"
        return Renpy::ScreenItem.new(:cdd, 0, 0, 0, 0, nil, "Return(_renpy_cdd_value)",
                                     { "_renpy_cdd_value" => ended[1] }, {}, nil)
      end
      note_cdd_due(st)
      if Renpy::PyLib.take_restart
        refresh(@store)
      elsif !@cdd_due.nil? && st >= @cdd_due
        @cdd_due = nil
        draw
      end
      nil
    end

    # The soonest redraw asked for, as the time to draw at.
    def note_cdd_due(st)
      wait = Renpy::PyLib.take_redraw
      return if wait.nil?
      due = st + (wait > 0 ? wait : 0)
      @cdd_due = due if @cdd_due.nil? || due < @cdd_due
    end

    def draw_cdd(c, it, x, y)
      d = it.extra[:cdd]
      st = (@cdd_frames || 0) * Renpy::ATL::FRAME
      @cdd_off = {} if @cdd_off.nil?
      return if @cdd_off[d.object_id]
      r = Renpy::PyLib.safe_render(d, it.extra[:aw] || it.w, it.extra[:ah] || it.h, st, it.scope)
      note_cdd_due(st)
      if r.nil?
        @cdd_off[d.object_id] = true
        return
      end
      paint_render(c, r, x, y)
    end

    def paint_render(c, r, x, y)
      p = Renpy::PyLib.painter
      p.paint(c, r, x, y) unless p.nil?
    end
  end
end
