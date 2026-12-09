# Ren'Py screen language, a subset (renpy.org/doc/html/screens.html):
# `screen name(params):` blocks parse into a ScreenNode tree (pure, so the
# CRuby harness covers it), Renpy.screen_layout places the tree's
# displayables on the screen, and ScreenView draws the result for `call
# screen` / `show screen`, the game's main_menu, choice and say screens.
module Renpy
  # kind: :screen, the containers :vbox :hbox :frame :window :fixed :grid
  # :side, the displayables :text :textbutton :imagebutton :null :add, and
  # the statements :if :elif :else :for :python :default :use :transclude
  # :key :timer. arg: the text / button label / image source, an if
  # condition, [target, iterable] for a for, [[indent, code], ...] for
  # python, [name, expr] for default, [name, args source] for use, the
  # positional sources of grid/side, the key or the timer delay. props:
  # property name -> source text, `action` included. prefix: the
  # style_prefix in effect (style.rb).
  ScreenNode = Struct.new(:kind, :arg, :props, :children, :line_no, :prefix)

  # A parsed screen. params: [[name, default source or nil], ...]; ignored
  # lists the statements the subset does not run (first word and line).
  class Screen
    attr_reader :name, :root, :ignored, :params

    def initialize(name, root, ignored, params = [])
      @name = name
      @root = root
      @ignored = ignored
      @params = params
    end
  end

  # A placed displayable, in screen pixels. kind: :frame :text :button
  # :image :imagebutton. text: the drawn string or image name; action: the
  # button's action source (nil: none); scope: what the action's arguments
  # read; props: the node's; image: an imagebutton's hover image name.
  ScreenItem = Struct.new(:kind, :x, :y, :w, :h, :text, :action, :scope, :props, :image)
  ScreenBox = Struct.new(:w, :h, :items)

  # A value `for` can walk whose attributes screen code reads as `i.name`
  # (the choice screen's items): binding it binds each `var.attr` too.
  class ScreenObject
    attr_reader :attrs

    def initialize(attrs)
      @attrs = attrs
    end
  end

  # An action handed to a screen as a value (`action i.action`).
  ScreenAction = Struct.new(:src)

  # A screen's names: its own locals (parameters, `default`s, `$` lines),
  # then the enclosing scope, ending at the store. Expr reads it like the
  # store; Python.invoke reaches the store through #globals.
  # depth counts the `use`s around it; transclude is the [children, scope]
  # of the use block a `transclude` draws. Both carry into nested scopes.
  class ScreenScope < Scope
    attr_accessor :depth, :transclude

    def initialize(locals, parent, store)
      super(locals, parent)
      @store = store
      inner = parent.is_a?(ScreenScope)
      @depth = inner ? parent.depth : 0
      @transclude = inner ? parent.transclude : nil
    end

    def globals
      @store
    end

    def local?(name)
      @locals.key?(name)
    end
  end

  SCREEN_CONTAINERS = { "vbox" => :vbox, "hbox" => :hbox, "frame" => :frame,
                        "window" => :window, "fixed" => :fixed, "grid" => :grid,
                        "side" => :side }.freeze
  # Positional arguments a container takes before its properties.
  SCREEN_CONTAINER_ARGS = { "grid" => 2, "side" => 1 }.freeze
  # `label` is the screen displayable, drawn as text.
  SCREEN_LEAVES = { "text" => :text, "label" => :text, "textbutton" => :textbutton,
                    "null" => :null, "add" => :add, "imagebutton" => :imagebutton }.freeze
  SCREEN_NO_ARG = %i[null imagebutton].freeze
  # Two-word statements that would otherwise read as `property value`.
  SCREEN_STATEMENTS = %w[use has key on timer default transclude python for].freeze
  # Frame/window padding and a textbutton's side margin, in pixels.
  SCREEN_PAD = 12
  SCREEN_BUTTON_PAD = 8
  # `use` nesting past this is a cycle; the deeper use is logged and dropped.
  SCREEN_USE_DEPTH = 8

  # lines: the body as [[line_no, indent, text], ...], comments stripped;
  # params_src the header's parameter list. Never raises: whatever the
  # subset cannot read lands in Screen#ignored.
  def self.parse_screen(name, line_no, lines, params_src = nil)
    root = ScreenNode.new(:screen, name, {}, [], line_no)
    ignored = []
    i = 0
    while i < lines.size
      i = screen_block(lines, i, root, ignored)
    end
    style_prefix_walk(root, nil)
    Screen.new(name, root, ignored, screen_params(params_src))
  end

  def self.screen_params(src)
    return [] if src.nil? || src.strip.empty?
    split_args(src).map do |a|
      m = a.match(/\A\**([A-Za-z_]\w*)\s*(?:=\s*(.+))?\z/m)
      m.nil? ? [a, nil] : [m[1], m[2]]
    end
  end

  # Parses the run of lines at lines[i]'s indent into parent; returns the
  # index of the first line indented less. `has box` sends the rest of the
  # run into that box.
  def self.screen_block(lines, i, parent, ignored)
    base = lines[i][1]
    while i < lines.size && lines[i][1] >= base
      ln, ind, text = lines[i]
      i += 1
      opens = text.end_with?(":")
      body = opens ? text[0...-1].strip : text
      toks = screen_tokens(body)
      word = toks[0].to_s
      node = nil
      if ind > base
        # Deeper than its siblings with no opener above it.
        ignored.push("#{word} (line #{ln})")
      elsif body.start_with?("$")
        node = ScreenNode.new(:python, [[0, body[1..].strip]], {}, [], ln)
      elsif body == "python" && opens
        code = []
        while i < lines.size && lines[i][1] > ind
          code.push([lines[i][1], lines[i][2]])
          i += 1
        end
        parent.children.push(ScreenNode.new(:python, code, {}, [], ln))
        next
      elsif (m = body.match(/\A(if|elif)\s+(.+)\z/m))
        node = ScreenNode.new(m[1] == "if" ? :if : :elif, m[2], {}, [], ln)
      elsif body == "else"
        node = ScreenNode.new(:else, nil, {}, [], ln)
      elsif (m = body.match(/\Afor\s+(.+?)\s+in\s+(.+)\z/m)) && opens
        node = ScreenNode.new(:for, [m[1], m[2]], {}, [], ln)
      elsif (m = body.match(/\Adefault\s+([A-Za-z_]\w*)\s*=\s*(.+)\z/m))
        node = ScreenNode.new(:default, [m[1], m[2]], {}, [], ln)
      elsif (m = body.match(/\Ause\s+([A-Za-z_]\w*)\s*(\(.*\))?\s*(.*)\z/m)) && !m[1].match?(/\Aexpression\z/)
        args = m[2].nil? ? nil : m[2][1...-1]
        node = ScreenNode.new(:use, [m[1], args], {}, [], ln)
        screen_props(node, screen_tokens(m[3]), ignored, ln)
      elsif body == "transclude"
        node = ScreenNode.new(:transclude, nil, {}, [], ln)
      elsif (word == "key" || word == "timer") && toks.size >= 2
        node = ScreenNode.new(word.to_sym, toks[1], {}, [], ln)
        screen_props(node, toks[2..], ignored, ln)
      elsif word == "has" && SCREEN_CONTAINERS.key?(toks[1].to_s)
        box = ScreenNode.new(SCREEN_CONTAINERS[toks[1]], nil, {}, [], ln)
        screen_props(box, toks[2..], ignored, ln)
        parent.children.push(box)
        parent = box
        next
      elsif SCREEN_CONTAINERS.key?(word)
        rest = toks[1..]
        n = SCREEN_CONTAINER_ARGS[word] || 0
        node = ScreenNode.new(SCREEN_CONTAINERS[word], n.zero? ? nil : rest[0, n], {}, [], ln)
        screen_props(node, rest[n..] || [], ignored, ln)
      elsif SCREEN_LEAVES.key?(word)
        kind = SCREEN_LEAVES[word]
        rest = toks[1..]
        arg = nil
        arg = rest.shift unless SCREEN_NO_ARG.include?(kind)
        node = ScreenNode.new(kind, arg, {}, [], ln)
        screen_props(node, rest, ignored, ln)
      elsif screen_prop_line?(toks, opens)
        screen_props(parent, toks, ignored, ln)
      else
        ignored.push("#{word} (line #{ln})")
      end
      parent.children.push(node) unless node.nil?
      next unless opens && i < lines.size && lines[i][1] > ind
      if node.nil?
        i += 1 while i < lines.size && lines[i][1] > ind
      else
        i = screen_block(lines, i, node, ignored)
      end
    end
    i
  end

  # `xalign 0.5 yalign 1.0` on a line of its own: name/value pairs.
  def self.screen_prop_line?(toks, opens)
    return false if opens || toks.empty? || toks.size.odd? || SCREEN_STATEMENTS.include?(toks[0])
    k = 0
    while k < toks.size
      return false unless toks[k].match?(/\A[a-z_]\w*\z/)
      k += 2
    end
    true
  end

  def self.screen_props(node, toks, ignored, ln)
    k = 0
    while k + 1 < toks.size
      node.props[toks[k]] = toks[k + 1]
      k += 2
    end
    ignored.push("#{toks[k]} (line #{ln})") if k < toks.size
  end

  # Splits a screen line at whitespace outside strings and brackets: property
  # values are simple expressions, so a space at depth 0 ends one.
  def self.screen_tokens(s)
    out = []
    buf = ""
    depth = 0
    in_str = nil
    esc = false
    i = 0
    while i < s.size
      c = s[i]
      if in_str
        if esc
          esc = false
        elsif c == "\\"
          esc = true
        elsif c == in_str
          in_str = nil
        end
      elsif c == '"' || c == "'"
        in_str = c
      elsif c == "(" || c == "[" || c == "{"
        depth += 1
      elsif c == ")" || c == "]" || c == "}"
        depth -= 1 if depth > 0
      elsif (c == " " || c == "\t" || c == "\n") && depth == 0
        out.push(buf) unless buf.empty?
        buf = ""
        i += 1
        next
      end
      buf += c
      i += 1
    end
    out.push(buf) unless buf.empty?
    out
  end

  # An action source as [[name, [arg source, ...]], ...] in run order: one
  # call, or a list of calls. A non-call (None, a bare name) has nil args.
  def self.screen_actions(src)
    s = src.to_s.strip
    items = s.start_with?("[") && s.end_with?("]") ? split_args(s[1...-1]) : [s]
    items.map do |a|
      m = a.match(/\A([A-Za-z_][\w.]*)\s*\((.*)\)\z/m)
      m.nil? ? [a, nil] : [m[1], split_args(m[2])]
    end
  end

  # Statements the subset cannot run, in the screen and every screen it
  # `use`s; empty means the whole tree is drawable.
  def self.screen_problems(screen, screens, seen = {})
    return [] if seen.key?(screen.name)
    seen[screen.name] = true
    out = screen.ignored.map { |s| "#{screen.name}: #{s}" }
    screen_uses(screen.root, []).each do |name|
      used = screens[name]
      if used.nil?
        out.push("#{screen.name}: use #{name}: no such screen")
      else
        out.concat(screen_problems(used, screens, seen))
      end
    end
    out
  end

  def self.screen_uses(node, out)
    node.children.each do |ch|
      out.push(ch.arg[0]) if ch.kind == :use
      screen_uses(ch, out)
    end
    out
  end

  # Parameter name -> value for a screen shown with pos/kw values; a missing
  # one takes its default (evaluated against store) or None, logged.
  def self.screen_bind(screen, pos, kw, store)
    out = {}
    screen.params.each_with_index do |pr, i|
      name, default = pr
      if i < pos.size
        out[name] = pos[i]
      elsif kw.key?(name)
        out[name] = kw[name]
      elsif default.nil?
        $stderr.puts "[RENPY-SCREEN] #{screen.name}: no value for parameter #{name}; None"
        out[name] = nil
      else
        out[name] = Expr.value(default, store)
      end
    end
    out
  end

  # Call argument sources evaluated against scope: [positional, keyword].
  def self.screen_arg_values(src, scope)
    pos = []
    kw = {}
    return [pos, kw] if src.nil? || src.strip.empty?
    split_args(src).each do |a|
      m = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.+)\z/m)
      if m.nil?
        pos.push(Expr.value(a, scope))
      else
        kw[m[1]] = Expr.value(m[2], scope)
      end
    end
    [pos, kw]
  end

  # The screen laid out on a w x h screen: its ScreenItems in draw order.
  # ctx: :store, :screens, :measure (text, size -> [w, h]), :image (name ->
  # [w, h] or nil), and :timers / :keys, which collect [node, scope] pairs.
  def self.screen_layout(screen, scope, ctx, w, h)
    pairs = screen_expand(screen.root.children, scope, ctx, [])
    screen_place_all(pairs, ctx, w, h, w, h).items
  end

  # Children with the statements run: if/elif/else keep the branch that
  # holds, for repeats its body, use inlines the other screen, python and
  # default set names, key and timer go to ctx. Returns [node, scope] pairs
  # of the displayables.
  def self.screen_expand(children, scope, ctx, out)
    taken = false
    children.each do |ch|
      case ch.kind
      when :if
        taken = Expr.truthy?(Expr.value(ch.arg, scope))
        screen_expand(ch.children, scope, ctx, out) if taken
      when :elif
        next if taken
        taken = Expr.truthy?(Expr.value(ch.arg, scope))
        screen_expand(ch.children, scope, ctx, out) if taken
      when :else
        screen_expand(ch.children, scope, ctx, out) unless taken
        taken = true
      when :for
        screen_for(ch, scope, ctx, out)
      when :python
        Python.run(ch.arg, scope)
      when :default
        scope[ch.arg[0]] = Expr.value(ch.arg[1], scope) unless scope.local?(ch.arg[0])
      when :use
        screen_use(ch, scope, ctx, out)
      when :transclude
        t = scope.transclude
        screen_expand(t[0], t[1], ctx, out) unless t.nil?
      when :key, :timer
        ctx[ch.kind == :key ? :keys : :timers].push([ch, scope])
      else
        out.push([screen_styled(ch, ctx), scope])
      end
    end
    out
  end

  def self.screen_for(node, scope, ctx, out)
    target, iter = node.arg
    v = Expr.value(iter, scope)
    vals = nil
    begin
      vals = Expr.iter_values(v)
    rescue ExprError => e
      $stderr.puts "[RENPY-SCREEN] for (line #{node.line_no}): #{e.message}"
      return
    end
    paren = target.match(/\A\((.*)\)\z/m)
    names = (paren.nil? ? target : paren[1]).split(",").map(&:strip)
    vals.each do |val|
      loc = {}
      if names.size == 1
        screen_bind_name(loc, names[0], val)
      elsif val.is_a?(Array) && val.size == names.size
        names.each_with_index { |n, k| screen_bind_name(loc, n, val[k]) }
      else
        $stderr.puts "[RENPY-SCREEN] for (line #{node.line_no}): cannot unpack #{Expr.repr(val)} into #{target}"
        next
      end
      screen_expand(node.children, ScreenScope.new(loc, scope, scope.globals), ctx, out)
    end
  end

  def self.screen_bind_name(loc, name, val)
    loc[name] = val
    val.attrs.each { |k, a| loc["#{name}.#{k}"] = a } if val.is_a?(ScreenObject)
  end

  def self.screen_use(node, scope, ctx, out)
    name, args = node.arg
    sc = ctx[:screens][name]
    if sc.nil?
      $stderr.puts "[RENPY-SCREEN] use #{name}: no such screen"
      return
    end
    if scope.depth >= SCREEN_USE_DEPTH
      $stderr.puts "[RENPY-SCREEN] use #{name}: nested #{SCREEN_USE_DEPTH} deep; dropped"
      return
    end
    pos, kw = screen_arg_values(args, scope)
    # The used screen sees the store and its parameters, not the caller's
    # locals; its transclude draws the use block in the caller's scope.
    sub = ScreenScope.new(screen_bind(sc, pos, kw, scope), ctx[:store], ctx[:store])
    sub.depth = scope.depth + 1
    sub.transclude = [node.children, scope]
    screen_expand(sc.root.children, sub, ctx, out)
  end

  # One displayable's box, its items relative to its top-left corner;
  # aw x ah is the room its container offers.
  def self.screen_measure(node, scope, ctx, aw, ah)
    return screen_capped(node, scope, ctx, aw, ah) if node.props.key?("xmaximum") || node.props.key?("ymaximum")
    case node.kind
    when :text
      s = screen_text(node.arg, scope)
      w, h = ctx[:measure].call(s, screen_size_prop(node, scope))
      box = ScreenBox.new(w, h, [ScreenItem.new(:text, 0, 0, w, h, s, nil, scope, node.props, nil)])
    when :textbutton
      s = screen_text(node.arg, scope)
      w, h = ctx[:measure].call(s, screen_size_prop(node, scope))
      pl, pt, pr, pb = screen_button_padding(node.props, scope)
      w += pl + pr
      h += pt + pb
      act = screen_action_of(node, scope)
      box = ScreenBox.new(w, h, [ScreenItem.new(:button, 0, 0, w, h, s, act, scope, node.props, nil)])
    when :imagebutton
      idle = screen_button_image(node, scope, "idle")
      hover = screen_button_image(node, scope, "hover")
      w, h = idle.nil? ? [0, 0] : (ctx[:image].call(idle) || [0, 0])
      act = screen_action_of(node, scope)
      box = ScreenBox.new(w, h, [ScreenItem.new(:imagebutton, 0, 0, w, h, idle, act, scope, node.props, hover)])
    when :add
      name = screen_add_name(node.arg, scope)
      return ScreenBox.new(0, 0, []) if name.nil?
      w, h = ctx[:image].call(name) || [0, 0]
      box = ScreenBox.new(w, h, [ScreenItem.new(:image, 0, 0, w, h, name, nil, scope, node.props, nil)])
    when :null
      box = ScreenBox.new(screen_int(node.props["width"], scope), screen_int(node.props["height"], scope), [])
    when :vbox, :hbox
      return screen_lay_box(node, scope, ctx, aw, ah, node.kind == :vbox)
    when :grid
      return screen_lay_grid(node, scope, ctx, aw, ah)
    when :side
      return screen_lay_side(node, scope, ctx, aw, ah)
    when :fixed
      w = screen_size(node, scope, "x", aw) || aw
      h = screen_size(node, scope, "y", ah) || ah
      return screen_place_all(screen_expand(node.children, scope, ctx, []), ctx, w, h, w, h)
    when :frame, :window
      return screen_lay_frame(node, scope, ctx, aw, ah)
    else
      box = ScreenBox.new(0, 0, [])
    end
    w = screen_size(node, scope, "x", aw)
    h = screen_size(node, scope, "y", ah)
    box.w = w unless w.nil?
    box.h = h unless h.nil?
    box.items.each do |it|
      it.w = box.w
      it.h = box.h
    end
    box
  end

  # Children placed by their own position properties in a cw x ch area;
  # the box is w x h.
  def self.screen_place_all(pairs, ctx, cw, ch, w, h)
    items = []
    pairs.each do |n, s|
      b = screen_measure(n, s, ctx, cw, ch)
      x = screen_place(n.props, s, "x", b.w, cw)
      y = screen_place(n.props, s, "y", b.h, ch)
      screen_shift(b, x, y, items)
    end
    ScreenBox.new(w, h, items)
  end

  def self.screen_shift(box, x, y, items)
    box.items.each do |it|
      it.x += x
      it.y += y
      items.push(it)
    end
  end

  def self.screen_lay_box(node, scope, ctx, aw, ah, vertical)
    fw = screen_size(node, scope, "x", aw)
    fh = screen_size(node, scope, "y", ah)
    kids = screen_expand(node.children, scope, ctx, []).map do |n, s|
      [n, s, screen_measure(n, s, ctx, fw || aw, fh || ah)]
    end
    gap = screen_int(node.props["spacing"], scope)
    main = 0
    cross = 0
    kids.each do |_n, _s, b|
      main += vertical ? b.h : b.w
      c = vertical ? b.w : b.h
      cross = c if c > cross
    end
    main += gap * (kids.size - 1) if kids.size > 1
    w = fw || (vertical ? cross : main)
    h = fh || (vertical ? main : cross)
    items = []
    off = 0
    kids.each do |n, s, b|
      if vertical
        screen_shift(b, screen_place(n.props, s, "x", b.w, w), off, items)
        off += b.h + gap
      else
        screen_shift(b, off, screen_place(n.props, s, "y", b.h, h), items)
        off += b.w + gap
      end
    end
    ScreenBox.new(w, h, items)
  end

  # `grid cols rows`: row-major cells as big as the biggest child.
  def self.screen_lay_grid(node, scope, ctx, aw, ah)
    cols = screen_int(node.arg[0], scope)
    cols = 1 if cols < 1
    kids = screen_expand(node.children, scope, ctx, []).map { |n, s| [n, s, screen_measure(n, s, ctx, aw, ah)] }
    gap = screen_int(node.props["spacing"], scope)
    xgap = node.props.key?("xspacing") ? screen_int(node.props["xspacing"], scope) : gap
    ygap = node.props.key?("yspacing") ? screen_int(node.props["yspacing"], scope) : gap
    cw = 0
    ch = 0
    kids.each do |_n, _s, b|
      cw = b.w if b.w > cw
      ch = b.h if b.h > ch
    end
    rows = (kids.size + cols - 1) / cols
    used = kids.size < cols ? kids.size : cols
    items = []
    kids.each_with_index do |k, i|
      n, s, b = k
      x = (i % cols) * (cw + xgap) + screen_place(n.props, s, "x", b.w, cw)
      y = (i / cols) * (ch + ygap) + screen_place(n.props, s, "y", b.h, ch)
      screen_shift(b, x, y, items)
    end
    w = used.zero? ? 0 : used * cw + (used - 1) * xgap
    h = rows.zero? ? 0 : rows * ch + (rows - 1) * ygap
    ScreenBox.new(screen_size(node, scope, "x", aw) || w, screen_size(node, scope, "y", ah) || h, items)
  end

  SIDE_COL = { "tl" => 0, "l" => 0, "bl" => 0, "t" => 1, "c" => 1, "b" => 1, "tr" => 2, "r" => 2, "br" => 2 }.freeze
  SIDE_ROW = { "tl" => 0, "t" => 0, "tr" => 0, "l" => 1, "c" => 1, "r" => 1, "bl" => 2, "b" => 2, "br" => 2 }.freeze

  # `side "t c b"`: children in the order of the positions, on a 3x3 grid
  # whose columns and rows are as big as what they hold.
  def self.screen_lay_side(node, scope, ctx, aw, ah)
    places = screen_text(node.arg[0], scope).split(" ")
    kids = screen_expand(node.children, scope, ctx, [])
    gap = screen_int(node.props["spacing"], scope)
    colw = [0, 0, 0]
    rowh = [0, 0, 0]
    placed = []
    kids.each_with_index do |k, i|
      pl = places[i]
      if pl.nil? || !SIDE_COL.key?(pl)
        $stderr.puts "[RENPY-SCREEN] side (line #{node.line_no}): no position for child #{i + 1}"
        next
      end
      b = screen_measure(k[0], k[1], ctx, aw, ah)
      c = SIDE_COL[pl]
      r = SIDE_ROW[pl]
      colw[c] = b.w if b.w > colw[c]
      rowh[r] = b.h if b.h > rowh[r]
      placed.push([c, r, b])
    end
    xs = screen_side_offsets(colw, gap)
    ys = screen_side_offsets(rowh, gap)
    items = []
    placed.each { |c, r, b| screen_shift(b, xs[c], ys[r], items) }
    ScreenBox.new(xs[3], ys[3], items)
  end

  # Start offsets of the three bands plus the total; an empty band and its
  # gap take no room.
  def self.screen_side_offsets(sizes, gap)
    out = []
    at = 0
    sizes.each do |sz|
      out.push(at)
      at += sz + gap if sz > 0
    end
    at -= gap if at > 0
    out.push(at)
    out
  end

  # A frame/window: a background box padded around its children, which sit
  # by their own positions; sized to them unless it sets a size.
  def self.screen_lay_frame(node, scope, ctx, aw, ah)
    pl, pt, pr, pb = screen_padding(node.props, scope, SCREEN_PAD)
    fw = screen_size(node, scope, "x", aw)
    fh = screen_size(node, scope, "y", ah)
    iw = (fw || aw) - pl - pr
    ih = (fh || ah) - pt - pb
    kids = screen_expand(node.children, scope, ctx, []).map { |n, s| [n, s, screen_measure(n, s, ctx, iw, ih)] }
    cw = 0
    ch = 0
    kids.each do |_n, _s, b|
      cw = b.w if b.w > cw
      ch = b.h if b.h > ch
    end
    cw = fw - pl - pr unless fw.nil?
    ch = fh - pt - pb unless fh.nil?
    w = cw + pl + pr
    h = ch + pt + pb
    items = []
    bg = node.props["background"]
    items.push(ScreenItem.new(:frame, 0, 0, w, h, nil, nil, scope, node.props, nil)) unless bg == "None"
    kids.each do |n, s, b|
      screen_shift(b, pl + screen_place(n.props, s, "x", b.w, cw), pt + screen_place(n.props, s, "y", b.h, ch), items)
    end
    ScreenBox.new(w, h, items)
  end

  # Where a size-sized child starts along axis ("x"/"y") of an area-sized
  # container: pos minus anchor plus offset, Ren'Py's placement. An Integer
  # is pixels, a Float a fraction (of the area for pos, the child for
  # anchor); xalign a sets both pos and anchor to a.
  def self.screen_place(props, scope, axis, size, area)
    k = axis == "x" ? 0 : 1
    pos = nil
    anchor = nil
    pair = screen_pair(props["align"], scope, k)
    unless pair.nil?
      pos = pair
      anchor = pair
    end
    if props.key?("#{axis}align")
      pos = Expr.value(props["#{axis}align"], scope)
      anchor = pos
    end
    if props.key?("#{axis}center")
      pos = Expr.value(props["#{axis}center"], scope)
      anchor = 0.5
    end
    p = screen_pair(props["pos"], scope, k)
    pos = p unless p.nil?
    pos = Expr.value(props["#{axis}pos"], scope) if props.key?("#{axis}pos")
    a = screen_pair(props["anchor"], scope, k)
    anchor = a unless a.nil?
    anchor = Expr.value(props["#{axis}anchor"], scope) if props.key?("#{axis}anchor")
    area_v = screen_pair(props["area"], scope, k)
    pos = area_v unless area_v.nil?
    screen_px(pos, area) - screen_px(anchor, size) + screen_int(props["#{axis}offset"], scope)
  end

  # Element k of a tuple property (align, pos, xysize, area), else nil.
  def self.screen_pair(src, scope, k)
    return nil if src.nil?
    v = Expr.value(src, scope)
    v.is_a?(Array) && v.size > k ? v[k] : nil
  end

  def self.screen_px(v, total)
    return v if v.is_a?(Integer)
    return (total * v).to_i if v.is_a?(Float)
    0
  end

  # xsize/xysize/area/xfill (and the y ones) as pixels of avail; nil when
  # the node does not set its size.
  def self.screen_size(node, scope, axis, avail)
    k = axis == "x" ? 0 : 1
    props = node.props
    v = nil
    v = Expr.value(props["#{axis}size"], scope) if props.key?("#{axis}size")
    v = screen_pair(props["xysize"], scope, k) if v.nil?
    v = screen_pair(props["area"], scope, k + 2) if v.nil?
    return screen_px(v, avail) if v.is_a?(Integer) || v.is_a?(Float)
    return avail if props.key?("#{axis}fill") && Expr.truthy?(Expr.value(props["#{axis}fill"], scope))
    nil
  end

  # A textbutton's text_size (its text style's size) wins over size.
  def self.screen_size_prop(node, scope)
    key = node.kind == :textbutton && node.props.key?("text_size") ? "text_size" : "size"
    return nil unless node.props.key?(key)
    v = Expr.value(node.props[key], scope)
    v.is_a?(Integer) ? v : nil
  end

  # The button's action source; `action i.action` names a ScreenAction a
  # caller handed in, and `action None` (or none) is no action.
  def self.screen_action_of(node, scope)
    src = node.props["action"]
    return nil if src.nil? || src == "None"
    if src.match?(/\A[A-Za-z_][\w.]*\z/) && scope.key?(src)
      v = scope[src]
      return v.src if v.is_a?(ScreenAction)
      return nil if v.nil?
    end
    src
  end

  # An imagebutton's idle/hover image: its own property, or `auto` with
  # %s replaced by the state.
  def self.screen_button_image(node, scope, state)
    src = node.props[state]
    return screen_text(src, scope) unless src.nil?
    auto = node.props["auto"]
    auto.nil? ? nil : screen_text(auto, scope).gsub("%s", state)
  end

  # A text/label argument: a string literal (with `[var]` interpolation) or
  # any other expression's str().
  def self.screen_text(src, store)
    lit = literal_of(src)
    return interpolate(lit, store) unless lit.nil?
    Expr.to_str(Expr.value(src, store))
  end

  # An integer property (px); absent or not a number is 0.
  def self.screen_int(src, store)
    return 0 if src.nil?
    v = Expr.value(src, store)
    v.is_a?(Integer) || v.is_a?(Float) ? v.to_i : 0
  end

  # The items a choice screen gets: one object per row with its caption
  # and an action that names the row.
  def self.choice_items(captions)
    out = []
    captions.each_with_index do |c, i|
      out.push(ScreenObject.new({ "caption" => c, "action" => ScreenAction.new("_choice(#{i})"),
                                  "chosen" => false }))
    end
    out
  end

  # The store the title screen reads before any game runs: persistent
  # fields, `define`s, init python blocks and `default`s, in script order.
  def self.title_store(project)
    store = { "main_menu" => true, "_in_replay" => nil }
    load_persistent(project.dir, store)
    stmts = project.stmts
    stmts.each_with_index do |s, i|
      if s.kind == :define
        next if s.who.to_s.match?(/\A\s*\w*Character\s*\(/)
        store[s.text] = Expr.value(s.who, store)
      elsif s.kind == :python_line && s.text.end_with?(":") && s.text.match?(/\Ainit\b.*\bpython\b/)
        body = []
        j = i + 1
        while j < stmts.size && stmts[j].indent > s.indent
          body.push([stmts[j].indent, stmts[j].text])
          j += 1
        end
        Python.run(body, store)
      end
    end
    project.defaults.each do |name, expr|
      next if name.start_with?("persistent.") && !store[name].nil?
      store[name] = Expr.value(expr, store)
    end
    store
  end
end

class RenpyVN
  # One displayed screen, laid out by Renpy.screen_layout and drawn into one
  # sprite. Modal views (call screen, the main menu) move a cursor over the
  # buttons whose action `live` accepts; other views draw their buttons but
  # take no input. Timers run in every view that is updated or ticked.
  class ScreenView
    ROW_H = 28
    Z = 150

    attr_reader :name, :locals, :items

    # values: [positional, keyword] parameter values; live: action source
    # -> whether a pick can run it (nil: every action).
    def initialize(project, screen, store, modal, values = nil, live = nil)
      @project = project
      @screen = screen
      @name = screen.name
      @modal = modal
      @live = live
      @index = 0
      @sprite = nil
      @images = {}
      @timer_left = {}
      @selected_action = nil
      @scratch = RGSS::Bitmap.new(1, 1)
      @noted = {}
      Renpy.screen_problems(screen, project.screens).each { |p| note("ignored #{p}") }
      pos, kw = values.nil? ? [[], {}] : values
      @locals = Renpy.screen_bind(screen, pos, kw, store)
      refresh(store)
    end

    # Item indices of the buttons a pick can land on.
    def active
      out = []
      @items.each_with_index { |it, i| out.push(i) if live?(it) }
      out
    end

    # Puts the cursor on the button whose action source is src (the choice
    # screen follows the menu's own index this way).
    def select_action(src)
      @selected_action = src
      follow_selection
      draw
    end

    def timed?
      !@timers.empty?
    end

    # The picked button item on confirm, a fired timer or a key's item,
    # else nil.
    def update
      fired = tick
      return fired unless fired.nil?
      return nil unless @modal
      if RGSS::Input.trigger?(RGSS::Input::B)
        @keys.each do |n, s|
          next unless %w[K_ESCAPE game_menu mouseup_3].include?(Renpy.literal_of(n.arg).to_s)
          act = Renpy.screen_action_of(n, s)
          return Renpy::ScreenItem.new(:key, 0, 0, 0, 0, Renpy.literal_of(n.arg), act, s, n.props, nil) unless act.nil?
        end
      end
      act = active
      return nil if act.empty?
      if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @index = (@index - 1) % act.size
        draw
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @index = (@index + 1) % act.size
        draw
      elsif RGSS::Input.trigger?(RGSS::Input::C)
        return @items[act[@index]]
      end
      nil
    end

    # Steps the screen's timers a frame; a timer that runs out comes back as
    # a :timer item carrying its action (once, unless `repeat True`).
    def tick
      fired = nil
      @timers.each_with_index do |pair, k|
        n, s = pair
        key = "#{n.line_no}:#{k}"
        left = @timer_left[key]
        next if left == :done
        if left.nil?
          d = Renpy::Expr.value(n.arg, s)
          d = 0 unless d.is_a?(Integer) || d.is_a?(Float)
          left = (d / Renpy::ATL::FRAME).round
        end
        left -= 1
        if left <= 0 && fired.nil?
          rep = n.props.key?("repeat") && Renpy::Expr.truthy?(Renpy::Expr.value(n.props["repeat"], s))
          @timer_left[key] = rep ? nil : :done
          $stderr.puts "[RENPY-SCREEN] #{@name}: timer #{n.arg} fired"
          fired = Renpy::ScreenItem.new(:timer, 0, 0, 0, 0, n.arg, Renpy.screen_action_of(n, s), s, n.props, nil)
        else
          @timer_left[key] = left
        end
      end
      fired
    end

    # Re-evaluates the tree (store changes, if branches) and redraws.
    def refresh(store)
      @store = store
      ctx = { store: store, screens: @project.screens, timers: [], keys: [], styles: @project.styles,
              measure: lambda { |s, size| measure(s, size) }, image: lambda { |n| image_size(n) } }
      scope = Renpy::ScreenScope.new(@locals, store, store)
      @items = Renpy.screen_layout(@screen, scope, ctx, RGSS::Graphics.width, RGSS::Graphics.height)
      @timers = ctx[:timers]
      @keys = ctx[:keys]
      note_styles(ctx)
      @items.each do |it|
        next unless (it.kind == :button || it.kind == :imagebutton) && !it.action.nil? && !live?(it)
        note("action #{it.action}: not supported here; button off")
      end
      @keys.each { |n, _s| note("key #{n.arg}: accepted#{n.props.key?('action') ? '' : ', no action'}") }
      n = active.size
      @index = 0 if @index >= n
      follow_selection
      draw
    end

    def dispose
      unless @sprite.nil?
        @sprite.bitmap.dispose
        @sprite.dispose
      end
      @sprite = nil
      @scratch.dispose unless @scratch.nil?
      @scratch = nil
    end

    private

    def follow_selection
      return if @selected_action.nil?
      active.each_with_index { |i, k| @index = k if @items[i].action == @selected_action }
    end

    def live?(it)
      (it.kind == :button || it.kind == :imagebutton) && !it.action.nil? && (@live.nil? || @live.call(it.action))
    end

    # Each message once per view.
    def note(msg)
      return if @noted.key?(msg)
      @noted[msg] = true
      $stderr.puts "[RENPY-SCREEN] #{@name}: #{msg}"
    end

    def plain(s)
      Renpy.expand_text(s).select { |seg| seg[1].is_a?(Hash) }.map { |seg| seg[0] }.join
    end

    def measure(s, size)
      f = @scratch.font
      old = f.size
      f.size = size unless size.nil?
      lines = plain(s).split("\n")
      lines = [""] if lines.empty?
      w = 0
      lines.each do |l|
        lw = @scratch.text_size(l).width + 2
        w = lw if lw > w
      end
      f.size = old unless size.nil?
      row = size.nil? || size + 6 < ROW_H ? ROW_H : size + 6
      [w, row * lines.size]
    end

    def image_size(name)
      b = image(name)
      b.nil? ? nil : [b.width, b.height]
    end

    # A missing or unloadable image is logged and takes no room.
    def image(name)
      return @images[name] if @images.key?(name)
      # A name with a dot is a file under game/, as Ren'Py reads a string.
      rel = name.include?(".") ? File.join("game", name) : Renpy.resolve_image(@project, name)
      bmp = nil
      if rel.nil?
        note("add: no image for #{name.inspect}")
      else
        begin
          bmp = RGSS::Bitmap.new(File.join(@project.dir, rel))
        rescue StandardError => e
          note("add: #{rel.inspect} failed to load: #{e.message}")
        end
      end
      @images[name] = bmp
    end

    def draw
      x0 = nil
      y0 = 0
      x1 = 0
      y1 = 0
      @items.each do |it|
        next if it.w <= 0 || it.h <= 0
        if x0.nil?
          x0 = it.x
          y0 = it.y
          x1 = it.x + it.w
          y1 = it.y + it.h
        end
        x0 = it.x if it.x < x0
        y0 = it.y if it.y < y0
        x1 = it.x + it.w if it.x + it.w > x1
        y1 = it.y + it.h if it.y + it.h > y1
      end
      unless @sprite.nil?
        @sprite.bitmap.dispose
        @sprite.dispose
        @sprite = nil
      end
      return if x0.nil?
      x0 = 0 if x0 < 0
      y0 = 0 if y0 < 0
      x1 = RGSS::Graphics.width if x1 > RGSS::Graphics.width
      y1 = RGSS::Graphics.height if y1 > RGSS::Graphics.height
      return if x1 <= x0 || y1 <= y0
      @sprite = RGSS::Sprite.new
      @sprite.x = x0
      @sprite.y = y0
      @sprite.z = Z
      c = RGSS::Bitmap.new(x1 - x0, y1 - y0)
      @sprite.bitmap = c
      act = active
      sel = @modal || !@selected_action.nil? ? act[@index] : nil
      @items.each_with_index { |it, i| draw_item(c, it, it.x - x0, it.y - y0, i == sel) }
      c.font.color = RGSS::Color.new(255, 255, 255, 255)
    end

    def draw_item(c, it, x, y, selected)
      case it.kind
      when :frame
        return if draw_background(c, it, x, y, selected)
        c.fill_rect(x, y, it.w, it.h, RGSS::Color.new(16, 16, 48, 200))
        edge = RGSS::Color.new(255, 255, 255, 128)
        c.fill_rect(x, y, it.w, 1, edge)
        c.fill_rect(x, y + it.h - 1, it.w, 1, edge)
        c.fill_rect(x, y, 1, it.h, edge)
        c.fill_rect(x + it.w - 1, y, 1, it.h, edge)
      when :text, :button
        draw_background(c, it, x, y, selected) if it.kind == :button
        c.fill_rect(x, y, it.w, it.h, RGSS::Color.new(255, 255, 255, 64)) if selected
        color = item_color(it, selected)
        c.font.color = if it.kind == :button && !live?(it)
                         RGSS::Color.new(128, 128, 128, 255)
                       elsif color.nil?
                         RGSS::Color.new(255, 255, 255, 255)
                       else
                         text_color(color)
                       end
        button = it.kind == :button
        size = Renpy.screen_size_prop(Renpy::ScreenNode.new(button ? :textbutton : :text, nil, it.props, [], 0), it.scope)
        old = c.font.size
        c.font.size = size unless size.nil?
        pl, pt, pr, pb = button ? Renpy.screen_button_padding(it.props, it.scope) : [0, 0, 0, 0]
        align = item_align(it)
        lines = plain(it.text).split("\n")
        th = it.h - pt - pb
        row = lines.empty? ? th : th / lines.size
        lines.each_with_index { |l, k| c.draw_text(x + pl, y + pt + k * row, it.w - pl - pr, row, l, align) }
        c.font.size = old unless size.nil?
      when :image, :imagebutton
        name = it.kind == :imagebutton && selected && !it.image.nil? && !image(it.image).nil? ? it.image : it.text
        b = name.nil? ? nil : image(name)
        c.blt(x, y, b, RGSS::Rect.new(0, 0, b.width, b.height)) unless b.nil?
        c.fill_rect(x, y + it.h - 2, it.w, 2, RGSS::Color.new(255, 255, 255, 160)) if selected && name == it.text
      end
    end

    def text_color(hex)
      rgba = Renpy.style_rgba(hex)
      return RGSS::Color.new(255, 255, 255, 255) if rgba.nil?
      RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3])
    end
  end

  # The game's `screen main_menu()` as the title: Start() runs the game,
  # ShowMenu("load") opens the Load slot picker, Quit() ends the run.
  class ScreenMenuScene
    ACTIONS = %w[Start ShowMenu Quit SetVariable ToggleVariable SetScreenVariable ToggleScreenVariable
                 NullAction].freeze

    def initialize(project, screen, store, on_start, on_load)
      @project = project
      @store = store
      @on_start = on_start
      @on_load = on_load
      @picker = nil
      @view = ScreenView.new(project, screen, store, true, nil, lambda { |src| ScreenMenuScene.runs?(src) })
    end

    def self.runs?(src)
      Renpy.screen_actions(src).all? do |name, args|
        next false if args.nil? || !ACTIONS.include?(name)
        name != "ShowMenu" || Renpy.literal_of(args[0].to_s) == "load"
      end
    end

    def starts?
      @view.items.any? do |it|
        !it.action.nil? && Renpy.screen_actions(it.action).any? { |n, a| n == "Start" && !a.nil? }
      end
    end

    def dispose
      @view.dispose
    end

    def update
      if @picker
        update_picker
        return
      end
      it = @view.update
      run(it) unless it.nil? || it.action.nil?
    end

    private

    def run(it)
      $stderr.puts "[RENPY-SCREEN] main_menu pick #{it.text.inspect}"
      Renpy.screen_actions(it.action).each do |name, args|
        $stderr.puts "[RENPY-SCREEN] action #{name}(#{args.nil? ? '' : args.join(', ')})"
        case args.nil? ? nil : name
        when "Start"
          $stderr.puts "[RENPY-SCREEN] Start: label argument not supported; starting at start" unless args.empty?
          @view.dispose
          @on_start.call
          return
        when "ShowMenu"
          @picker = SlotPicker.new(@project, (1..Renpy::SAVE_SLOTS).to_a, "Load")
          return
        when "Quit"
          exit
        when "SetVariable", "ToggleVariable", "SetScreenVariable", "ToggleScreenVariable"
          RenpyVN.screen_set(name, args, it.scope, @store, @view)
        when "NullAction"
          nil
        else
          $stderr.puts "[RENPY-SCREEN] action #{name}: not supported at the title; ignored"
        end
      end
      @view.refresh(@store)
    end

    # An empty slot stays open (nothing to load), like a disabled button.
    def update_picker
      r = @picker.update
      return if r.nil?
      if r == :cancel
        @picker.dispose
        @picker = nil
      elsif Renpy.parse_save(@project.dir, r)
        @picker.dispose
        @picker = nil
        @view.dispose
        @on_load.call(r)
      end
    end
  end

  # SetVariable / ToggleVariable on the store, SetScreenVariable /
  # ToggleScreenVariable on view's locals; values read scope. Returns the
  # store name set, nil otherwise.
  def self.screen_set(name, args, scope, store, view)
    var = Renpy.literal_of(args[0].to_s)
    toggle = name.start_with?("Toggle")
    if var.nil? || (!toggle && args.size < 2)
      $stderr.puts "[RENPY-SCREEN] #{name}: needs a name string#{toggle ? '' : ' and a value'}"
      return nil
    end
    target = name.end_with?("ScreenVariable") ? view.locals : store
    v = toggle ? !Renpy::Expr.truthy?(target[var]) : Renpy::Expr.value(args[1], scope)
    target[var] = v
    target.equal?(store) ? var : nil
  end

  # The game's main_menu screen as a scene, or nil (logged) when the game
  # has none, the subset cannot draw all of it, or it offers no Start().
  def self.game_main_menu(project, on_start, on_load)
    sc = project.screens["main_menu"]
    return nil if sc.nil?
    probs = Renpy.screen_problems(sc, project.screens)
    unless probs.empty?
      $stderr.puts "[RENPY-SCREEN] main_menu: not drawable (#{probs.join(', ')}); built-in title"
      return nil
    end
    scene = ScreenMenuScene.new(project, sc, Renpy.title_store(project), on_start, on_load)
    unless scene.starts?
      $stderr.puts "[RENPY-SCREEN] main_menu: no Start() button; built-in title"
      scene.dispose
      return nil
    end
    $stderr.puts "[RENPY-SCREEN] main_menu: the game's screen is the title"
    scene
  end

  class PlayScene
    GAME_ACTIONS = %w[Return Jump SetVariable ToggleVariable SetScreenVariable ToggleScreenVariable
                      NullAction Show Hide ShowMenu Quit].freeze

    # Whether a called or shown screen can run every action in src.
    def self.runs?(src)
      Renpy.screen_actions(src).all? do |name, args|
        next false if args.nil? || !GAME_ACTIONS.include?(name)
        name != "ShowMenu" || Renpy.literal_of(args[0].to_s) == "save"
      end
    end

    private

    # `call screen`: modal until a Return or Jump action ends it. A screen
    # that is missing, or has neither a button to pick nor a timer, would
    # wait forever, so it is logged and the script goes on.
    def call_screen(name, args = nil)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] call: no screen #{name.inspect}"
        return false
      end
      view = ScreenView.new(@project, sc, @store, true, Renpy.screen_arg_values(args, @store),
                            lambda { |src| PlayScene.runs?(src) })
      if view.active.empty? && !view.timed?
        $stderr.puts "[RENPY-SCREEN] call #{name}: no button with an action; continuing"
        view.dispose
        return false
      end
      $stderr.puts "[RENPY-SCREEN] call #{name}"
      @screen_call = view
      true
    end

    def show_screen(name, args = nil)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] show: no screen #{name.inspect}"
        return
      end
      @screens_shown[name].dispose if @screens_shown.key?(name)
      @screens_shown[name] = ScreenView.new(@project, sc, @store, false, Renpy.screen_arg_values(args, @store),
                                            lambda { |src| PlayScene.runs?(src) })
      $stderr.puts "[RENPY-SCREEN] show #{name}"
    end

    def hide_screen(name)
      view = @screens_shown.delete(name)
      if view.nil?
        $stderr.puts "[RENPY-SCREEN] hide: #{name.inspect} is not shown"
      else
        view.dispose
        $stderr.puts "[RENPY-SCREEN] hide #{name}"
      end
    end

    # Timers of shown screens run every frame; Return and Jump only end a
    # called screen, so from here they are logged and dropped.
    def tick_screens
      @screens_shown.values.each do |v|
        it = v.tick
        next if it.nil? || it.action.nil?
        ending = run_screen_item(it, v)
        $stderr.puts "[RENPY-SCREEN] #{v.name}: Return/Jump outside call screen; ignored" unless ending.nil?
      end
    end

    # While a screen is called the scene also holds @waiting, so every
    # `step until @waiting ...` stops; it is cleared when the call ends.
    def update_screen_call
      it = @screen_call.update
      return if it.nil? || it.action.nil?
      $stderr.puts "[RENPY-SCREEN] call pick #{it.text.inspect}" if it.kind == :button || it.kind == :imagebutton
      ending = run_screen_item(it, @screen_call)
      if ending.nil?
        @screen_call.refresh(@store)
        @screens_shown.each_value { |v| v.refresh(@store) }
        return
      end
      @screen_call.dispose
      @screen_call = nil
      @waiting = false
      @pc = ending if ending.is_a?(Integer)
      @screens_shown.each_value { |v| v.refresh(@store) }
      advance
    end

    # Runs an item's actions in order; :return or a jump target pc ends the
    # call, the last one wins.
    def run_screen_item(it, view)
      ending = nil
      Renpy.screen_actions(it.action).each do |name, args|
        r = run_screen_action(name, args, it.scope, view)
        ending = r unless r.nil?
      end
      ending
    end

    # Runs one action against scope; :return or a jump target pc ends the
    # call, nil not.
    def run_screen_action(name, args, scope, view)
      shown = args.nil? ? name : "#{name}(#{args.join(', ')})"
      $stderr.puts "[RENPY-SCREEN] action #{shown}"
      case args.nil? ? nil : name
      when "Return"
        v = args.empty? ? nil : Renpy::Expr.value(args[0], scope)
        @store["_return"] = v
        @constants.delete("_return")
        :return
      when "Jump"
        label = Renpy.literal_of(args[0].to_s)
        target = label.nil? ? nil : @project.labels[label]
        if target.nil?
          $stderr.puts "[RENPY-SCREEN] Jump: unknown label #{args[0].to_s.inspect}"
          return nil
        end
        target
      when "SetVariable", "ToggleVariable", "SetScreenVariable", "ToggleScreenVariable"
        var = RenpyVN.screen_set(name, args, scope, @store, view)
        unless var.nil?
          @constants.delete(var)
          $stderr.puts "[RENPY-VAR] #{var} = #{Renpy::Expr.repr(@store[var])}"
        end
        nil
      when "Show", "Hide"
        scr = Renpy.literal_of(args[0].to_s)
        if scr.nil?
          $stderr.puts "[RENPY-SCREEN] #{name}: needs a screen name string"
        elsif name == "Show"
          show_screen(scr)
        else
          hide_screen(scr)
        end
        nil
      when "ShowMenu"
        if Renpy.literal_of(args[0].to_s) == "save" && @picker.nil?
          @picker = SlotPicker.new(@project, (Renpy::AUTO_SLOT + 1..Renpy::SAVE_SLOTS).to_a, "Save")
        else
          $stderr.puts "[RENPY-SCREEN] action #{shown}: not supported; ignored"
        end
        nil
      when "Quit"
        exit
      when "NullAction"
        nil
      else
        $stderr.puts "[RENPY-SCREEN] action #{shown}: not supported; ignored"
        nil
      end
    end

    # The game's `screen choice(items)` for a menu's rows, or nil to use
    # the built-in window: its problems are logged once, and a screen that
    # does not draw one button per row is not used.
    def choice_screen_view(rows)
      sc = @project.screens["choice"]
      return nil if sc.nil? || @choice_screen_off
      probs = Renpy.screen_problems(sc, @project.screens)
      unless probs.empty?
        $stderr.puts "[RENPY-SCREEN] choice: not drawable (#{probs.join(', ')}); built-in choice window"
        @choice_screen_off = true
        return nil
      end
      view = ScreenView.new(@project, sc, @store, false, [[Renpy.choice_items(rows.map { |r| r[0] })], {}])
      n = view.items.select { |it| it.action.to_s.start_with?("_choice(") }.size
      if n != rows.size
        $stderr.puts "[RENPY-SCREEN] choice: drew #{n} of #{rows.size} options; built-in choice window"
        view.dispose
        return nil
      end
      $stderr.puts "[RENPY-SCREEN] choice: #{rows.size} options through the game's screen"
      view
    end

    # The game's `screen say(who, what)` sets where the dialogue window sits
    # and its width (and height, when the screen fixes one); the window's
    # text drawing, paging and stages stay built in. Only a window holding
    # `text what id "what"` with its own position and width counts.
    def apply_say_screen
      @say_h = SAY_H
      @say_bottom = RGSS::Graphics.height
      sc = @project.screens["say"]
      return if sc.nil?
      geo = say_screen_window(sc)
      if geo.is_a?(String)
        $stderr.puts "[RENPY-SCREEN] say: #{geo}; built-in say window"
        return
      end
      x, y, w, h, fixed_h = geo
      @say_h = h if fixed_h
      @say_bottom = y + h
      @say_bottom = @say_h if @say_bottom < @say_h
      vis = @say.visible
      @say.dispose
      @say = RenpyVN.text_window(x, @say_bottom - @say_h, w, @say_h)
      @say.visible = vis
      $stderr.puts "[RENPY-SCREEN] say: window #{x},#{y} #{w}x#{h} from the game's screen"
    end

    # [x, y, w, h, height fixed?] of the say screen's dialogue window, or
    # why it is not used.
    def say_screen_window(sc)
      c = @say.contents
      ctx = { store: @store, screens: @project.screens, timers: [], keys: [], styles: @project.styles,
              measure: lambda { |s, _size| [c.text_size(s).width + 2, ROW_H] }, image: lambda { |_n| nil } }
      scope = Renpy::ScreenScope.new(Renpy.screen_bind(sc, ["Who", "What"], {}, @store), @store, @store)
      items = Renpy.screen_layout(sc, scope, ctx, RGSS::Graphics.width, RGSS::Graphics.height)
      what = items.find { |it| it.kind == :text && Renpy.literal_of(it.props["id"].to_s) == "what" }
      return "no text with id \"what\"" if what.nil?
      win = nil
      items.each do |it|
        next unless it.kind == :frame && it.x <= what.x && it.y <= what.y &&
                    it.x + it.w >= what.x + what.w && it.y + it.h >= what.y + what.h
        win = it if win.nil? || it.w * it.h < win.w * win.h
      end
      return "the \"what\" text is in no window" if win.nil?
      pr = win.props
      unless %w[xalign yalign align xpos ypos pos area xcenter ycenter].any? { |k| pr.key?(k) }
        return "its window takes its place from styles"
      end
      return "its window takes its width from styles" unless %w[xsize xfill xysize area].any? { |k| pr.key?(k) }
      return "its window is #{win.w}x#{win.h}, too small" if win.w < 64 || win.h < 32
      [win.x, win.y, win.w, win.h, %w[ysize yfill xysize area].any? { |k| pr.key?(k) }]
    end
  end
end
