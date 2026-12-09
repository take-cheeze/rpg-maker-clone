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
                 null: "default" }.freeze
  # The say screen's ids take the speaking Character's styles.
  STYLE_IDS = { "what" => "say_dialogue", "who" => "say_label", "window" => "say_window" }.freeze
  # Variants a desktop build matches (renpy.variant, `style ... variant`).
  STYLE_VARIANTS = %w[pc large].freeze
  PADDING_KEYS = %w[padding xpadding ypadding left_padding top_padding right_padding bottom_padding].freeze
  # Properties the layout or the drawing reads; others are logged once.
  STYLE_KNOWN = (%w[xpos ypos pos xalign yalign align xanchor yanchor anchor xoffset yoffset xcenter ycenter
                    xsize ysize xysize xfill yfill xmaximum ymaximum area spacing background color size
                    font text_align idle_color hover_color selected_color insensitive_color] + PADDING_KEYS).freeze
  # gui.* and translation calls Expr reaches through Renpy.gui_call.
  GUI_CALLS = %w[_ renpy.variant SideImage Borders gui.init].freeze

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
      n = "gui.accent_color" if n.nil? && prop == "color" && accent && store.key?("gui.accent_color")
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
    node.prefix.nil? || node.prefix.empty? ? base : "#{node.prefix}_#{base}"
  end

  # The node with its style's properties under its own; a textbutton also
  # takes its text style's as text_*. A styled frame without padding has
  # none, Ren'Py's default. Unchanged when the game defines no styles.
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
    if node.kind == :textbutton
      tname = "#{name}_text"
      style_props(tname, styles, store, cache).each { |k, v| props["text_#{k}"] = v }
      thit = style_hit(tname, styles)
      used[thit] = true unless thit.nil?
    end
    props["padding"] = "0" if !hit.nil? && (node.kind == :frame || node.kind == :window) && PADDING_KEYS.none? { |k| props.key?(k) }
    props.each_key { |k| style_unknown(k) }
    node.props.each { |k, v| props[k] = v }
    done[node.object_id] = ScreenNode.new(node.kind, node.arg, props, node.children, node.line_no, node.prefix)
  end

  @style_noted = {}

  # A style property the subset does not apply, logged once a run.
  def self.style_unknown(key)
    k = key.start_with?("text_") ? key[5..] : key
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

  # A textbutton's padding: its style's, else the subset's side margin.
  def self.screen_button_padding(props, scope)
    return screen_padding(props, scope, 0) if PADDING_KEYS.any? { |k| props.key?(k) }
    [SCREEN_BUTTON_PAD, 0, SCREEN_BUTTON_PAD, 0]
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
  # 9-sliced), [:file, file], [:solid, colour], [:image, name], or nil.
  # state replaces Ren'Py's [prefix_] in file names.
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
    split_args(m[2]).each { |a| pos.push(a) unless a.match?(/\A[A-Za-z_]\w*\s*=(?!=)/) }
    first = pos[0].nil? ? nil : Expr.value(pos[0], scope)
    return nil unless first.is_a?(String)
    return [:solid, first] if m[1] == "Solid"
    file = first.gsub("[prefix_]", state)
    return [:file, file] if m[1] == "Image"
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
    when "_"
      args[0]
    when "renpy.variant"
      v = args[0]
      (v.is_a?(Array) ? v : [v]).any? { |x| STYLE_VARIANTS.include?(x) }
    when "SideImage"
      # The say window draws the side image itself (runtime.rb).
      nil
    when "Borders"
      @borders_class ||= PyClass.new("Borders", nil, {}, nil)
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
end

class RenpyVN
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
      pre = it.kind == :button ? "text_" : ""
      keys = selected ? %w[hover_color color idle_color] : %w[idle_color color]
      keys.each do |k|
        src = it.props["#{pre}#{k}"]
        next if src.nil?
        v = Renpy::Expr.value(src, it.scope)
        return v if v.is_a?(String)
      end
      nil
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

    # Draws the item's background property; false when it has none or it
    # cannot be drawn (logged), so a frame keeps the subset's box.
    def draw_background(c, it, x, y, selected)
      src = it.props["background"]
      return false if src.nil? || src == "None"
      spec = Renpy.style_background(src, it.scope, selected ? "hover_" : "idle_")
      if spec.nil?
        note("background #{src}: not drawable")
        return false
      end
      if spec[0] == :solid
        rgba = Renpy.style_rgba(spec[1])
        return false if rgba.nil?
        c.fill_rect(x, y, it.w, it.h, RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3]))
        return true
      end
      b = image(spec[1])
      return false if b.nil?
      if spec[0] == :frame
        draw_frame(c, b, x, y, it.w, it.h, spec[2])
      else
        c.stretch_blt(RGSS::Rect.new(x, y, it.w, it.h), b, RGSS::Rect.new(0, 0, b.width, b.height))
      end
      true
    end

    # A Frame: corners kept, edges and centre stretched (9-slice).
    def draw_frame(c, b, x, y, w, h, borders)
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
  end
end
