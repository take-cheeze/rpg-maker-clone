# Ren'Py styles (renpy.org/doc/html/style.html) and the gui namespace the
# standard project template builds them from. `style` statements collect
# into a table of property *sources*; a screen displayable's style is
# resolved at layout time (Renpy.screen_styled) and merged under its own
# properties, so the layout reads one props hash either way and gui.*
# values are evaluated against the screen's scope like any other source.
module Renpy
  # parent: the `is` style, or nil for the one Ren'Py derives from the name.
  # props: property -> source text, in statement order (`properties` keeps
  # its expression, expanded at resolution).
  Style = Struct.new(:name, :parent, :props)

  # The default style of each displayable kind (before the prefix).
  STYLE_KIND = { text: "text", textbutton: "button", imagebutton: "image_button", vbox: "vbox", hbox: "hbox",
                 frame: "frame", window: "window", fixed: "fixed", grid: "grid", side: "side", add: "image",
                 null: "default", viewport: "viewport", vpgrid: "vpgrid", bar: "bar", vbar: "vbar",
                 scrollbar: "scrollbar", vscrollbar: "vscrollbar", button: "button", input: "input",
                 label: "label" }.freeze
  # Kinds that also take a child style's properties, prefixed: a button's
  # or label's text, a viewport's vertical scrollbar.
  STYLE_CHILD = { textbutton: ["_text", "text_"], label: ["_text", "text_"] }.freeze
  # The say screen's ids take the speaking Character's styles.
  STYLE_IDS = { "what" => "say_dialogue", "who" => "say_label", "window" => "say_window" }.freeze
  # Variants a desktop build matches (renpy.variant, `style ... variant`).
  STYLE_VARIANTS = %w[pc large].freeze
  PADDING_KEYS = %w[padding xpadding ypadding left_padding top_padding right_padding bottom_padding].freeze
  # Properties the layout or the drawing reads; others are logged once.
  STYLE_KNOWN = (%w[xpos ypos pos xalign yalign align xanchor yanchor anchor xoffset yoffset xcenter ycenter
                    xsize ysize xysize xfill yfill xmaximum ymaximum area spacing background color size
                    font bold italic text_align idle_color hover_color selected_color insensitive_color
                    selected_idle_color selected_hover_color idle_background hover_background selected_background
                    selected_idle_background selected_hover_background insensitive_background
                    left_bar right_bar top_bar bottom_bar base_bar thumb outlines hover_underline
                    size_group foreground idle_foreground hover_foreground selected_foreground selected_idle_foreground
                    selected_hover_foreground insensitive_foreground] + PADDING_KEYS).freeze
  # gui.* and translation calls Expr reaches through Renpy.gui_call.
  GUI_CALLS = %w[_ __ _p renpy.translate_string renpy.known_languages renpy.variant SideImage Borders gui.init].freeze

  # The screen an in-game ShowMenu(args) opens: a bare ShowMenu() opens
  # config.game_menu_screen, "save" by default.
  def self.show_menu_screen(args)
    return "save" if args.nil? || args.empty?
    literal_of(args[0].to_s)
  end

  # Whether ShowMenu(name) opens a screen of the game's own this player
  # draws; saves, loads and the history have built-in ones.
  def self.menu_screen?(name)
    return true if name == "preferences"
    project = PyLib.project
    return false if project.nil? || name == "history" || !project.screens.key?(name)
    screen_problems(project.screens[name], project.screens).empty?
  end

  # Folds one `style name [is parent] [prop value ...]:` statement (header
  # rest plus body lines) into styles. Returns what it could not apply.
  def self.style_statement(styles, name, rest, body)
    toks = screen_tokens(rest)
    body.each { |l| toks.concat(screen_tokens(l)) }
    parent = nil
    props = []
    out = []
    k = 0
    while k < toks.size
      word = toks[k]
      if word == "clear"
        props.push(["clear", nil])
        k += 1
      elsif k + 1 >= toks.size
        out.push("style #{name}: #{word} without a value")
        k += 1
      elsif word == "is"
        parent = toks[k + 1]
        k += 2
      elsif word == "variant"
        v = Expr.value(toks[k + 1], {})
        vs = v.is_a?(Array) ? v : [v]
        return ["style #{name}: variant #{toks[k + 1]} (not this platform)"] unless vs.any? { |x| STYLE_VARIANTS.include?(x) }
        k += 2
      elsif word == "take"
        out.push("style #{name}: take #{toks[k + 1]}")
        k += 2
      else
        props.push([word, toks[k + 1]])
        k += 2
      end
    end
    st = styles[name]
    st = styles[name] = Style.new(name, nil, {}) if st.nil?
    st.parent = parent unless parent.nil?
    props.each do |pk, v|
      if pk == "clear"
        st.props.clear
      else
        st.props.delete(pk)
        st.props[pk] = v
      end
    end
    out
  end

  # A later file's statements for a style add to the earlier ones.
  def self.style_merge(into, from)
    from.each do |name, st|
      have = into[name]
      if have.nil?
        into[name] = Style.new(name, st.parent, st.props.dup)
      else
        have.parent = st.parent unless st.parent.nil?
        st.props.each do |k, v|
          have.props.delete(k)
          have.props[k] = v
        end
      end
    end
    into
  end

  # The parent Ren'Py gives a style that names none: the name with leading
  # `_` parts dropped until a defined style, else default.
  def self.style_parent(name, styles)
    return nil if name == "default"
    st = styles[name]
    return st.parent unless st.nil? || st.parent.nil?
    i = name.index("_")
    until i.nil?
      cand = name[(i + 1)..]
      return cand if styles.key?(cand)
      i = name.index("_", i + 1)
    end
    "default"
  end

  # Property -> source of a style with its parents; cache holds resolved
  # names (and [] for the names a defined style was found on).
  def self.style_props(name, styles, store, cache, depth = 0)
    return cache[name] if cache.key?(name)
    parent = style_parent(name, styles)
    out = parent.nil? || depth > 16 ? {} : style_props(parent, styles, store, cache, depth + 1).dup
    st = styles[name]
    unless st.nil?
      st.props.each do |k, v|
        if k == "properties"
          style_properties(v, store).each { |pk, pv| out[pk] = pv }
        else
          out[k] = v
        end
      end
    end
    cache[name] = out
  end

  # name or its nearest parent that is a defined style, else nil.
  def self.style_hit(name, styles)
    n = name
    16.times do
      return nil if n.nil?
      return n if styles.key?(n)
      n = style_parent(n, styles)
    end
    nil
  end

  # `properties expr`: the template's gui.text_properties /
  # button_properties / button_text_properties as gui.* sources, or a dict.
  def self.style_properties(src, store)
    m = src.to_s.strip.match(/\Agui\.(text|button|button_text)_properties\((.*)\)\z/m)
    if m.nil?
      v = Expr.value(src, store)
      out = {}
      if v.is_a?(Hash)
        v.each { |k, x| out[k.to_s] = Expr.repr(x) }
      else
        $stderr.puts "[RENPY-STYLE] properties #{src}: not a dict; ignored"
      end
      return out
    end
    kind = nil
    accent = false
    split_args(m[2]).each do |a|
      km = a.match(/\Aaccent\s*=\s*(.+)\z/m)
      if km.nil?
        kind = literal_of(a)
      else
        accent = Expr.truthy?(Expr.value(km[1], store))
      end
    end
    m[1] == "button" ? gui_button_props(kind.to_s, store) : gui_text_props(kind, accent, m[1] == "button_text", store)
  end

  # The gui.* name holding prop for kind, Ren'Py's gui lookup: kind_prop,
  # then with kind's leading parts dropped one at a time; nil if none.
  def self.gui_name(kind, prop, store)
    k = kind
    until k.nil?
      n = "gui.#{k}_#{prop}"
      return n if store.key?(n)
      i = k.index("_")
      k = i.nil? ? nil : k[(i + 1)..]
    end
    store.key?("gui.#{prop}") ? "gui.#{prop}" : nil
  end

  def self.gui_text_props(kind, accent, states, store)
    base = kind.nil? ? "text" : "#{kind}_text"
    out = {}
    { "font" => "font", "size" => "size", "color" => "color" }.each do |prop, key|
      n = gui_name(base, prop, store)
      # An accent text without a colour of its own takes the accent, not
      # gui.text_color (gui.text_properties).
      if prop == "color" && accent && store.key?("gui.accent_color") && n != "gui.#{base}_color"
        n = "gui.accent_color"
      end
      out[key] = n unless n.nil?
    end
    xa = gui_name(base, "xalign", store)
    unless xa.nil? || xa == "gui.xalign"
      out["xalign"] = xa
      out["text_align"] = xa
    end
    if states
      %w[idle_color hover_color selected_color insensitive_color].each do |prop|
        n = gui_name(base, prop, store)
        out[prop] = n unless n.nil?
      end
    end
    out
  end

  def self.gui_button_props(kind, store)
    out = {}
    borders = gui_name(kind, "borders", store)
    unless borders.nil?
      tile = gui_name(kind, "tile", store) || "False"
      file = kind == "button" ? "" : "#{kind.sub(/_button\z/, '')}_"
      out["background"] = "Frame(\"gui/button/#{file}[prefix_]background.png\", #{borders}, tile=#{tile})"
      out["padding"] = "#{borders}.padding"
    end
    w = gui_name(kind, "width", store)
    h = gui_name(kind, "height", store)
    out["xsize"] = w unless w.nil?
    out["ysize"] = h unless h.nil?
    out
  end

  # style_prefix of every node: its own, else its parent's. A used screen
  # starts over, as in Ren'Py; a use block keeps the caller's.
  def self.style_prefix_walk(node, prefix)
    own = node.props["style_prefix"]
    prefix = literal_of(own) unless own.nil?
    node.prefix = prefix
    node.children.each { |ch| style_prefix_walk(ch, prefix) }
  end

  # The node's style name: `style "x"`, a say id, else prefix_kind.
  def self.node_style_name(node)
    own = node.props["style"]
    return literal_of(own) || own unless own.nil?
    id = literal_of(node.props["id"].to_s)
    return STYLE_IDS[id] if STYLE_IDS.key?(id)
    base = STYLE_KIND[node.kind] || "default"
    # A bar the player can move takes the slider style.
    if (node.kind == :bar || node.kind == :vbar) && node.props["value"].to_s.match?(/\A(Screen)?VariableValue\s*\(/)
      base = node.kind == :bar ? "slider" : "vslider"
    end
    node.prefix.nil? || node.prefix.empty? ? base : "#{node.prefix}_#{base}"
  end

  # The node with its style's properties under its own; a textbutton also
  # takes its text style's as text_*. Unchanged when the game defines no
  # styles.
  def self.screen_styled(node, ctx)
    styles = ctx[:styles]
    return node if styles.nil? || styles.empty? || !STYLE_KIND.key?(node.kind)
    done = ctx[:styled] ||= {}
    return done[node.object_id] if done.key?(node.object_id)
    cache = ctx[:style_cache] ||= {}
    used = ctx[:styles_used] ||= {}
    store = ctx[:store] || {}
    name = node_style_name(node)
    props = style_props(name, styles, store, cache).dup
    hit = style_hit(name, styles)
    used[hit] = true unless hit.nil?
    child = STYLE_CHILD[node.kind]
    pre = node.prefix.nil? || node.prefix.empty? ? "" : "#{node.prefix}_"
    if node.kind == :viewport || node.kind == :vpgrid
      child = ["", "vscrollbar_", "#{pre}vscrollbar"] if node.props.key?("scrollbars")
    end
    unless child.nil?
      tname = child[2] || "#{name}#{child[0]}"
      style_props(tname, styles, store, cache).each { |k, v| props["#{child[1]}#{k}"] = v }
      thit = style_hit(tname, styles)
      used[thit] = true unless thit.nil?
    end
    if (node.kind == :viewport || node.kind == :vpgrid) && node.props.key?("scrollbars")
      style_props("#{pre}scrollbar", styles, store, cache).each { |k, v| props["hscrollbar_#{k}"] = v }
    end
    props.each_key { |k| style_unknown(k) }
    node.props.each { |k, v| props[k] = v }
    done[node.object_id] = ScreenNode.new(node.kind, node.arg, props, node.children, node.line_no, node.prefix)
  end

  @style_noted = {}

  # A style property the subset does not apply, logged once a run.
  def self.style_unknown(key)
    k = key.sub(/\A(text|vscrollbar|hscrollbar)_/, "")
    return if STYLE_KNOWN.include?(k) || @style_noted.key?(k)
    @style_noted[k] = true
    $stderr.puts "[RENPY-STYLE] property #{k}: not applied"
  end

  # [left, top, right, bottom] padding: padding (an int, (x, y) or a
  # 4-tuple), then xpadding/ypadding, then the per-side ones.
  def self.screen_padding(props, scope, default)
    pad = [default, default, default, default]
    if props.key?("padding")
      v = Expr.value(props["padding"], scope)
      pad = [v, v, v, v] if v.is_a?(Integer) || v.is_a?(Float)
      pad = [v[0], v[1], v[0], v[1]] if v.is_a?(Array) && v.size == 2
      pad = v.dup if v.is_a?(Array) && v.size == 4
    end
    { "xpadding" => [0, 2], "ypadding" => [1, 3], "left_padding" => [0], "top_padding" => [1],
      "right_padding" => [2], "bottom_padding" => [3] }.each do |k, sides|
      next unless props.key?(k)
      v = Expr.value(props[k], scope)
      sides.each { |i| pad[i] = v } if v.is_a?(Integer) || v.is_a?(Float)
    end
    pad.map { |v| v.is_a?(Integer) || v.is_a?(Float) ? v.to_i : 0 }
  end

  def self.screen_button_padding(props, scope)
    screen_padding(props, scope, 0)
  end

  # xmaximum/ymaximum: the node measured in the capped room, then clipped.
  def self.screen_capped(node, scope, ctx, aw, ah)
    props = node.props.dup
    mx = props.delete("xmaximum")
    my = props.delete("ymaximum")
    mx = mx.nil? ? nil : screen_px(Expr.value(mx, scope), aw)
    my = my.nil? ? nil : screen_px(Expr.value(my, scope), ah)
    aw = mx if !mx.nil? && mx < aw
    ah = my if !my.nil? && my < ah
    box = screen_measure(ScreenNode.new(node.kind, node.arg, props, node.children, node.line_no, node.prefix),
                         scope, ctx, aw, ah)
    box.w = mx if !mx.nil? && box.w > mx
    box.h = my if !my.nil? && box.h > my
    box
  end

  # An `add`'s image name; None (SideImage() outside a say) adds nothing.
  def self.screen_add_name(src, scope)
    lit = literal_of(src)
    return interpolate(lit, scope) unless lit.nil?
    v = Expr.value(src, scope)
    v.nil? ? nil : Expr.to_str(v)
  end

  # What a background source draws: [:frame, file, [l, t, r, b]] (a Frame,
  # 9-sliced), [:file, file] (stretched), [:file, file, [xalign, yalign]]
  # (an Image(), at its own size), [:solid, colour(, w, h)], [:image, name], or
  # nil. state replaces Ren'Py's [prefix_] in file names.
  def self.style_background(src, scope, state)
    s = src.to_s.strip
    m = s.match(/\A(Frame|Image|Solid)\s*\((.*)\)\z/m)
    if m.nil?
      v = Expr.value(s, scope)
      return nil unless v.is_a?(String)
      return [:solid, v] if v.start_with?("#")
      return [:file, v.gsub("[prefix_]", state)] if v.include?(".")
      return [:image, v]
    end
    pos = []
    kw = {}
    split_args(m[2]).each do |a|
      km = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.+)\z/m)
      if km.nil?
        pos.push(a)
      else
        kw[km[1]] = km[2]
      end
    end
    first = pos[0].nil? ? nil : Expr.value(pos[0], scope)
    return nil unless first.is_a?(String)
    return [:solid, first] + solid_size(kw, scope) if m[1] == "Solid"
    file = first.gsub("[prefix_]", state)
    if m[1] == "Image"
      al = %w[xalign yalign].map do |k|
        v = kw.key?(k) ? Expr.value(kw[k], scope) : 0
        v.is_a?(Integer) || v.is_a?(Float) ? v : 0
      end
      return [:file, file, al]
    end
    nums = pos[1..].map { |a| Expr.value(a, scope) }
    b = nums[0]
    borders = if b.is_a?(PyInstance) && b.attrs["padding"].is_a?(Array)
                b.attrs["padding"]
              elsif nums.size >= 4
                nums[0, 4]
              elsif nums.size >= 2
                [nums[0], nums[1], nums[0], nums[1]]
              else
                [0, 0, 0, 0]
              end
    [:frame, file, borders.map { |x| x.is_a?(Integer) || x.is_a?(Float) ? x.to_i : 0 }]
  end

  # "#rgb", "#rgba", "#rrggbb" or "#rrggbbaa" as [r, g, b, a]; else nil.
  def self.style_rgba(v)
    h = v.to_s.sub(/\A#/, "")
    return nil unless h.match?(/\A[0-9a-fA-F]+\z/)
    h = (0...h.size).map { |i| h[i] + h[i] }.join if h.size == 3 || h.size == 4
    return nil unless h.size == 6 || h.size == 8
    [h[0, 2].to_i(16), h[2, 2].to_i(16), h[4, 2].to_i(16), h.size == 8 ? h[6, 2].to_i(16) : 255]
  end

  @borders_class = nil

  # The gui/translation calls a template's defines and screens make.
  def self.gui_call(name, args, store)
    case name
    when "_", "_p"
      args[0]
    when "__", "renpy.translate_string"
      args[0].is_a?(String) ? translate_string(args[0]) : args[0]
    when "renpy.known_languages"
      known_languages.dup
    when "renpy.variant"
      v = args[0]
      (v.is_a?(Array) ? v : [v]).any? { |x| STYLE_VARIANTS.include?(x) }
    when "SideImage"
      # The say window draws the side image itself (runtime.rb).
      nil
    when "Borders"
      @borders_class ||= PyClass.new("Borders", [], {}, nil)
      b = PyInstance.new(@borders_class)
      l, t, r, bt = args.map { |x| x.is_a?(Integer) || x.is_a?(Float) ? x.to_i : 0 }
      %w[left top right bottom].each_with_index { |k, i| b.attrs[k] = [l, t, r, bt][i] || 0 }
      b.attrs["padding"] = [b.attrs["left"], b.attrs["top"], b.attrs["right"], b.attrs["bottom"]]
      b
    else # gui.init
      store["config.screen_width"] = args[0]
      store["config.screen_height"] = args[1]
      nil
    end
  end

  # [w, h] from `gui.init(w, h)` in init python, then `define
  # config.screen_width/height`, the order Ren'Py runs them in.
  def self.gui_screen_size(stmts, w, h)
    stmts.each do |s|
      next unless s.kind == :python_line
      m = s.text.match(/\Agui\.init\(\s*(\d+)\s*,\s*(\d+)\s*\)/)
      next if m.nil?
      w = m[1].to_i
      h = m[2].to_i
    end
    stmts.each do |s|
      next unless s.kind == :define && s.who.to_s.match?(/\A\d+\z/)
      w = s.who.to_i if s.text == "config.screen_width"
      h = s.who.to_i if s.text == "config.screen_height"
    end
    [w, h]
  end

  # ---- Labels, size groups, fonts, outlines and overlay screens.

  # The newest quick save (Saves.cycle moves the older ones on).
  QUICK_SLOT = "quick-1"
  # Text properties a plain `label` (no text_ form) still gives its text.
  LABEL_TEXT_KEYS = %w[size color font outlines text_align].freeze

  # `label`: a window (its own padding and background) around a text
  # whose properties are the label's text_ ones (the label_text style).
  def self.screen_label_box(node, scope, ctx, aw, ah)
    tprops = {}
    LABEL_TEXT_KEYS.each { |k| tprops[k] = node.props[k] if node.props.key?(k) }
    node.props.each { |k, v| tprops[k[5..]] = v if k.start_with?("text_") }
    pl, pt, pr, pb = screen_padding(node.props, scope, 0)
    fw = screen_size(node, scope, "x", aw)
    fh = screen_size(node, scope, "y", ah)
    tb = screen_measure(ScreenNode.new(:text, node.arg, tprops, [], node.line_no, node.prefix), scope, ctx,
                        (fw || aw) - pl - pr, (fh || ah) - pt - pb)
    cw = fw.nil? ? tb.w : fw - pl - pr
    ch = fh.nil? ? tb.h : fh - pt - pb
    w = cw + pl + pr
    h = ch + pt + pb
    items = []
    bg = node.props["background"]
    items.push(ScreenItem.new(:frame, 0, 0, w, h, nil, nil, scope, node.props, nil)) unless bg.nil? || bg == "None"
    screen_shift(tb, pl + screen_place(tprops, scope, "x", tb.w, cw), pt + screen_place(tprops, scope, "y", tb.h, ch),
                 items)
    ScreenBox.new(w, h, items)
  end

  # Group name -> widest textbutton of a laid-out screen's size_groups, or
  # nil when every group's buttons are already one width.
  def self.screen_size_groups(items)
    groups = {}
    differ = false
    items.each do |it|
      next unless it.kind == :button && it.extra.nil? && it.props.key?("size_group")
      g = Expr.value(it.props["size_group"], it.scope)
      next unless g.is_a?(String)
      have = groups[g]
      differ = true unless have.nil? || have == it.w
      groups[g] = it.w if have.nil? || it.w > have
    end
    differ ? groups : nil
  end

  # A textbutton's width w widened to its size_group's (ctx[:size_groups]).
  def self.screen_group_w(node, scope, ctx, w)
    groups = ctx[:size_groups]
    return w if groups.nil? || !node.props.key?("size_group")
    gw = groups[Expr.value(node.props["size_group"], scope)]
    gw.is_a?(Integer) && gw > w ? gw : w
  end

  @font_paths = {}

  # The file a `font` value names under game/, or nil (logged once a run)
  # when it is not there: Ren'Py's own DejaVuSans ships with the engine.
  def self.font_path(project, name)
    return nil unless name.is_a?(String) && !name.empty?
    key = "#{project.dir}|#{name}"
    return @font_paths[key] if @font_paths.key?(key)
    path = File.join(project.dir, "game", name)
    ok = File.exist?(path)
    $stderr.puts "[RENPY-STYLE] font #{name}: #{ok ? 'loaded from game/' : 'not in game/; default font'}"
    @font_paths[key] = ok ? path : nil
  end

  # Whether a text's style makes it [bold, italic]; pre: "text_" for a
  # button's.
  def self.screen_weight(props, pre, scope)
    %w[bold italic].map do |k|
      src = props["#{pre}#{k}"]
      !src.nil? && Expr.truthy?(Expr.value(src, scope))
    end
  end

  # `outlines [(size, color, xoffset, yoffset), ...]` as RGSS's single
  # outline: false for none, the first one's [r, g, b, a], nil if unread.
  def self.style_outline(v)
    return nil unless v.is_a?(Array)
    return false if v.empty?
    o = v[0]
    o.is_a?(Array) && o.size >= 2 ? style_rgba(o[1]) : nil
  end

  # Screens `config.overlay_screens.append("name")` adds in init python.
  def self.overlay_screens(stmts)
    out = []
    stmts.each do |s|
      next unless s.kind == :python_line
      m = s.text.match(/\Aconfig\.overlay_screens\.append\(\s*["'](\w+)["']\s*\)\z/)
      out.push(m[1]) unless m.nil? || out.include?(m[1])
    end
    out
  end
end

class RenpyVN
  # Draws a Renpy.style_background spec into c's x, y, w, h box; load maps
  # an image name to a Bitmap or nil. False when nothing was drawn.
  def self.paint(c, spec, x, y, w, h, load)
    return false if spec.nil? || w <= 0 || h <= 0
    if spec[0] == :solid
      rgba = Renpy.style_rgba(spec[1])
      return false if rgba.nil?
      w, h = Renpy.solid_box(spec, w, h)
      color = RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3])
      return true if w <= 0 || h <= 0
      if rgba[3] >= 255
        c.fill_rect(x, y, w, h, color)
      else
        # fill_rect replaces what is there; this goes over it.
        b = RGSS::Bitmap.new(w, h)
        b.fill_rect(0, 0, w, h, color)
        c.blt(x, y, b, RGSS::Rect.new(0, 0, w, h))
        b.dispose
      end
      return true
    end
    b = load.call(spec[1])
    return false if b.nil?
    if spec[0] == :frame
      paint_frame(c, b, x, y, w, h, spec[2])
    elsif spec[0] == :file && !spec[2].nil?
      c.blt(x + ((w - b.width) * spec[2][0]).to_i, y + ((h - b.height) * spec[2][1]).to_i, b,
            RGSS::Rect.new(0, 0, b.width, b.height))
    else
      c.stretch_blt(RGSS::Rect.new(x, y, w, h), b, RGSS::Rect.new(0, 0, b.width, b.height))
    end
    true
  end

  # A Frame: corners kept, edges and centre stretched (9-slice).
  def self.paint_frame(c, b, x, y, w, h, borders)
    l, t, r, bt = borders
    l = 0 if l + r > b.width || l + r > w
    r = 0 if l + r > b.width || l + r > w
    t = 0 if t + bt > b.height || t + bt > h
    bt = 0 if t + bt > b.height || t + bt > h
    sx = [0, l, b.width - r, b.width]
    sy = [0, t, b.height - bt, b.height]
    dx = [x, x + l, x + w - r, x + w]
    dy = [y, y + t, y + h - bt, y + h]
    3.times do |j|
      3.times do |i|
        sw = sx[i + 1] - sx[i]
        sh = sy[j + 1] - sy[j]
        dw = dx[i + 1] - dx[i]
        dh = dy[j + 1] - dy[j]
        next if sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0
        c.stretch_blt(RGSS::Rect.new(dx[i], dy[j], dw, dh), b, RGSS::Rect.new(sx[i], sy[j], sw, sh))
      end
    end
  end

  # A screen image: a name with a dot is a file under game/, as Ren'Py
  # reads a string. Missing or unloadable is noted and nil.
  def self.screen_image(project, name, note)
    rel = name.include?(".") ? File.join("game", name) : Renpy.resolve_image(project, name)
    if rel.nil?
      note.call("add: no image for #{name.inspect}")
      return nil
    end
    begin
      RGSS::Bitmap.new(File.join(project.dir, rel))
    rescue StandardError => e
      note.call("add: #{rel.inspect} failed to load: #{e.message}")
      nil
    end
  end

  # A Painter's image before a play scene is there to build one: a file or
  # an image that is one.
  def self.file_image(project, src)
    screen_image(project, Renpy.literal_of(src) || src, lambda { |m| $stderr.puts "[RENPY-PY] #{m}" })
  end

  class ScreenView
    private

    # The styles this view's layout used, once a view.
    def note_styles(ctx)
      used = ctx[:styles_used]
      return if used.nil? || used.empty?
      msg = "#{@name}: styles #{used.keys.sort.join(', ')}"
      return if @noted.key?(msg)
      @noted[msg] = true
      $stderr.puts "[RENPY-STYLE] #{msg}"
    end

    # The text colour source's value: a button's hover colour when
    # selected, else its idle or plain one.
    def item_color(it, selected)
      item_color_of(it, selected ? %w[hover_color color idle_color] : %w[idle_color color])
    end

    # The first of the colour properties keys the item's style sets.
    def item_color_of(it, keys)
      pre = it.kind == :button ? "text_" : ""
      keys.each do |k|
        src = it.props["#{pre}#{k}"]
        next if src.nil?
        v = Renpy::Expr.value(src, it.scope)
        return v if v.is_a?(String)
      end
      nil
    end

    def checked?(it)
      it.kind == :button && chosen?(it)
    end

    # text_align (a button's text_xalign too) as draw_text's 0/1/2.
    def item_align(it)
      src = it.kind == :button ? it.props["text_text_align"] || it.props["text_xalign"] : it.props["text_align"]
      return 0 if src.nil?
      v = Renpy::Expr.value(src, it.scope)
      return 0 unless v.is_a?(Integer) || v.is_a?(Float)
      return 1 if v > 0.25 && v < 0.75
      v >= 0.75 ? 2 : 0
    end

    # The style prefixes an item is looked up by, most telling first, as
    # Ren'Py's style prefix search.
    def look_states(it, selected)
      button = it.kind == :button || it.kind == :imagebutton
      return ["insensitive_", ""] if button && !live?(it)
      own = selected ? "hover_" : "idle_"
      button && chosen?(it) ? ["selected_#{own}", own, "selected_", ""] : [own, ""]
    end

    # A background source with [prefix_] standing for the first state that
    # has its file.
    def state_spec(src, scope, states)
      return Renpy.style_background(src, scope, "") unless src.include?("[prefix_]")
      states.each do |s|
        spec = Renpy.style_background(src, scope, s)
        return spec if spec.nil? || spec[1].nil? || File.exist?(File.join(@project.dir, "game", spec[1].to_s))
      end
      Renpy.style_background(src, scope, states[states.size > 2 ? 1 : 0])
    end

    # Draws the item's background property; false when it has none or it
    # cannot be drawn (logged), so a frame keeps the subset's box.
    def draw_background(c, it, x, y, selected)
      paint_prop(c, it, "background", x, y, it.w, it.h, selected)
    end

    # Draws the style property key (a background, bar or thumb source) of
    # item it into the box; false when unset or not drawable (logged).
    def paint_prop(c, it, key, x, y, w, h, selected)
      states = look_states(it, selected)
      src = nil
      states.each { |s| src ||= it.props["#{s}#{key}"] }
      return false if src.nil? || src == "None"
      spec = state_spec(src, it.scope, states)
      if spec.nil?
        d = Renpy::PyLib.displayable_of(src, it.scope)
        r = d.nil? ? nil : Renpy::PyLib.safe_render(d, w, h, 0.0, it.scope)
        paint_render(c, r, x, y) unless r.nil?
        note("#{key} #{src}: not drawable") if r.nil?
        return !r.nil?
      end
      RenpyVN.paint(c, spec, x, y, w, h, lambda { |n| image(n) })
    end

    # A bar from its style's base_bar, left/right (top/bottom for a vbar)
    # and thumb; false when the style draws none of them.
    def draw_bar(c, it, x, y, frac, selected)
      drew = paint_prop(c, it, "base_bar", x, y, it.w, it.h, selected)
      if it.extra[:vertical]
        fh = (it.h * frac).round
        drew = paint_prop(c, it, "top_bar", x, y, it.w, it.h - fh, selected) || drew
        drew = paint_prop(c, it, "bottom_bar", x, y + it.h - fh, it.w, fh, selected) || drew
        at = [x, y + it.h - fh]
      else
        fw = (it.w * frac).round
        drew = paint_prop(c, it, "left_bar", x, y, fw, it.h, selected) || drew
        drew = paint_prop(c, it, "right_bar", x + fw, y, it.w - fw, it.h, selected) || drew
        at = [x + fw, y]
      end
      draw_thumb(c, it, at, selected) || drew
    end

    # The thumb at its image's size (a Frame or Solid one is square, the
    # bar's thickness), centred on the fill's edge.
    def draw_thumb(c, it, at, selected)
      src = it.props["thumb"]
      return false if src.nil? || src == "None"
      spec = state_spec(src, it.scope, look_states(it, selected))
      b = spec.nil? || spec[0] == :frame || spec[0] == :solid ? nil : image(spec[1])
      side = it.extra[:vertical] ? it.w : it.h
      tw = b.nil? ? side : b.width
      th = b.nil? ? side : b.height
      if it.extra[:vertical]
        paint_prop(c, it, "thumb", at[0] + (it.w - tw) / 2, at[1] - th / 2, tw, th, selected)
      else
        paint_prop(c, it, "thumb", at[0] - tw / 2, at[1] + (it.h - th) / 2, tw, th, selected)
      end
    end

    # A viewport's vertical scrollbar from its vscrollbar style; false when
    # that style draws nothing.
    def draw_vscrollbar(c, it, x, y, th, ty, selected)
      sw = it.props.key?("vscrollbar_xsize") ? Renpy.screen_int(it.props["vscrollbar_xsize"], it.scope) : 6
      sx = x + it.w - sw
      drew = paint_prop(c, it, "vscrollbar_base_bar", sx, y, sw, it.h, selected)
      paint_prop(c, it, "vscrollbar_thumb", sx, y + ty, sw, th, selected) || drew
    end

    # The horizontal one along the bottom, from its scrollbar style.
    def draw_hscrollbar(c, it, x, y, tw, tx, selected)
      sh = it.props.key?("hscrollbar_ysize") ? Renpy.screen_int(it.props["hscrollbar_ysize"], it.scope) : 6
      sy = y + it.h - sh
      paint_prop(c, it, "hscrollbar_base_bar", x, sy, it.w, sh, selected)
      paint_prop(c, it, "hscrollbar_thumb", x + tx, sy, tw, sh, selected)
    end

    # Runs the block with the item's font and outlines on c's font.
    def text_look(c, it)
      pre = it.kind == :button ? "text_" : ""
      fsrc = it.props["#{pre}font"]
      path = fsrc.nil? ? nil : Renpy.font_path(@project, Renpy::Expr.value(fsrc, it.scope))
      osrc = it.props["#{pre}outlines"]
      ol = osrc.nil? ? false : Renpy.style_outline(Renpy::Expr.value(osrc, it.scope))
      f = c.font
      old_outline = f.outline
      old_out_color = f.out_color
      unless ol.nil?
        f.outline = ol != false
        f.out_color = RGSS::Color.new(ol[0], ol[1], ol[2], ol[3]) if ol.is_a?(Array)
      end
      begin
        with_face(f, path, *Renpy.screen_weight(it.props, pre, it.scope)) { yield }
      ensure
        unless ol.nil?
          f.outline = old_outline
          f.out_color = old_out_color
        end
      end
    end

    # Runs the block with f in a font file (nil: the current one), bold and
    # italic as told, and gives what it returns.
    def with_face(f, path, bold, italic)
      old = [f.path, f.embolden, f.italic]
      f.path = path unless path.nil?
      f.embolden = bold
      f.italic = italic
      begin
        yield
      ensure
        f.path = old[0]
        f.embolden = old[1]
        f.italic = old[2]
      end
    end

    # The block's result with the text of a node measured in its own face.
    def measured_in(props, pre, scope)
      src = props["#{pre}font"]
      path = src.nil? ? nil : Renpy.font_path(@project, Renpy::Expr.value(src, scope))
      with_face(@scratch.font, path, *Renpy.screen_weight(props, pre, scope)) { yield }
    end

    # One text row; a selected button with hover_underline is underlined.
    def draw_text_line(c, it, x, y, w, h, l, align, selected)
      c.draw_text(x, y, w, h, l, align)
      return unless selected
      src = it.props[it.kind == :button ? "text_hover_underline" : "hover_underline"]
      return if src.nil? || !Renpy::Expr.truthy?(Renpy::Expr.value(src, it.scope))
      tw = c.text_size(l).width
      tx = x + (align == 1 ? (w - tw) / 2 : (align == 2 ? w - tw : 0))
      c.fill_rect(tx, y + h - 4, tw, 1, c.font.color)
    end
  end
end

class RenpyVN
  # ---- The say screen at its own places, the game font and the quick menu.
  class PlayScene
    # Properties that place the say screen's `what` text itself; without
    # one the built-in window only takes the screen's window geometry.
    SAY_TEXT_PLACE = %w[xpos ypos pos xalign xcenter xsize xysize xmaximum area].freeze

    private

    # Once a scene: the game font and the overlay screens.
    def init_play_style
      @say_geo = nil
      @skip_on = false
      @base_font = RGSS::Font.default_path
      path = Renpy.font_path(@project, @store["gui.text_font"])
      unless path.nil?
        @base_font = path
        RGSS::Font.default_path = path
      end
      init_overlays
    end

    # The say screen laid out for speaker who (the what text is a stand-in).
    def say_items(sc, who)
      c = @say.contents
      ctx = { store: @store, screens: @project.screens, timers: [], keys: [], styles: @project.styles,
              measure: lambda { |s, size| say_measure(c, s, size) }, image: lambda { |_n| nil } }
      scope = Renpy::ScreenScope.new(Renpy.screen_bind(sc, [who, "What"], {}, @store), @store, @store)
      Renpy.screen_layout(sc, scope, ctx, RGSS::Graphics.width, RGSS::Graphics.height)
    end

    def say_measure(c, s, size)
      row = Renpy.scaled_row(@store, size.nil? || size + 6 < ROW_H ? ROW_H : size + 6)
      f = c.font
      old = f.size
      k = Renpy.font_scale(@store)
      f.size = ((size || RGSS::Font.default_size) * k).round unless size.nil? && k == 1.0
      w = c.text_size(s).width + 2
      f.size = old
      [w, row]
    end

    def say_placed?(what)
      SAY_TEXT_PLACE.any? { |k| what.props.key?(k) }
    end

    # [namebox frame, who text] of a laid-out say screen; either nil.
    def say_name_items(items)
      who = items.find { |it| it.kind == :text && Renpy.literal_of(it.props["id"].to_s) == "who" }
      return [nil, nil] if who.nil?
      nb = items.find { |it| it.kind == :frame && Renpy.literal_of(it.props["id"].to_s) == "namebox" }
      [nb, who]
    end

    # The say screen's geometry: the box holding its window, namebox and
    # texts, and each as [x, y, item] inside that box.
    def say_geo(sc, items, win, what)
      nb, who = say_name_items(items)
      rects = [win, what, nb, who].compact
      x0 = rects[0].x
      y0 = rects[0].y
      x1 = 0
      y1 = 0
      rects.each do |r|
        x0 = r.x if r.x < x0
        y0 = r.y if r.y < y0
        x1 = r.x + r.w if r.x + r.w > x1
        y1 = r.y + r.h if r.y + r.h > y1
      end
      x0 = 0 if x0 < 0
      y0 = 0 if y0 < 0
      x1 = RGSS::Graphics.width if x1 > RGSS::Graphics.width
      y1 = RGSS::Graphics.height if y1 > RGSS::Graphics.height
      text_h = win.y + win.h - what.y
      rows = text_h / row_h
      { x: x0, y: y0, w: x1 - x0, h: y1 - y0, sc: sc, rows: rows < 1 ? 1 : rows, text_h: text_h, names: {},
        win: [win.x - x0, win.y - y0, win], what: [what.x - x0, what.y - y0, what] }
    end

    # The built-in window becomes a frameless canvas over the say screen's
    # box; paging, stages and typing keep drawing into its contents.
    def apply_say_geo(geo)
      @say_geo = geo
      vis = @say.visible
      @say.dispose
      @say = RenpyVN.text_window(geo[:x] - 16, geo[:y] - 16, geo[:w] + 32, geo[:h] + 32)
      @say.opacity = 0
      @say.visible = vis
      @say_h = geo[:h] + 32
      @say_bottom = geo[:y] + geo[:h] + 16
      what = geo[:what][2]
      @text_size = say_text_size(what)
      ol = say_outline(what)
      # Ren'Py text has no outline unless its style gives one.
      @text_outline = ol.nil? ? false : ol
      geo[:color] = say_text_color(what)
      geo[:align] = say_text_align(what)
      wx, wy, wit = geo[:what]
      at = "dialogue at #{geo[:x] + wx},#{geo[:y] + wy} #{wit.w} wide, #{geo[:rows]} rows"
      $stderr.puts "[RENPY-SCREEN] say: window #{geo[:x]},#{geo[:y]} #{geo[:w]}x#{geo[:h]}, #{at}, from the game's screen"
    end

    def say_wrap_w
      @say_geo.nil? ? @say.contents.width - 16 : @say_geo[:what][2].w
    end

    # A Character's what_color, else the say screen's dialogue colour.
    def say_what_color(ch)
      return ch[:what_color] if @say_geo.nil? || !ch[:what_color].nil?
      @say_geo[:color]
    end

    def say_text_size(it)
      Renpy.screen_size_prop(Renpy::ScreenNode.new(:text, nil, it.props, [], 0), it.scope)
    end

    def say_text_color(it)
      v = it.props.key?("color") ? Renpy::Expr.value(it.props["color"], it.scope) : nil
      v.is_a?(String) ? v : nil
    end

    def say_text_align(it)
      v = it.props.key?("text_align") ? Renpy::Expr.value(it.props["text_align"], it.scope) : 0
      return 0 unless v.is_a?(Integer) || v.is_a?(Float)
      v > 0.25 && v < 0.75 ? 1 : (v >= 0.75 ? 2 : 0)
    end

    def say_outline(it)
      it.props.key?("outlines") ? Renpy.style_outline(Renpy::Expr.value(it.props["outlines"], it.scope)) : nil
    end

    # [namebox, who] as [x, y, item] in the say box for a speaker's name:
    # the namebox sizes to the name, so each name is laid out once.
    def say_name_geo(name)
      g = @say_geo
      return g[:names][name] if g[:names].key?(name)
      nb, who = say_name_items(say_items(g[:sc], name))
      g[:names][name] = [nb, who].map { |it| it.nil? ? nil : [it.x - g[:x], it.y - g[:y], it] }
    end

    # The say box: its window's background (a dark fill for one that cannot be
    # drawn), the speaker's namebox and name, then the dialogue rows.
    def draw_say_geo(c, page, ch)
      g = @say_geo
      c.clear
      win = g[:win]
      bare = [nil, "None"].include?(win[2].props["background"])
      say_paint(c, win) || bare || c.fill_rect(win[0], win[1], win[2].w, win[2].h, RGSS::Color.new(16, 16, 48, 200))
      name = ch.nil? ? nil : ch[:name]
      unless name.nil? || name.empty?
        nb, who = say_name_geo(name)
        say_paint(c, nb) unless nb.nil?
        draw_say_who(c, who, name, ch) unless who.nil?
      end
      return if page.nil?
      wx, wy, wit = g[:what]
      draw_rows(c, wx, wy, wit.w, page, say_what_color(ch), g[:align])
    end

    def say_paint(c, e)
      it = e[2]
      src = it.props["background"]
      return false if src.nil? || src == "None"
      spec = Renpy.style_background(src, it.scope, "idle_")
      RenpyVN.paint(c, spec, e[0], e[1], it.w, it.h, lambda { |n| say_bitmap(n) })
    end

    def draw_say_who(c, e, name, ch)
      it = e[2]
      f = c.font
      color = ch[:color] || say_text_color(it)
      f.color = color.nil? ? RGSS::Color.new(255, 255, 255, 255) : parse_color(color)
      size = say_text_size(it)
      f.size = ((size.nil? ? RGSS::Font.default_size : size) * Renpy.font_scale(@store)).round
      f.embolden = false
      f.italic = false
      outline_font(f, say_outline(it) || false)
      fsrc = it.props["font"]
      path = fsrc.nil? ? nil : Renpy.font_path(@project, Renpy::Expr.value(fsrc, it.scope))
      f.path = path || @base_font
      c.draw_text(e[0], e[1], it.w, it.h, name, say_text_align(it))
    end

    def outline_font(f, ol)
      f.outline = ol != false
      f.out_color = RGSS::Color.new(ol[0], ol[1], ol[2], ol[3]) if ol.is_a?(Array)
    end

    # apply_style's face and outline for a run: its {font=} file, else the
    # game font; the say screen's outline once it sets the look.
    def text_face(font, st)
      path = st[:font].nil? ? nil : Renpy.font_path(@project, st[:font])
      font.path = path || @base_font
      outline_font(font, @text_outline) unless @text_outline.nil?
    end

    def say_bitmap(name)
      @say_images ||= {}
      return @say_images[name] if @say_images.key?(name)
      @say_images[name] = RenpyVN.screen_image(@project, name, lambda { |m| $stderr.puts "[RENPY-SCREEN] say: #{m}" })
    end

    # config.overlay_screens, and a quick_menu the say screen `use`s: shown
    # with the say window, their buttons picked by the mouse.
    def init_overlays
      @overlays = []
      @overlay_said = nil
      names = Renpy.overlay_screens(@project.stmts)
      sc = @project.screens["say"]
      if !sc.nil? && Renpy.screen_uses(sc.root, []).include?("quick_menu") && !names.include?("quick_menu")
        names.push("quick_menu")
      end
      names.each do |n|
        osc = @project.screens[n]
        if osc.nil?
          $stderr.puts "[RENPY-SCREEN] overlay #{n}: no such screen"
          next
        end
        v = ScreenView.new(@project, osc, @store, false, nil, lambda { |src| PlayScene.runs?(src) })
        v.checked = lambda { |src| action_checked?(src) }
        v.visible = false
        @overlays.push(v)
        $stderr.puts "[RENPY-SCREEN] overlay #{n}: #{v.active.size} buttons run here"
      end
    end

    # Overlays show while the say window does, re-laid out at each line;
    # skipping stops at a menu unless the player skips after choices.
    def sync_overlays
      if @skip_on && !@choices_win.nil? && !Renpy::Expr.truthy?(Renpy.pref(@store, "skip_after_choices", false))
        @skip_on = false
      end
      return if @overlays.empty?
      if @overlay_said != @last_say.object_id
        @overlay_said = @last_say.object_id
        @overlays.each { |v| v.refresh(@store) }
      end
      vis = @say.visible && @history_win.nil? && @picker.nil? && @prefs.nil?
      set_overlay_focus(nil) if !vis && !@overlay_focus.nil?
      @overlay_vis = vis
      @overlays.each { |v| v.visible = vis }
    end

    # The views whose buttons take input over the game: the shown screens,
    # then the overlays while they show; a modal one leaves the rest out.
    def pick_views
      shown = @screens_shown.values
      top = shown.rindex { |v| v.modal? }
      return shown[top..] unless top.nil?
      @overlay_vis ? shown + @overlays : shown
    end

    # The overlays' buttons in order, as [view, stop] pairs.
    def overlay_stops
      out = []
      pick_views.each { |v| v.active.each_index { |k| out.push([v, k]) } }
      out
    end

    # Focus on the n-th overlay stop (nil: none); keys: it came from the
    # keyboard, so confirm runs it. Hover alone only highlights.
    def set_overlay_focus(n, keys = false)
      stops = overlay_stops
      n = nil if !n.nil? && n >= stops.size
      @overlay_focus = n
      @overlay_keys = keys && !n.nil?
      at = n.nil? ? nil : stops[n]
      (@screens_shown.values + @overlays).each { |v| v.focus = !at.nil? && at[0].equal?(v) ? at[1] : nil }
    end

    # The shown screens and the quick menu at a line, pause or menu: hovering
    # highlights a button, a click runs it; at a line or pause LEFT/RIGHT
    # focus a button, confirm runs it and cancel leaves it. True when it took
    # this frame's input, as a modal screen always does.
    def overlay_pick
      return false if !@history_win.nil? || !@prefs.nil?
      return false unless @waiting || @choices_win || @pausing
      views = pick_views
      return false if views.empty?
      overlay_key(views) || overlay_input || views[0].modal?
    end

    # A `key` of a shown screen.
    def overlay_key(views)
      views.each do |v|
        it = v.key_item
        next if it.nil?
        overlay_run(v, it)
        return true
      end
      false
    end

    def overlay_input
      overlay_hover if Pointer.moved?
      return overlay_click if Pointer.click?
      pick_views.reverse_each do |v|
        other = v.alternate_item
        return overlay_run(v, other) unless other.nil?
      end
      return false unless @choices_win.nil?
      dir = RGSS::Input.trigger?(RGSS::Input::LEFT) ? -1 : (RGSS::Input.trigger?(RGSS::Input::RIGHT) ? 1 : 0)
      unless dir.zero?
        n = overlay_stops.size
        return false if n.zero?
        cur = @overlay_keys ? @overlay_focus : (dir > 0 ? -1 : n)
        set_overlay_focus((cur + dir) % n, true)
        return true
      end
      return false unless @overlay_keys && !@overlay_focus.nil?
      if RGSS::Input.trigger?(RGSS::Input::B)
        set_overlay_focus(nil)
        return true
      end
      return false unless RGSS::Input.trigger?(RGSS::Input::C)
      v, k = overlay_stops[@overlay_focus]
      overlay_run(v, v.items[v.active[k]])
    end

    def overlay_hover
      hit = nil
      n = 0
      pick_views.each do |v|
        k = v.stop_at_pointer
        hit = n + k unless k.nil?
        n += v.active.size
      end
      set_overlay_focus(hit) if hit != @overlay_focus || @overlay_keys
    end

    # A click on an overlay button runs it (one this backend cannot run
    # does nothing); false when no button is under the pointer.
    def overlay_click
      pick_views.reverse_each do |v|
        on = v.active
        v.items.each_with_index do |it, i|
          next if i < v.floor
          next unless (it.kind == :button || it.kind == :imagebutton) && !it.action.nil?
          next unless v.over?(it)
          return on.include?(i) ? overlay_run(v, it) : true
        end
        gone = v.dismiss_item
        return overlay_run(v, gone) unless gone.nil?
      end
      false
    end

    def overlay_run(v, it)
      $stderr.puts "[RENPY-SCREEN] #{v.name} pick #{it.text.inspect}"
      ending = run_screen_item(it, v)
      (@screens_shown.values + @overlays).each { |o| o.refresh(@store) }
      end_with(ending)
      true
    end

    # The quick menu's and voice actions on the built-in controls (scope:
    # what voice arguments read); false for any other action.
    def run_control_action(name, args, scope = @store)
      return false if args.nil?
      case name
      when "Rollback"
        roll_back
      when "Skip"
        @skip_on = !@skip_on
        $stderr.puts "[RENPY-SKIP] #{@skip_on ? 'on' : 'off'}"
      when "Preference"
        v = args.size > 1 ? Renpy::Expr.value(args[1], @store) : nil
        return change_preference(Renpy.literal_of(args[0].to_s), v)
      when "QuickSave"
        quick_save(args, scope)
      when "QuickLoad"
        quick_load(args, scope)
      when "MainMenu"
        main_menu_action(args, scope)
      when "ShowMenu"
        case Renpy.show_menu_screen(args)
        when "history" then open_history
        else
          name = Renpy.show_menu_screen(args)
          return false unless Renpy.menu_screen?(name)
          open_preferences(name)
        end
      else
        return false unless Renpy::VOICE_ACTIONS.include?(name)
        run_voice_action(name, args, scope)
      end
      true
    end

    # Loads a slot over the running scene, the way rollback restores a
    # snapshot.
    def load_over(slot)
      st = Renpy.parse_save(@project.dir, slot)
      if st.nil?
        $stderr.puts "[RENPY-LOAD] no save in slot #{slot}"
        return
      end
      $stderr.puts "[RENPY-LOAD] slot=#{slot} pc=#{st['pc']}"
      unless @prefs.nil?
        @prefs.dispose
        @prefs = nil
      end
      drop_python("load")
      drop_line
      clear_shown
      blank_background
      @nvl_lines = []
      @nvl_on = false
      @nvl.visible = false
      kept = Renpy.unrolled_entries(@store)
      init_store
      restore_state(st)
      kept.each { |name, v| @store[name] = v }
      @rolling_back = true
      advance
      @rolling_back = false
    end
  end
end
