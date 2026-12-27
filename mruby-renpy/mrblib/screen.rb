# Ren'Py screen language, a subset (renpy.org/doc/html/screens.html):
# `screen name(params):` blocks parse into a ScreenNode tree (pure, so the
# CRuby harness covers it), Renpy.screen_layout places the tree's
# displayables on the screen, and ScreenView draws the result for `call
# screen` / `show screen`, the game's main_menu, choice and say screens.
module Renpy
  # kind: :screen, the containers :vbox :hbox :frame :window :fixed :grid
  # :side :viewport :vpgrid :button, the displayables :text :textbutton
  # :imagebutton :null :add :bar :vbar :input :hotspot :hotbar, and the statements :if :elif
  # :else :for :python :default :use :transclude :key :timer :on. arg: the text / button label / image source, an if
  # condition, [target, iterable] for a for, [[indent, code], ...] for
  # python, [name, expr] for default, [name, args source] for use, the
  # positional sources of grid/side, the key or the timer delay. props:
  # property name -> source text, `action` included. prefix: the
  # style_prefix in effect (style.rb).
  ScreenNode = Struct.new(:kind, :arg, :props, :children, :line_no, :prefix, :tfs)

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
  # read; props: the node's; image: an imagebutton's hover image name;
  # clip: the [x, y, w, h] a viewport shows of it (nil: all); extra: a bar's
  # or viewport's state (screen_bar_spec, screen_lay_viewport); vp: the key
  # of the innermost viewport holding it. Kinds also :bar and :viewport.
  ScreenItem = Struct.new(:kind, :x, :y, :w, :h, :text, :action, :scope, :props, :image, :clip, :extra, :vp, :tf)
  # place: the properties that place it, where its node's do not.
  ScreenBox = Struct.new(:w, :h, :items, :place)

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
                        "side" => :side, "viewport" => :viewport, "vpgrid" => :vpgrid,
                        "button" => :button, "imagemap" => :imagemap, "drag" => :drag, "draggroup" => :draggroup, "areapicker" => :areapicker,
                        "nearrect" => :nearrect }.freeze
  # Positional arguments a container takes before its properties.
  SCREEN_CONTAINER_ARGS = { "grid" => 2, "side" => 1 }.freeze
  # `label` is a text in a window of its own (Renpy.screen_label_box).
  SCREEN_LEAVES = { "text" => :text, "label" => :label, "textbutton" => :textbutton,
                    "null" => :null, "add" => :add, "imagebutton" => :imagebutton,
                    "bar" => :bar, "vbar" => :vbar, "scrollbar" => :scrollbar, "vscrollbar" => :vscrollbar,
                    "input" => :input, "hotspot" => :hotspot, "hotbar" => :hotbar,
                    "mousearea" => :mousearea, "dismiss" => :dismiss }.freeze
  SCREEN_NO_ARG = %i[null imagebutton bar vbar scrollbar vscrollbar input mousearea dismiss].freeze
  # Two-word statements that would otherwise read as `property value`.
  SCREEN_STATEMENTS = %w[use has key on timer default transclude python for].freeze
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
      m = a.match(/\A(\**)([A-Za-z_]\w*)\s*(?:=\s*(.+))?\z/m)
      next [a, nil] if m.nil?
      m[1].empty? ? [m[2], m[3]] : [m[2], m[3], m[1]]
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
      elsif body == "pass"
        # Screen language's empty statement (`frame:` + `pass`).
        nil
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
      elsif (m = body.match(/\A(if|elif|showif)\s+(.+)\z/m))
        node = ScreenNode.new(m[1].to_sym, m[2], {}, [], ln)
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
      elsif (word == "key" || word == "timer" || word == "on") && toks.size >= 2
        node = ScreenNode.new(word.to_sym, toks[1], {}, [], ln)
        screen_props(node, toks[2..], ignored, ln)
      elsif word == "has" && SCREEN_CONTAINERS.key?(toks[1].to_s)
        rest = toks[2..]
        n = SCREEN_CONTAINER_ARGS[toks[1]] || 0
        box = ScreenNode.new(SCREEN_CONTAINERS[toks[1]], n.zero? ? nil : rest[0, n], {}, [], ln)
        screen_props(box, rest[n..] || [], ignored, ln)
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
      elsif opens && toks == %w[at transform]
        rest = i
        i += 1 while i < lines.size && lines[i][1] > ind
        instrs, bad = ATL.parse(lines[rest...i])
        bad.each { |l, t| $stderr.puts "[RENPY-ATL] at transform (line #{l}): #{t}: not read" }
        parent.props["at transform"] = instrs
        next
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
  # values are simple expressions, so a space at depth 0 ends one, save after
  # a comma (`at a, b`).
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
        unless buf.end_with?(",")
          out.push(buf) unless buf.empty?
          buf = ""
        end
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

  # What a button's action list comes to: If() and the wrappers
  # (SelectedIf, SensitiveIf, InvertSelected) around other actions, and the
  # actions that set or toggle a value.
  module Action
    DATA = %w[SetVariable ToggleVariable SetScreenVariable ToggleScreenVariable SetLocalVariable ToggleLocalVariable
              SetField ToggleField SetDict ToggleDict AddToSet RemoveFromSet ToggleSetMembership].freeze
    # Arguments before the value, by the kind of place.
    PLACE_ARGS = { "Variable" => 1, "ScreenVariable" => 1, "LocalVariable" => 1, "Field" => 2, "Dict" => 2 }.freeze

    def self.parts(src)
      s = src.to_s.strip
      s.start_with?("[") && s.end_with?("]") ? Renpy.split_args(s[1...-1]) : [s]
    end

    # Whether an argument is itself an action (or a list), not a condition.
    def self.action?(src)
      return true if src.start_with?("[")
      name, args = Renpy.screen_actions(src)[0]
      !args.nil? && name.split(".").last.match?(/\A[A-Z]/)
    end

    # The action If(condition, true, false) stands for.
    def self.chosen(args, scope)
      yes = Expr.truthy?(Expr.value(args[0], scope))
      keyword(args, yes ? 1 : 2, yes ? "true" : "false") || "None"
    end

    # Argument i, or the one given as key=; nil without either.
    def self.keyword(args, i, key)
      args.each do |a|
        m = a.match(/\A#{key}\s*=(?!=)\s*(.+)\z/m)
        return m[1] unless m.nil?
      end
      a = args[i]
      a.nil? || a.match?(/\A[A-Za-z_]\w*\s*=(?!=)/) ? nil : a
    end

    # The source of what a button runs, the wrappers taken off; nil for an
    # insensitive one.
    def self.runnable(src, scope)
      return nil unless sensitive?(src, scope)
      list = parts(src)
      out = flat(list, scope)
      return "NullAction()" if out.empty?
      return src if out == list
      out.size == 1 ? out[0] : "[#{out.join(', ')}]"
    end

    def self.flat(list, scope)
      list.flat_map do |p|
        name, args = Renpy.screen_actions(p)[0]
        if args.nil?
          v = held(p, scope)
          v.nil? ? (p == "None" ? [] : [p]) : flat(parts(v), scope)
        elsif name == "If"
          flat(parts(chosen(args, scope)), scope)
        elsif wrapper?(name)
          action?(args[0].to_s) ? flat(parts(args[0]), scope) : []
        else
          [p]
        end
      end
    end

    def self.wrapper?(name)
      name == "SelectedIf" || name == "SensitiveIf" || name == "InvertSelected"
    end

    # The source of the ScreenAction a name stands for, else nil.
    def self.held(src, scope)
      return nil unless src.match?(/\A[A-Za-z_][\w.]*\z/) && scope.key?(src)
      v = scope[src]
      return v.src if v.is_a?(ScreenAction)
      v.nil? ? "None" : nil
    end

    # renpy.is_sensitive: a SensitiveIf decides for its whole list. What only
    # the view knows (ScreenView#live?) is left out.
    def self.sensitive?(src, scope)
      list = parts(src)
      return part_sensitive?(list[0], scope) if list.size == 1
      list.each do |p|
        return part_sensitive?(p, scope) if Renpy.screen_actions(p)[0][0] == "SensitiveIf"
      end
      list.all? { |p| p == "None" || part_sensitive?(p, scope) }
    end

    def self.part_sensitive?(p, scope)
      return false if p == "None"
      name, args = Renpy.screen_actions(p)[0]
      if args.nil?
        v = held(p, scope)
        return v.nil? || sensitive?(v, scope)
      end
      case name
      when "If" then sensitive?(chosen(args, scope), scope)
      when "SensitiveIf"
        action?(args[0].to_s) ? sensitive?(args[0], scope) : Expr.truthy?(Expr.value(args[0], scope))
      when "SelectedIf", "InvertSelected" then !action?(args[0].to_s) || sensitive?(args[0], scope)
      when "AddToSet" then !member?(args, scope)
      when "RemoveFromSet" then member?(args, scope)
      else true
      end
    end

    # renpy.is_selected: a SelectedIf decides for its whole list, else any
    # action in it does. The block answers for an action not known here.
    def self.selected?(src, scope, store, locals, &blk)
      list = parts(src)
      list.each do |p|
        name, args = Renpy.screen_actions(p)[0]
        next if name != "SelectedIf" || args.nil?
        return selected?(args[0], scope, store, locals, &blk) if action?(args[0].to_s)
        return Expr.truthy?(Expr.value(args[0], scope))
      end
      list.any? { |p| part_selected?(p, scope, store, locals, &blk) }
    end

    def self.part_selected?(p, scope, store, locals, &blk)
      name, args = Renpy.screen_actions(p)[0]
      if args.nil?
        v = held(p, scope)
        return v.nil? ? yield(p) : selected?(v, scope, store, locals, &blk)
      end
      case name
      when "If" then selected?(chosen(args, scope), scope, store, locals, &blk)
      when "InvertSelected" then !selected?(args[0], scope, store, locals, &blk)
      when "SensitiveIf" then action?(args[0].to_s) && selected?(args[0], scope, store, locals, &blk)
      when "ToggleSetMembership" then member?(args, scope)
      when "AddToSet", "RemoveFromSet" then false
      else DATA.include?(name) ? at_value?(name, args, scope, store, locals) : yield(p)
      end
    end

    def self.member?(args, scope)
      Expr.contains?(Expr.value(args[0], scope), Expr.value(args[1].to_s, scope))
    rescue ExprError => e
      $stderr.puts "[RENPY-SCREEN] #{args.join(', ')}: #{e.message}"
      false
    end

    # A value that cannot be read is not the one the action sets, as in
    # Ren'Py.
    def self.at_value?(name, args, scope, store, locals)
      kind = name.sub(/\A(Set|Toggle)/, "")
      n = PLACE_ARGS[kind]
      return false if args.size < n
      cur = read(kind, args, scope, store, locals)
      want = name.start_with?("Set") ? args[n] : keyword(args, n, "true_value")
      return Expr.truthy?(cur) if name.start_with?("Toggle") && (want.nil? || want == "None")
      !want.nil? && Expr.eq?(cur, Expr.value(want, scope))
    rescue ExprError
      false
    end

    def self.read(kind, args, scope, store, locals)
      return Expr.index(Expr.value(args[0], scope), Expr.value(args[1], scope)) if kind == "Dict"
      name = Expr.to_str(Expr.value(args[kind == "Field" ? 1 : 0], scope))
      return locals[name] if kind == "ScreenVariable" || kind == "LocalVariable"
      obj, field = kind == "Field" ? [args[0], name] : owner(name)
      return Expr.value(name, store) if obj.nil?
      found, o = object(obj, kind == "Field" ? scope : store)
      found ? Python.getattr(o, field) : Expr.value("#{obj}.#{field}", store)
    end

    # "a.b.c" as ["a.b", "c"]; a plain name has no owner.
    def self.owner(name)
      dot = name.rindex(".")
      dot.nil? ? [nil, name] : [name[0...dot], name[(dot + 1)..]]
    end

    # [true, object] for one with attributes; a namespace such as persistent
    # keeps its fields in the store by their full names.
    def self.object(src, scope)
      if src.match?(/\A[A-Za-z_][\w.]*\z/)
        found, o = Expr.resolve(src, scope)
        return [found && Python.object?(o), o]
      end
      [true, Expr.value(src, scope)]
    end

    # Runs a DATA action. Returns the store name it set, else nil.
    def self.run(name, args, scope, store, locals)
      return change_set(name, args, scope) if name.include?("Set") && !name.start_with?("Set")
      kind = name.sub(/\A(Set|Toggle)/, "")
      n = PLACE_ARGS[kind]
      raise ExprError, "takes a value" if args.size < n + (name.start_with?("Set") ? 1 : 0)
      write(kind, args, scope, store, locals, new_value(name, kind, args, scope, store, locals, n))
    rescue ExprError => e
      $stderr.puts "[RENPY-SCREEN] #{name}(#{args.join(', ')}): #{e.message}"
      nil
    end

    def self.new_value(name, kind, args, scope, store, locals, n)
      return Expr.value(args[n], scope) if name.start_with?("Set")
      cur = read(kind, args, scope, store, locals)
      yes = keyword(args, n, "true_value")
      return !Expr.truthy?(cur) if yes.nil? || yes == "None"
      yes = Expr.value(yes, scope)
      no = keyword(args, n + 1, "false_value")
      return yes unless Expr.eq?(cur, yes)
      no.nil? ? nil : Expr.value(no, scope)
    end

    def self.write(kind, args, scope, store, locals, v)
      if kind == "Dict"
        Python.set_item(Expr.value(args[0], scope), Expr.value(args[1], scope), v)
        return nil
      end
      name = Expr.to_str(Expr.value(args[kind == "Field" ? 1 : 0], scope))
      if kind == "ScreenVariable" || kind == "LocalVariable"
        locals[name] = v
        return nil
      end
      obj, field = kind == "Field" ? [args[0], name] : owner(name)
      found, o = obj.nil? ? [false, nil] : object(obj, kind == "Field" ? scope : store)
      if found
        Python.setattr(o, field, v)
        return nil
      end
      full = obj.nil? ? field : "#{obj}.#{field}"
      store[full] = v
      full
    end

    def self.change_set(name, args, scope)
      set = Expr.value(args[0].to_s, scope)
      raise ExprError, "needs a set or a list" unless set.is_a?(Array)
      v = Expr.value(args[1].to_s, scope)
      i = set.index { |x| Expr.eq?(x, v) }
      if i.nil?
        set.push(v) unless name == "RemoveFromSet"
      elsif name != "AddToSet"
        set.delete_at(i)
      end
      nil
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

  def self.screen_tag(screen)
    screen.root.props["tag"] || screen.name
  end

  # Parameter name -> value for a screen shown with pos/kw values; a missing
  # one takes its default (evaluated against store) or None, logged.
  def self.screen_bind(screen, pos, kw, store)
    out = {}
    named = screen.params.map { |n, _, _| n }
    screen.params.each_with_index do |pr, i|
      name, default, stars = pr
      if stars == "**"
        out[name] = kw.reject { |k, _| named.include?(k) }
      elsif stars == "*"
        out[name] = pos[i..] || []
        pos = pos[0, i]
      elsif i < pos.size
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
    ctx[:tf_count] = {}
    ctx[:tf_used] = {}
    ctx[:nth] = {}
    pairs = screen_expand(screen.root.children, scope, ctx, [])
    box = screen_place_all(pairs, ctx, w, h, w, h)
    root = screen_at(screen.root, scope, ctx)
    unless root.equal?(screen.root)
      place = root.props.select { |k, _| SCREEN_PLACES.include?(k) }
      box = screen_group_box(box, place, root.tfs, scope, ctx, w, h) unless root.tfs.nil?
      place = box.place || place
      x = screen_place(place, scope, "x", box.w, w)
      y = screen_place(place, scope, "y", box.h, h)
      screen_slot(box, w, h, x, y)
      screen_shift(box, x, y, [])
    end
    items = box.items
    groups = ctx[:size_groups].nil? ? screen_size_groups(items) : nil
    return items if groups.nil?
    # Once more with the size_group widths known; what the first pass
    # collected is dropped.
    ctx[:size_groups] = groups
    %i[timers keys ons notes].each { |k| ctx[k] = [] if ctx.key?(k) }
    screen_layout(screen, scope, ctx, w, h)
  end

  # Children with the statements run: if/elif/else keep the branch that
  # holds, for repeats its body, use inlines the other screen, python and
  # default set names, key and timer go to ctx. Returns [node, scope] pairs
  # of the displayables.
  def self.screen_expand(children, scope, ctx, out)
    taken = false
    shows = false
    children.each do |ch|
      if ch.kind == :showif || (shows && (ch.kind == :elif || ch.kind == :else))
        shows = true
        on = (ch.kind == :showif || !taken) && (ch.kind == :else || Expr.truthy?(Expr.value(ch.arg, scope)))
        taken = ch.kind == :showif ? on : taken || on
        screen_showif(ch, on, scope, ctx, out)
        next
      end
      shows = false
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
      when :on
        (ctx[:ons] ||= []).push([ch, scope])
      else
        out.push([screen_at(screen_styled(ch, ctx), scope, ctx, ch.object_id), scope])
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
    unless node.tfs.nil?
      plain = ScreenNode.new(node.kind, node.arg, node.props, node.children, node.line_no, node.prefix)
      b = screen_measure(plain, scope, ctx, aw, ah)
      return screen_group_box(b, screen_placing(plain, b), node.tfs, scope, ctx, aw, ah)
    end
    return screen_capped(node, scope, ctx, aw, ah) if node.props.key?("xmaximum") || node.props.key?("ymaximum")
    case node.kind
    when :text
      s = screen_text(node.arg, scope)
      s, w, h = screen_in_face(node, "", scope, ctx) do
        mw, mh = ctx[:measure].call(s, screen_size_prop(node, scope))
        screen_wrap(node, scope, ctx, s, mw, mh, aw)
      end
      box = ScreenBox.new(w, h, [ScreenItem.new(:text, 0, 0, w, h, s, nil, scope, node.props, nil)])
    when :textbutton
      s = screen_text(node.arg, scope)
      w, h = screen_in_face(node, "text_", scope, ctx) { ctx[:measure].call(s, screen_size_prop(node, scope)) }
      pl, pt, pr, pb = screen_button_padding(node.props, scope)
      w = screen_group_w(node, scope, ctx, w + pl + pr)
      h += pt + pb
      act = screen_action_of(node, scope)
      box = ScreenBox.new(w, h, [ScreenItem.new(:button, 0, 0, w, h, s, act, scope, node.props, nil)])
    when :imagebutton
      idle = screen_button_image(node, scope, "idle")
      hover = screen_button_image(node, scope, "hover")
      w, h = idle.nil? ? [0, 0] : (ctx[:image].call(idle) || [0, 0])
      act = screen_action_of(node, scope)
      looks = screen_button_looks(node, scope, ctx)
      box = ScreenBox.new(w, h, [ScreenItem.new(:imagebutton, 0, 0, w, h, idle, act, scope, node.props, hover, nil, looks)])
    when :add
      # An unresolvable DIRECT displayable/screen-class constructor here (the
      # KS LanguageInformation-style screen block/dict call; synthetic
      # UnknownWidget in tests) is an intentional recovered skip: not fatal and
      # not a force-rendered placeholder. displayable_of returns nil for a name
      # the store/SDK does not define, and the image-name path's Expr.value
      # boundary logs "[RENPY] expr: ... call to X() not supported" and yields
      # nil, so the name.nil? return below lays out an empty box and the screen
      # keeps laying out. Screen python/$ dict statements recover the same way
      # at Python.run's per-statement "[RENPY-PY] skipped: ...} (call to X() not
      # supported)" boundary. Strict outside these screen/statement boundaries:
      # Expr.evaluate(defer:false) still raises UnsupportedCall (Expr.call's
      # final raise) and method/value dispatch (recv.foo()) is never deferred.
      cdd = PyLib.displayable_of(node.arg, scope)
      if cdd.nil?
        name = screen_add_name(node.arg, scope)
        return ScreenBox.new(0, 0, []) if name.nil?
        w, h = ctx[:image].call(name) || [0, 0]
        box = ScreenBox.new(w, h, [ScreenItem.new(:image, 0, 0, w, h, name, nil, scope, node.props, nil)])
      elsif cdd.is_a?(PyNative) && cdd.data[:type] == "Button"
        return screen_button_value(node, cdd.data[:args], scope, ctx, aw, ah)
      else
        box = PyLib.displayable_box(cdd, scope, node.props, aw, ah)
      end
    when :null
      box = ScreenBox.new(screen_int(node.props["width"], scope), screen_int(node.props["height"], scope), [])
    when :label
      return screen_label_box(node, scope, ctx, aw, ah)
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
    when :viewport, :vpgrid
      return screen_lay_viewport(node, scope, ctx, aw, ah)
    when :button
      return screen_lay_button(node, scope, ctx, aw, ah)
    when :imagemap
      return screen_lay_imagemap(node, scope, ctx, aw, ah)
    when :hotspot, :hotbar
      screen_note(ctx, "#{node.kind} (line #{node.line_no}): outside an imagemap; not drawn")
      box = ScreenBox.new(0, 0, [])
    when :drag
      return screen_lay_drag(node, scope, ctx, aw, ah)
    when :draggroup
      return screen_lay_draggroup(node, scope, ctx, aw, ah)
    when :areapicker
      return screen_lay_areapicker(node, scope, ctx, aw, ah)
    when :nearrect
      return screen_lay_nearrect(node, scope, ctx, aw, ah)
    when :mousearea, :dismiss
      # All of the room there is: neither draws anything.
      act = node.kind == :dismiss ? screen_action_of(node, scope) : nil
      box = ScreenBox.new(aw, ah, [ScreenItem.new(node.kind, 0, 0, aw, ah, "", act, scope, node.props, nil)])
    when :bar, :vbar, :scrollbar, :vscrollbar
      box = screen_bar_box(node, scope, ctx, aw, ah)
    when :input
      box = screen_input_box(node, scope, ctx)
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
  # the box is w x h. reach: its place is how far they go, [x, y].
  def self.screen_place_all(pairs, ctx, cw, ch, w, h, reach = false)
    items = []
    far = [0, 0]
    pairs.each do |n, s|
      b = screen_measure(n, s, ctx, cw, ch)
      x = screen_place(screen_placing(n, b), s, "x", b.w, cw)
      y = screen_place(screen_placing(n, b), s, "y", b.h, ch)
      x, y = screen_drag_place(n, s, b, x, y) if n.kind == :drag
      screen_slot(b, cw, ch, x, y)
      screen_shift(b, x, y, items)
      far = [[far[0], x + b.w].max, [far[1], y + b.h].max]
    end
    ScreenBox.new(w, h, items, reach ? far : nil)
  end

  def self.screen_shift(box, x, y, items)
    last = nil
    box.items.each do |it|
      items.push(it)
      u = screen_unit(it)
      next if u.equal?(last)
      last = u
      u.x += x
      u.y += y
      c = u.clip
      u.clip = [c[0] + x, c[1] + y, c[2], c[3]] unless c.nil?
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
        screen_shift(b, screen_place(screen_placing(n, b), s, "x", b.w, w), off, items)
        off += b.h + gap
      else
        screen_shift(b, off, screen_place(screen_placing(n, b), s, "y", b.h, h), items)
        off += b.w + gap
      end
    end
    ScreenBox.new(w, h, items)
  end

  # `grid cols rows`: row-major cells as big as the biggest child; a vpgrid
  # passes its cols and leaves the sizing to its viewport.
  def self.screen_lay_grid(node, scope, ctx, aw, ah, cols = nil)
    sized = cols.nil?
    cols = screen_int(node.arg[0], scope) if sized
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
      x = (i % cols) * (cw + xgap) + screen_place(screen_placing(n, b), s, "x", b.w, cw)
      y = (i / cols) * (ch + ygap) + screen_place(screen_placing(n, b), s, "y", b.h, ch)
      screen_shift(b, x, y, items)
    end
    w = used.zero? ? 0 : used * cw + (used - 1) * xgap
    h = rows.zero? ? 0 : rows * ch + (rows - 1) * ygap
    return ScreenBox.new(w, h, items) unless sized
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
    pl, pt, pr, pb = screen_padding(node.props, scope, 0)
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
      screen_shift(b, pl + screen_place(screen_placing(n, b), s, "x", b.w, cw), pt + screen_place(screen_placing(n, b), s, "y", b.h, ch), items)
    end
    ScreenBox.new(w, h, items + screen_foreground(node, nil, scope, w, h))
  end

  # The properties that place node's box: an added displayable's carry its
  # own position (PyLib.added_props).
  def self.screen_placing(node, box)
    return box.place unless box.place.nil?
    it = node.kind == :add ? box.items[0] : nil
    !it.nil? && it.kind == :cdd ? it.props : node.props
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

  # The source of what the button runs; `action i.action` names a
  # ScreenAction a caller handed in, and nil is an insensitive button.
  def self.screen_action_of(node, scope)
    src = node.props["action"]
    src.nil? ? nil : Action.runnable(src, scope)
  end

  # A Button object (Gallery.make_button) as the `button` it stands for. Where
  # it asks to be placed goes for the `add` that shows it.
  def self.screen_button_value(node, args, scope, ctx, aw, ah)
    child, action, front, more = args
    more.each { |k, v| node.props[k] ||= Expr.repr(v) if PyLib::PLACE_PROPS.include?(k) }
    names = { "_btn_child" => child, "_btn_action" => action, "_btn_front" => front }
    fronts = more.reject { |k, v| v.nil? || !k.end_with?("_foreground") }
    fronts.each { |k, v| names["_btn_#{k}"] = v }
    inner = ScreenScope.new(names, scope, ctx[:store])
    adds = [child.nil? ? nil : "_btn_child", front.nil? ? nil : "_btn_front"].compact.map { |n| ScreenNode.new(:add, n, {}, [], node.line_no) }
    size = adds.empty? ? ScreenBox.new(0, 0, []) : screen_measure(adds[0], inner, ctx, aw, ah)
    face = ScreenNode.new(:fixed, nil, { "xysize" => "(#{size.w}, #{size.h})" }, adds, node.line_no)
    props = { "background" => "None", "padding" => "(0, 0, 0, 0)" }
    fronts.each_key { |k| props[k] = "_btn_#{k}" }
    props["action"] = "_btn_action" unless action.nil?
    screen_measure(ScreenNode.new(:button, nil, props, [face], node.line_no), inner, ctx, aw, ah)
  end

  # An imagebutton's idle/hover image: its own property, or `auto` with
  # %s replaced by the state.
  def self.screen_button_image(node, scope, state)
    src = node.props[state]
    return screen_text(src, scope) unless src.nil?
    auto = node.props["auto"]
    auto.nil? ? nil : screen_text(auto, scope).gsub("%s", state)
  end

  # The pictures an imagebutton has for its other states, as { look: }; an
  # `auto` one only where the game has it. nil without any.
  def self.screen_button_looks(node, scope, ctx)
    out = {}
    %w[selected_idle selected_hover insensitive].each do |st|
      name = screen_button_image(node, scope, st)
      next if name.nil?
      known = !node.props[st].nil? || (!ctx[:has_image].nil? && ctx[:has_image].call(name))
      out[st] = name if known
    end
    out.empty? ? nil : { look: out }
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

  # ---- Screen elements: viewport, vpgrid, button, bar, input, `at`, text
  # wrapping. Notes go to ctx[:notes]; a view logs each once.

  def self.screen_note(ctx, msg)
    (ctx[:notes] ||= []).push(msg)
  end

  # Runs the block with ctx[:face], which has it measure in node's font.
  def self.screen_in_face(node, pre, scope, ctx, &blk)
    return yield if ctx[:face].nil? || %w[font bold italic].none? { |k| node.props.key?("#{pre}#{k}") }
    ctx[:face].call(node.props, pre, scope, blk)
  end

  # A text wider than its room (xmaximum, else xsize, else what its
  # container offers) wraps through ctx[:wrap] (text, size, width -> the
  # rows joined by "\n"); without one, or with room to spare, it stays.
  def self.screen_wrap(node, scope, ctx, s, w, h, aw)
    lim = nil
    lim = screen_px(Expr.value(node.props["xmaximum"], scope), aw) if node.props.key?("xmaximum")
    lim = screen_size(node, scope, "x", aw) if lim.nil?
    lim = aw if lim.nil?
    return [s, w, h] if ctx[:wrap].nil? || lim <= 0 || w <= lim
    size = screen_size_prop(node, scope)
    s = ctx[:wrap].call(s, size, lim)
    w, h = ctx[:measure].call(s, size)
    [s, w, h]
  end

  # `viewport` / `vpgrid`: its children (a grid for vpgrid) laid out at
  # their natural size, scrolled by ctx[:scroll][key] and clipped to the
  # viewport, which fills its room unless it sets a size. Items scrolled
  # out of view stay, with an empty clip, so the cursor can reach them.
  def self.screen_lay_viewport(node, scope, ctx, aw, ah)
    w = screen_size(node, scope, "x", aw) || aw
    h = screen_size(node, scope, "y", ah) || ah
    edge = Expr.value(node.props["edgescroll"], scope) if node.props.key?("edgescroll")
    unless edge.nil? || (edge.is_a?(Array) && edge.size == 2 && edge.all? { |n| n.is_a?(Numeric) && n > 0 })
      screen_note(ctx, "viewport edgescroll: expected positive (distance, speed), no custom speed function")
      edge = nil
    end
    draggable = node.props.key?("draggable") && Expr.truthy?(Expr.value(node.props["draggable"], scope))
    # The axis mousewheel scrolls: True and "change" are vertical.
    wheel = node.props.key?("mousewheel") ? Expr.value(node.props["mousewheel"], scope) : false
    wheel = Expr.truthy?(wheel) ? (wheel.to_s.start_with?("horizontal") ? "x" : "y") : nil
    content = if node.kind == :vpgrid
                screen_vpgrid_box(node, scope, ctx, w, h)
              else
                room = node.props.key?("child_size") ? Expr.value(node.props["child_size"], scope) : [nil, nil]
                rw = room[0].nil? ? w : screen_px(room[0], w)
                rh = room[1].nil? ? h : screen_px(room[1], h)
                screen_place_all(screen_expand(node.children, scope, ctx, []), ctx, rw, rh, w, h, true)
              end
    cw, ch = content.place || [0, 0]
    content.items.map { |it| screen_unit(it) }.each do |u|
      ch = u.y + u.h if u.y + u.h > ch
      cw = u.x + u.w if u.x + u.w > cw
    end
    key = "#{node.kind}:#{node.line_no}"
    scroll = ctx[:scroll] || {}
    max = ch > h ? ch - h : 0
    xmax = cw > w ? cw - w : 0
    off = screen_scrolled(node, scope, scroll, key, "yinitial", max)
    xoff = screen_scrolled(node, scope, scroll, "x #{key}", "xinitial", xmax)
    bars = node.props.key?("scrollbars") ? (Renpy.literal_of(node.props["scrollbars"]) || node.props["scrollbars"]) : ""
    ex = { key: key, off: off, max: max, xoff: xoff, xmax: xmax, scrollbars: bars, wheel: wheel, draggable: draggable, edge: edge }
    items = [ScreenItem.new(:viewport, 0, 0, w, h, nil, nil, scope, node.props, nil, nil, ex, nil)]
    last = nil
    content.items.each do |it|
      it.vp = key if it.vp.nil?
      items.push(it)
      u = screen_unit(it)
      next if u.equal?(last)
      last = u
      u.x -= xoff
      u.y -= off
      unless it.tf.nil?
        # A turned picture may leave its box, so only the viewport cuts it.
        c = u.clip
        u.clip = c.nil? ? [0, 0, w, h] : screen_clip([c[0] - xoff, c[1] - off, c[2], c[3]], [0, 0, w, h])
        u.slot = nil
        next
      end
      c = it.clip.nil? ? [it.x, it.y, it.w, it.h] : [it.clip[0] - xoff, it.clip[1] - off, it.clip[2], it.clip[3]]
      it.clip = screen_clip(c, [0, 0, w, h])
    end
    ScreenBox.new(w, h, items)
  end

  # How far a viewport is scrolled along an axis: scroll[key], at first init.
  def self.screen_scrolled(node, scope, scroll, key, init, max)
    off = scroll[key]
    off = screen_px(node.props.key?(init) ? Expr.value(node.props[init], scope) : 0, max) if off.nil?
    off = [[off, max].min, 0].max
    # Most viewports have nothing to scroll across.
    scroll[key] = off if max > 0 || init == "yinitial"
    off
  end

  # Rect a cut to rect b; no overlap gives a zero-sized rect.
  def self.screen_clip(a, b)
    x0 = a[0] > b[0] ? a[0] : b[0]
    y0 = a[1] > b[1] ? a[1] : b[1]
    x1 = a[0] + a[2] < b[0] + b[2] ? a[0] + a[2] : b[0] + b[2]
    y1 = a[1] + a[3] < b[1] + b[3] ? a[1] + a[3] : b[1] + b[3]
    [x0, y0, x1 > x0 ? x1 - x0 : 0, y1 > y0 ? y1 - y0 : 0]
  end

  # vpgrid takes `cols` (or `rows`) as properties; its children fill a grid.
  def self.screen_vpgrid_box(node, scope, ctx, w, h)
    cols = node.props.key?("cols") ? screen_int(node.props["cols"], scope) : 0
    if cols < 1 && node.props.key?("rows")
      # Counting the children runs their statements once more, into a
      # scratch ctx so no timer or key is collected twice.
      n = screen_expand(node.children, scope, ctx.merge(timers: [], keys: [], ons: [], notes: []), []).size
      rows = screen_int(node.props["rows"], scope)
      cols = rows < 1 ? 1 : (n + rows - 1) / rows
    end
    cols = 1 if cols < 1
    screen_lay_grid(node, scope, ctx, w, h, cols)
  end

  # A `button:` block: its children laid out like a frame's (padding 0
  # unless set) over one :button item, labelled by its first text.
  def self.screen_lay_button(node, scope, ctx, aw, ah)
    pad = node.props.key?("padding") ? screen_int(node.props["padding"], scope) : 0
    fw = screen_size(node, scope, "x", aw)
    fh = screen_size(node, scope, "y", ah)
    kids = screen_expand(node.children, scope, ctx, []).map do |n, s|
      [n, s, screen_measure(n, s, ctx, (fw || aw) - pad * 2, (fh || ah) - pad * 2)]
    end
    cw = 0
    ch = 0
    label = nil
    kids.each do |_n, _s, b|
      cw = b.w if b.w > cw
      ch = b.h if b.h > ch
      b.items.each { |it| label = it.text if label.nil? && it.kind == :text }
    end
    cw = fw - pad * 2 unless fw.nil?
    ch = fh - pad * 2 unless fh.nil?
    w = cw + pad * 2
    h = ch + pad * 2
    items = [ScreenItem.new(:button, 0, 0, w, h, label.to_s, screen_action_of(node, scope),
                            scope, node.props, nil, nil, { container: true }, nil)]
    kids.each do |n, s, b|
      screen_shift(b, pad + screen_place(screen_placing(n, b), s, "x", b.w, cw), pad + screen_place(screen_placing(n, b), s, "y", b.h, ch), items)
    end
    items.concat(screen_foreground(node, items[0], scope, w, h))
    items[0].extra[:kids] = items.size - 1
    ScreenBox.new(w, h, items)
  end

  # A `foreground` goes over what the frame or button holds.
  def self.screen_foreground(node, owner, scope, w, h)
    return [] unless node.props.any? { |k, _| k.end_with?("foreground") }
    owner ||= ScreenItem.new(:frame, 0, 0, w, h, nil, nil, scope, node.props, nil)
    [ScreenItem.new(:foreground, 0, 0, w, h, nil, nil, scope, {}, nil, nil, { owner: owner }, nil)]
  end

  BAR_VALUES = %w[StaticValue AnimatedValue VariableValue ScreenVariableValue LocalVariableValue FieldValue Preference].freeze
  # Voice actions (audio.rb), run wherever a Preference button runs.
  VOICE_ACTIONS = %w[SetVoiceMute ToggleVoiceMute VoiceReplay PlayCharacterVoice].freeze
  BAR_THICK = 16

  # A bar's state: { value:, range:, var: (the name an adjustable bar
  # sets, or nil), screen: (var is a screen variable), step:, vertical: }.
  def self.screen_bar_spec(node, scope, ctx)
    spec = { value: 0, range: 1, var: nil, screen: false, step: nil,
             vertical: node.kind == :vbar || node.kind == :vscrollbar }
    animated = nil
    src = node.props["value"]
    m = src.nil? ? nil : src.match(/\A([A-Za-z_]\w*)\s*\((.*)\)\z/m)
    if (m.nil? || !BAR_VALUES.include?(m[1])) && PyLib.bar_value(spec, src, scope)
      nil
    elsif m.nil? || !BAR_VALUES.include?(m[1])
      screen_note(ctx, "bar value #{src}: not a supported value; drawn as a number") unless m.nil?
      spec[:value] = Expr.value(src, scope) unless src.nil?
      spec[:range] = Expr.value(node.props["range"], scope) if node.props.key?("range")
    else
      pos, kw = screen_arg_values(m[2], scope)
      if m[1] == "Preference"
        pref = pos[0].is_a?(String) ? pref_bar(pos[0], scope) : nil
        if pref.nil?
          screen_note(ctx, "bar value #{src}: no such preference bar here")
        else
          pref.each { |k, v| spec[k] = v }
          spec[:var] = pos[0]
          spec[:pref] = pos[0]
        end
      elsif m[1].end_with?("VariableValue")
        name = pos[0] || kw["variable"]
        spec[:var] = name if name.is_a?(String)
        spec[:screen] = m[1] != "VariableValue"
        spec[:value] = scope[name] if name.is_a?(String)
        spec[:range] = pos[1] || kw["range"]
        spec[:step] = kw["step"]
      elsif m[1] == "FieldValue"
        screen_field_bar(spec, src, split_args(m[2])[0].to_s.strip, pos, kw, scope, ctx)
      else
        spec[:value] = pos[0] || kw["value"] || 0
        spec[:range] = pos[1] || kw["range"] || 1
        animated = [pos, kw] if m[1] == "AnimatedValue"
      end
    end
    spec[:value] = 0 unless spec[:value].is_a?(Integer) || spec[:value].is_a?(Float)
    r = spec[:range]
    spec[:range] = 1 unless (r.is_a?(Integer) || r.is_a?(Float)) && r > 0
    r = spec[:range]
    spec[:step] = r.is_a?(Integer) && r >= 10 ? r / 10 : r / 10.0 unless spec[:step].is_a?(Integer) || spec[:step].is_a?(Float)
    screen_animated_bar(spec, node, animated[0], animated[1], ctx) unless animated.nil?
    spec
  end

  # AnimatedValue(value, range, delay=1.0, old_value=None): drawn moving
  # from old_value to value over delay seconds, a frame at a time
  # (ScreenView#tick). Its progress lives in ctx[:anims] across re-layouts,
  # by line and occurrence; a changed value, range, delay or old_value
  # starts it over, as a new unequal AnimatedValue does in Ren'Py.
  def self.screen_animated_bar(spec, node, pos, kw, ctx)
    anims = ctx[:anims]
    return if anims.nil?
    delay = pos.size > 2 ? pos[2] : (kw.key?("delay") ? kw["delay"] : 1.0)
    old = pos.size > 3 ? pos[3] : kw["old_value"]
    to = spec[:value]
    old = to unless old.is_a?(Integer) || old.is_a?(Float)
    delay = 0 unless (delay.is_a?(Integer) || delay.is_a?(Float)) && delay > 0
    seen = (ctx[:anim_seen] ||= {})
    n = seen[node.line_no] || 0
    seen[node.line_no] = n + 1
    key = "#{node.line_no}:#{n}"
    sig = [to, spec[:range], delay, old]
    st = anims[key]
    if st.nil? || st[:sig] != sig
      st = { sig: sig, from: old, to: to, delay: delay, t: 0.0 }
      anims[key] = st
      screen_note(ctx, "bar AnimatedValue #{Expr.repr(old)} -> #{Expr.repr(to)} over #{Expr.repr(delay)}s") unless old == to
    end
    spec[:anim] = st
    spec[:value] = screen_anim_value(st)
  end

  def self.screen_anim_value(st)
    return st[:to] if st[:delay] <= 0 || st[:t] >= st[:delay]
    st[:from] + (st[:to] - st[:from]) * st[:t] / st[:delay]
  end

  # FieldValue(object, field, range): the field of a store object a dotted
  # name reaches (`persistent`, `preferences`, an object's attribute), kept
  # in the store as "object.field" like any attribute assignment.
  def self.screen_field_bar(spec, src, obj, pos, kw, scope, ctx)
    field = pos[1] || kw["field"]
    unless obj.match?(/\A[A-Za-z_][\w.]*\z/) && field.is_a?(String)
      screen_note(ctx, "bar value #{src}: needs a named object and a field string; drawn empty")
      return
    end
    spec[:var] = "#{obj}.#{field}"
    spec[:value] = scope[spec[:var]]
    spec[:range] = pos[2] || kw["range"]
    spec[:step] = kw["step"]
  end

  def self.screen_bar_box(node, scope, ctx, aw, ah)
    spec = screen_bar_spec(node, scope, ctx)
    if spec[:vertical]
      w = BAR_THICK
      h = ah < 200 ? ah : 200
    else
      w = aw < 300 ? aw : 300
      h = BAR_THICK
    end
    ScreenBox.new(w, h, [ScreenItem.new(:bar, 0, 0, w, h, nil, nil, scope, node.props, nil, nil, spec, nil)])
  end

  # The action that stores spec's bar moved by delta, clamped to its range.
  def self.screen_bar_action(spec, delta)
    v = spec[:value] + delta
    v = 0 if v < 0
    v = spec[:range] if v > spec[:range]
    unless spec[:pref].nil?
      v = 0 if spec[:max_is_zero] && v >= spec[:range]
      v += spec[:offset] unless spec[:offset].nil?
      return "Preference(#{Expr.repr(spec[:pref])}, #{Expr.repr(v)})"
    end
    return Expr.repr(v) unless spec[:changed].nil?
    fn = spec[:screen] ? "SetScreenVariable" : "SetVariable"
    "#{fn}(#{Expr.repr(spec[:var])}, #{Expr.repr(v)})"
  end

  # `imagemap`: its ground image with the other children placed on it like
  # a fixed's; each hotspot is an :imagebutton item and each hotbar a :bar
  # item at its rect, extra[:map] naming the state images they crop.
  def self.screen_lay_imagemap(node, scope, ctx, aw, ah)
    map = screen_imagemap_images(node, scope, ctx)
    if map.nil?
      screen_note(ctx, "imagemap (line #{node.line_no}): no ground or idle image; not drawn")
      return ScreenBox.new(0, 0, [])
    end
    gw, gh = ctx[:image].call(map["ground"]) || [0, 0]
    w = screen_size(node, scope, "x", aw) || gw
    h = screen_size(node, scope, "y", ah) || gh
    screen_note(ctx, "imagemap alpha: hotspots hit by their rectangle") if node.props.key?("alpha")
    items = [ScreenItem.new(:image, 0, 0, gw, gh, map["ground"], nil, scope, {}, nil)]
    others = []
    screen_expand(node.children, scope, ctx, []).each do |n, s|
      if n.kind == :hotspot || n.kind == :hotbar
        it = screen_hot_item(n, s, ctx, map)
        items.push(it) unless it.nil?
      else
        others.push([n, s])
      end
    end
    items.concat(screen_place_all(others, ctx, w, h, w, h).items)
    ScreenBox.new(w, h, items)
  end

  # State name -> image name, defaulted as Ren'Py's _imagemap picks them:
  # `auto` % state when that image exists, else the fallback state's.
  # nil without a ground or idle image.
  def self.screen_imagemap_images(node, scope, ctx)
    pr = node.props
    auto = pr.key?("auto") ? screen_text(pr["auto"], scope) : nil
    known = ctx[:has_image] || lambda { |n| !ctx[:image].call(n).nil? }
    m = {}
    m["ground"] = screen_map_pick(pr, scope, auto, known, "ground", %w[ground idle],
                                  pr.key?("idle") ? screen_text(pr["idle"], scope) : nil)
    m["idle"] = screen_map_pick(pr, scope, auto, known, "idle", %w[idle], m["ground"])
    return nil if m["ground"].nil?
    m["selected_idle"] = screen_map_pick(pr, scope, auto, known, "selected_idle", %w[selected_idle], m["idle"])
    m["hover"] = screen_map_pick(pr, scope, auto, known, "hover", %w[hover], m["ground"])
    m["selected_hover"] = screen_map_pick(pr, scope, auto, known, "selected_hover", %w[selected_hover], m["hover"])
    m["insensitive"] = screen_map_pick(pr, scope, auto, known, "insensitive", %w[insensitive], m["ground"])
    m
  end

  def self.screen_map_pick(props, scope, auto, known, key, states, other)
    return screen_text(props[key], scope) if props.key?(key)
    unless auto.nil?
      states.each do |st|
        n = auto.gsub("%s", st)
        return n if known.call(n)
      end
    end
    other
  end

  # A hotspot's or hotbar's item at its (x, y, w, h), or nil (noted) for
  # a spot that is not four numbers.
  def self.screen_hot_item(node, scope, ctx, map)
    spot = node.arg.nil? ? nil : Expr.value(node.arg, scope)
    unless spot.is_a?(Array) && spot.size == 4 && spot.all? { |v| v.is_a?(Integer) || v.is_a?(Float) }
      screen_note(ctx, "#{node.kind} #{node.arg} (line #{node.line_no}): not an (x, y, w, h); not drawn")
      return nil
    end
    x, y, w, h = spot.map(&:to_i)
    screen_note(ctx, "#{node.kind} (line #{node.line_no}): children not drawn") unless node.children.empty?
    if node.kind == :hotbar
      spec = screen_bar_spec(node, scope, ctx)
      spec[:vertical] = h > w
      spec[:map] = map
      spec[:crop] = [x, y, w, h]
      return ScreenItem.new(:bar, x, y, w, h, nil, nil, scope, node.props, nil, nil, spec, nil)
    end
    alt = node.props.key?("alt") ? screen_text(node.props["alt"], scope) : "hotspot #{x},#{y}"
    ScreenItem.new(:imagebutton, x, y, w, h, alt, screen_action_of(node, scope), scope, node.props, nil, nil,
                   { map: map, crop: [x, y, w, h] }, nil)
  end

  INPUT_VALUES = %w[VariableInputValue ScreenVariableInputValue FieldInputValue DictInputValue].freeze

  # `input`: its value (what an InputValue names, else `default`, else what
  # was typed into it) cut to `length`, `allow`, `exclude` and
  # `pixel_width`, drawn through `mask`. Typing edits it at a caret
  # (ScreenView#type_text). Without a value it is a button returning that
  # text, as Enter does; a value returns on Enter only when returnable.
  # extra[:var] is the value's target (Renpy.input_value_get).
  def self.screen_input_box(node, scope, ctx)
    key = "input:#{node.line_no}"
    typed = ctx[:inputs].nil? ? nil : ctx[:inputs][key]
    text = node.props.key?("default") ? Expr.to_str(Expr.value(node.props["default"], scope)) : ""
    text = typed unless typed.nil?
    src = node.props["value"]
    m = src.nil? ? nil : src.match(/\A([A-Za-z]+)\s*\((.*)\)\z/m)
    m = nil unless m.nil? || INPUT_VALUES.include?(m[1])
    var = nil
    focus = true
    returnable = false
    if !m.nil?
      pos, kw = screen_arg_values(m[2], scope)
      var = input_value_target(m[1], pos, kw)
      at = m[1] == "VariableInputValue" || m[1] == "ScreenVariableInputValue" ? 1 : 2
      focus = Expr.truthy?(pos.size > at ? pos[at] : (kw.key?("default") ? kw["default"] : true))
      returnable = Expr.truthy?(pos.size > at + 1 ? pos[at + 1] : kw["returnable"])
      if var.nil?
        screen_note(ctx, "input value #{src}: no such target; shows its default")
      else
        v = input_value_get(var, scope)
        text = Expr.to_str(v) unless v.nil?
      end
    elsif !(var = PyLib.input_value(src, scope)).nil?
      focus = PyLib.input_flag(var[1], "default", true)
      returnable = PyLib.input_flag(var[1], "returnable", false)
      v = PyLib.input_get(var[1], scope)
      text = Expr.to_str(v) unless v.nil?
    elsif !src.nil?
      screen_note(ctx, "input value #{src}: not supported; shows its default")
    end
    screen_note(ctx, "input copypaste: no clipboard; ignored") if node.props.key?("copypaste")
    size = screen_size_prop(node, scope)
    spec = [node.props.key?("allow") ? Expr.value(node.props["allow"], scope) : nil,
            node.props.key?("exclude") ? Expr.value(node.props["exclude"], scope) : "{}",
            node.props.key?("length") ? screen_int(node.props["length"], scope) : 0,
            node.props.key?("mask") ? Expr.value(node.props["mask"], scope) : nil,
            node.props.key?("multiline") && Expr.truthy?(Expr.value(node.props["multiline"], scope)),
            node.props.key?("pixel_width") ? screen_int(node.props["pixel_width"], scope) : 0, size]
    entry = screen_text_entry(text, spec, ctx[:measure])
    entry.caret = ctx[:carets][key] unless ctx[:carets].nil?
    text = entry.text
    screen_note(ctx, "input: shows #{text.inspect}; typing edits it")
    screen_note(ctx, "input: #{TextEntry::KEYS_NOTE}")
    shown = entry.shown
    w, h = ctx[:measure].call(shown + "_", size)
    act = src.nil? || returnable ? "Return(#{Expr.repr(text)})" : nil
    ex = { input: key, var: var, entry: spec, raw: text, before: entry.shown_before, focus: focus,
           changed: node.props["changed"] }
    ScreenBox.new(w, h, [ScreenItem.new(act.nil? ? :text : :button, 0, 0, w, h, shown, act, scope, node.props,
                                        nil, nil, ex, nil)])
  end

  # A TextEntry for an input's spec (screen_input_box's [allow, exclude,
  # length, mask, multiline, pixel_width, size]); measure: (text, size) ->
  # [w, h].
  def self.screen_text_entry(text, spec, measure)
    allow, exclude, len, mask, multiline, pw, size = spec
    entry = TextEntry.new(text, allow, exclude, len, mask, multiline)
    entry.fit!(lambda { |s| measure.call(s, size)[0] <= pw }) if pw.is_a?(Integer) && pw > 0
    entry
  end

  # An InputValue's target: [:store or :screen, name], [:field, object,
  # name] or [:dict, dict, key]; nil when its arguments name none.
  def self.input_value_target(kind, pos, kw)
    case kind
    when "VariableInputValue", "ScreenVariableInputValue"
      name = pos[0] || kw["variable"]
      return nil unless name.is_a?(String)
      [kind == "VariableInputValue" ? :store : :screen, name]
    when "FieldInputValue"
      obj = pos[0] || kw["object"]
      field = pos[1] || kw["field"]
      return nil unless field.is_a?(String) && (obj.is_a?(PyInstance) || obj.is_a?(PyClass))
      [:field, obj, field]
    else
      dict = pos[0] || kw["dict"]
      k = pos.size > 1 ? pos[1] : kw["key"]
      return nil unless dict.is_a?(Hash)
      [:dict, dict, k]
    end
  end

  def self.input_value_get(var, scope)
    case var[0]
    when :field
      Python.getattr(var[1], var[2])
    when :dict
      var[1][var[2]]
    else
      scope[var[1]]
    end
  end

  # Opacity 0..255 from an `alpha` property.
  def self.screen_alpha(props, scope)
    return 255 unless props.key?("alpha")
    a = Expr.value(props["alpha"], scope)
    return 255 unless a.is_a?(Integer) || a.is_a?(Float)
    v = (a * 255).round
    v = 0 if v < 0
    v > 255 ? 255 : v
  end

  # ---- end of screen elements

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

  # config values a game's init code reads or appends to.
  def self.config_defaults(project)
    { "config.statement_callbacks" => [], "config.searchpath" => [], "config.savedir" => "saves", "config.keymap" => {},
      "config.lint_ignore_redefine" => [], "config.layers" => LAYERS[1..4], "config.tag_layer" => {},
      "config.lint_stats_callbacks" => [], "config.save_json_callbacks" => [],
      "config.renpy_base" => project.dir, "renpy.session" => PyLib.session }
  end

  # The store the title screen reads before any game runs: persistent
  # fields, the init code and `default`s.
  def self.title_store(project)
    PyLib.bind_scene(project, nil)
    store = { "main_menu" => true, "_in_replay" => nil, "config.overlay_screens" => [] }.merge(config_defaults(project))
    load_persistent(project.dir, store)
    scan_audio(project).each { |name, file| store["audio.#{name}"] = file }
    project.inits.each do |kind, s|
      if kind == :define
        next if s.who.to_s.match?(/\A\s*\w*Character\s*\(/)
        store[s.text] = Expr.value(s.who, store)
      else
        Python.run(s, store)
      end
    end
    project.defaults.each do |name, expr|
      next if name.start_with?("persistent.") && !store[name].nil?
      store[name] = Expr.value(expr, store)
    end
    use_language(project, store, stored_language(store))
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
    # What the pointer alone can end a screen by.
    POINTED = %i[drag mousearea dismiss areapicker].freeze
    # Frames between two `periodic` calls.
    PERIOD = (0.1 / Renpy::ATL::FRAME).round

    attr_reader :name, :locals, :items
    # z: the sprite's; checked: action source -> whether its button shows
    # as selected (a toggle that is on), nil for none.
    attr_writer :z, :checked
    # The first sprite drawn (nil: nothing drawn).
    attr_reader :sprite

    # values: [positional, keyword] parameter values; live: action source
    # -> whether a pick can run it (nil: every action); old: the view of the
    # same screen it takes the place of, whose transforms go on.
    def initialize(project, screen, store, modal, values = nil, live = nil, old = nil)
      @project = project
      @screen = screen
      @name = screen.name
      @modal = modal
      @live = live
      @index = 0
      # Over the choice window's and under the preferences' and history's.
      z = screen.root.props["zorder"]
      z = z.nil? ? 0 : Renpy::Expr.value(z, store)
      @z = Z + (z.is_a?(Integer) ? [[z, 90].min, -40].max : 0)
      @checked = nil
      # A non-modal view's focused stop (an index into active), nil: none.
      @focus = nil
      # The item index of the bar a held press drags, nil: none.
      @drag = nil
      # A non-modal view's adjustable bar under the pointer, nil: none.
      @bar_hover = nil
      @sprite = nil
      @images = {}
      @dynamic = {}
      @elapsed = 0.0
      @timer_left = {}
      @selected_action = nil
      @scratch = RGSS::Bitmap.new(1, 1)
      @noted = {}
      @scroll = {}
      @viewport_drag = nil
      # A value-less input's typed text, by its key (screen_input_box).
      @inputs = {}
      # AnimatedValue bars' progress (Renpy.screen_animated_bar).
      @anims = {}
      # What `at` transforms play (Renpy.screen_player).
      @tfs = old.nil? ? {} : old.tfs
      # Each input's caret (nil: at the end) and the clicked input's key.
      @carets = {}
      @input_focus = nil
      @caret_item = nil
      # Frames since the focused input's last edit (RenpyVN.caret_shown?).
      @caret_t = 0
      @ons = []
      # Drags, the one held and the one lit; mouse areas the pointer is in;
      # what each `showif` was; the first item a `dismiss` leaves active.
      @drags = old.nil? ? {} : old.drags
      @held = nil
      @drag_lit = nil
      @areas = {}
      @showifs = {}
      @floor = 0
      # Python actions with a `periodic`, and what the lit button told
      # `hovered` and the tooltip.
      @periodics = []
      @told = nil
      @lit_at = nil
      @tip_seen = nil
      Renpy.screen_problems(screen, project.screens).each { |p| note("ignored #{p}") }
      pos, kw = values.nil? ? [[], {}] : values
      @locals = Renpy.screen_bind(screen, pos, kw, store)
      Renpy::PyLib.views.push(self)
      refresh(store)
    end

    attr_reader :drags, :floor

    # Starts every value-less input at text (renpy.input's default).
    def seed_inputs(text)
      @items.each do |o|
        next unless o.extra.is_a?(Hash) && !o.extra[:input].nil? && o.extra[:var].nil?
        @inputs[o.extra[:input]] = text
      end
      refresh(@store)
    end

    # Item indices of the buttons a pick can land on.
    def active
      out = []
      @items.each_with_index { |it, i| out.push(i) if i >= @floor && live?(it) }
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
      !@timers.empty? || cdd? || @items.any? { |it| POINTED.include?(it.kind) }
    end

    # The Python values the screen holds: its parameters and `default`s,
    # and the scopes its items, timers and keys run their actions in.
    def py_roots
      [@locals, @timers, @keys, @ons, @items.map { |it| it.scope }]
    end

    # Focuses the k-th stop of a non-modal view (nil: none); the hover look
    # draws on it.
    def focus=(k)
      return if k == @focus
      @focus = k
      draw
    end

    # The stop under the pointer, an index into active, or nil.
    def stop_at_pointer
      hit = nil
      active.each_with_index { |i, k| hit = k if over?(@items[i]) }
      hit
    end

    # Item indices of the bars a press or an arrow key can set.
    def adjustable_bars
      out = []
      @items.each_with_index { |it, i| out.push(i) if it.kind == :bar && bar_adjustable?(it) }
      out
    end

    # A shown (non-modal) screen's bars over the running game: a press on
    # one takes the value under the pointer and follows the held press, and
    # LEFT/RIGHT step the one under the pointer. Returns the bar item whose
    # action stores the new value, :held while a drag takes the input, or
    # nil to leave the frame's input to the game.
    def bar_input
      return nil if @modal
      unless @drag.nil?
        if Pointer.down?
          r = bar_drag
          return r.nil? ? :held : r
        end
        @drag = nil
      end
      hit = nil
      adjustable_bars.each { |i| hit = i if over?(@items[i]) }
      if hit != @bar_hover
        @bar_hover = hit
        draw
      end
      return nil if hit.nil?
      if Pointer.click?
        @drag = hit
        return bar_click(@items[hit])
      end
      bar_key.zero? ? nil : bar_step(@items[hit])
    end

    # The `on` items for event ("show", "hide", "replace" or "replaced") that
    # carry an action.
    def on_items(event)
      out = []
      @ons.each do |n, s|
        ev = Renpy.literal_of(n.arg).to_s
        next unless ev == event
        act = Renpy.screen_action_of(n, s)
        out.push(Renpy::ScreenItem.new(:on, 0, 0, 0, 0, ev, act, s, n.props, nil)) unless act.nil?
      end
      out
    end

    # The picked button item on confirm, a fired timer or a key's item,
    # else nil.
    def update
      fired = tick
      return fired unless fired.nil?
      return nil unless @modal
      typed = type_text(RGSS::Input.text)
      return typed if typed.is_a?(Renpy::ScreenItem)
      return nil if typed
      other = alternate_item
      return other unless other.nil?
      r = drag_input
      return r.is_a?(Renpy::ScreenItem) ? r : nil unless r.nil?
      return nil if drag_viewport || wheel(RGSS::Input.scroll_y)
      hit = key_item
      return hit unless hit.nil?
      gone = dismiss_item
      return gone unless gone.nil?
      act = active
      return nil if act.empty?
      picked = pointer_update(act)
      return picked unless picked.nil?
      cur = @items[act[@index]]
      return bar_step(cur) if cur.kind == :bar && bar_key != 0
      return nil if cur.kind == :viewport && scroll_focused(cur)
      if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @index = (@index - 1) % act.size
        scroll_into_view
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @index = (@index + 1) % act.size
        scroll_into_view
      elsif RGSS::Input.trigger?(RGSS::Input::C)
        return @items[act[@index]]
      end
      nil
    end

    # The `key` whose event came this frame, as an item, or nil.
    def key_item
      return nil if @keys.empty?
      evs = Renpy::PyLib.frame_events.map { |e| Renpy::PyNative.new(:event, e) }
      return nil if evs.empty?
      @keys.each do |n, s|
        name = Renpy.literal_of(n.arg)
        next if name.nil? || evs.none? { |e| Renpy::PyLib.maps_event?(e, name) }
        act = Renpy.screen_action_of(n, s)
        return Renpy::ScreenItem.new(:key, 0, 0, 0, 0, name, act, s, n.props, nil) unless act.nil?
      end
      nil
    end

    # Whether the screen keeps input from what is under it.
    def modal?
      src = @screen.root.props["modal"]
      !src.nil? && Renpy::Expr.truthy?(Renpy::Expr.value(src, Renpy::ScreenScope.new(@locals, @store, @store)))
    end

    # Steps the screen's timers a frame; a timer that runs out comes back as
    # a :timer item carrying its action (once, unless `repeat True`).
    def tick
      edge_scroll
      step_anims
      step_transforms
      @elapsed += Renpy::ATL::FRAME
      due = @dynamic.values.select { |d| d[:next] && d[:next] <= @elapsed }
      due.each { |d| update_dynamic(d) }
      refresh(@store) unless due.empty?
      blink_caret
      ended = step_cdds
      return ended unless ended.nil?
      step_periodics
      fired = step_lit
      fired = step_drags if fired.nil?
      refresh(@store) if showif_over?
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

    # Ren'Py asks an action's `periodic` when to come again; a tenth of a
    # second is what its own ones answer.
    def step_periodics
      return if @periodics.empty? || (@elapsed / Renpy::ATL::FRAME).round % PERIOD != 0
      @periodics.each { |o| Renpy::PyLib.screen_call(Renpy::Python.getattr(o, "periodic"), [@elapsed], @store, "#{o.cls.name}.periodic") }
      refresh(@store) if Renpy::PyLib.take_restart
    end

    # Tells a newly lit button's `hovered` and the last one's `unhovered`, and
    # sets the tooltip; an action to run comes back as an item.
    def step_lit
      return if !@lit_at.nil? && @lit_at[0] == @index && @lit_at[1] == @focus && @lit_at[2].equal?(@items) && @tip_seen == Renpy::PyLib.tooltip
      @lit_at = [@index, @focus, @items]
      act = active
      i = @modal ? act[@index] : (@focus.nil? ? nil : act[@focus])
      it = i.nil? ? nil : @items[i]
      was = @told
      fired = nil
      Renpy::PyLib.lit_rect = shown_rect(it) unless it.nil?
      if was.nil? ? !it.nil? : (it.nil? || was[0] != i || was[1].action != it.action)
        @told = it.nil? ? nil : [i, it]
        unless was.nil?
          Renpy::PyLib.unhovered(was[1])
          src = was[1].props["unhovered"]
          fired = Renpy::ScreenItem.new(:hover, 0, 0, 0, 0, "", src, was[1].scope, {}, nil) unless src.nil?
        end
        src = it.nil? ? nil : it.props["hovered"]
        fired = Renpy::ScreenItem.new(:hover, 0, 0, 0, 0, "", src, it.scope, {}, nil) unless src.nil?
        tip = it.nil? && was[2].nil? ? nil : tell_tooltip(it)
        @told.push(tip) unless it.nil?
      end
      refresh(@store) if @reads_tip && @tip_seen != Renpy::PyLib.tooltip
      @tip_seen = Renpy::PyLib.tooltip
      fired
    end

    def tell_tooltip(it)
      src = it.nil? ? nil : it.props["tooltip"]
      v = src.nil? ? nil : Renpy::Expr.value(src, it.scope)
      v = Renpy::PyLib.action_tooltip(it.action, it.scope) if src.nil? && !it.nil?
      Renpy::PyLib.tooltip = v
      return nil if v.nil?
      Renpy::PyLib.last_tooltip = v
      Renpy::PyLib.focus_rects["tooltip"] = shown_rect(it)
      v
    end

    # Moves each animating bar (Renpy.screen_animated_bar) a frame on and
    # redraws when one moved.
    def step_anims
      return if @items.nil?
      moved = false
      @items.each do |it|
        next unless it.kind == :bar
        st = it.extra[:anim]
        next if st.nil? || st[:from] == st[:to] || st[:t] >= st[:delay]
        st[:t] += Renpy::ATL::FRAME
        it.extra[:value] = Renpy.screen_anim_value(st)
        $stderr.puts "[RENPY-SCREEN] #{@name}: bar animated to #{Renpy::Expr.repr(st[:to])}" if st[:t] >= st[:delay]
        moved = true
      end
      draw if moved
    end

    # Re-evaluates the tree (store changes, if branches) and redraws.
    def refresh(store)
      @store = store
      ctx = { store: store, screens: @project.screens, timers: [], keys: [], styles: @project.styles,
              measure: lambda { |s, size| measure(s, size) }, image: lambda { |n| image_size(n) } }
      layout_ctx(ctx)
      scope = Renpy::ScreenScope.new(@locals, store, store)
      @tip_seen = Renpy::PyLib.tooltip
      Renpy::PyLib.tooltip_read = false
      @items = Renpy.screen_layout(@screen, scope, ctx, RGSS::Graphics.width, RGSS::Graphics.height)
      @reads_tip = Renpy::PyLib.tooltip_read
      Renpy::PyLib.periodics = @periodics = []
      @edge_views = @items.select { |it| it.kind == :viewport && it.extra[:edge] && it.extra[:max] + it.extra[:xmax] > 0 }.reverse
      index_groups(ctx)
      # Buttons under a `dismiss` wait until it is gone.
      floor = @items.rindex { |it| it.kind == :dismiss && (!it.props.key?("modal") || modal_frame?(it)) }
      @floor = floor.nil? ? 0 : floor + 1
      @timers = ctx[:timers]
      @keys = ctx[:keys]
      @ons = ctx[:ons]
      @dynamic.delete_if { |name, _| !@items.any? { |it| it.kind == :image && it.text == name } }
      ctx[:notes].each { |m| note(m) }
      note_styles(ctx)
      @items.each do |it|
        next unless (it.kind == :button || it.kind == :imagebutton) && !it.action.nil? && !live?(it)
        why = Renpy::PyLib.action_objects(it.action, it.scope).nil? ? "not supported here" : "get_sensitive() is false"
        note("action #{it.action}: #{why}; button off")
      end
      @keys.each { |n, _s| note("key #{n.arg}: accepted#{n.props.key?('action') ? '' : ', no action'}") }
      n = active.size
      @index = 0 if @index >= n
      @focus = nil if !@focus.nil? && @focus >= n
      @bar_hover = nil if !@bar_hover.nil? && @bar_hover >= @items.size
      follow_selection
      draw
      Renpy::PyLib.periodics = nil
    end

    # The input typing goes to: the one last clicked, else the first whose
    # value is `default` focus (a value-less input always is); nil: none.
    def focused_input
      first = nil
      @items.each do |o|
        next unless o.extra.is_a?(Hash) && !o.extra[:input].nil?
        return o if o.extra[:input] == @input_focus
        first = o if first.nil? && o.extra[:focus]
      end
      first
    end

    # Typed text and caret keys into the focused input: its value or own
    # text changes (calling `changed`) and the screen redraws (true). A
    # click on another input focuses it (true). Enter on a value-less or
    # returnable input picks its Return button; elsewhere Enter and an
    # input-less screen leave the keys to the game (nil).
    def type_text(typed)
      return true if focus_click
      it = focused_input
      return nil if it.nil?
      ex = it.extra
      keys = caret_keys(ex[:entry][4])
      return nil if typed.empty? && keys.empty?
      entry = Renpy.screen_text_entry(ex[:raw], ex[:entry], lambda { |s, size| measure(s, size) })
      entry.caret = @carets[ex[:input]]
      moved = false
      keys.each { |k| moved = true if entry.key(k) }
      return nil unless entry.feed(typed, RGSS::Input.press?(RGSS::Input::SHIFT)) || moved
      if entry.done?
        return nil if it.action.nil?
        $stderr.puts "[RENPY-SCREEN] #{@name}: input entered #{entry.text.inspect}"
        input_set(it, entry.text) unless ex[:var].nil?
        # The laid-out action still holds the text before this frame's typing.
        return Renpy::ScreenItem.new(:button, it.x, it.y, it.w, it.h, entry.text,
                                     "Return(#{Renpy::Expr.repr(entry.text)})", it.scope, it.props, nil, nil, ex, it.vp)
      end
      @carets[ex[:input]] = entry.caret
      @caret_t = 0
      input_set(it, entry.text) unless entry.text == ex[:raw]
      refresh(@store)
      true
    end

    # The wheel over a mousewheel viewport scrolls it a row a click (up
    # shows earlier rows); true when one moved.
    def wheel(dy)
      return false if dy.zero?
      vp = @items.find do |o|
        o.kind == :viewport && !o.extra[:wheel].nil? && o.extra[o.extra[:wheel] == "x" ? :xmax : :max] > 0 && over?(o)
      end
      return false if vp.nil?
      vp.extra[:wheel] == "x" ? scroll_by(vp, -dy * ROW_H, 0) : scroll_by(vp, 0, -dy * ROW_H)
    end

    def drag_viewport
      unless Pointer.down?
        @viewport_drag = nil
        return false
      end
      if Pointer.click?
        @viewport_drag = nil
        @items.reverse_each do |it|
          next unless over?(it)
          if it.kind == :viewport
            next unless it.extra[:draggable] && it.extra[:max] + it.extra[:xmax] > 0
            x, y = pointer_at(it)
            @viewport_drag = [it.extra[:key], y + it.extra[:off], x + it.extra[:xoff]]
            return true
          end
          return false if it.kind == :bar ? bar_adjustable?(it) : live?(it)
        end
      end
      return false if @viewport_drag.nil?
      key, origin, left = @viewport_drag
      vp = @items.find { |it| it.kind == :viewport && it.extra[:key] == key && it.extra[:draggable] }
      return false if vp.nil?
      x, y = pointer_at(vp)
      scroll_to(vp, (origin - y).round, (left - x).round)
      true
    end

    def dispose
      tell_tooltip(nil) unless @told.nil? || @told[2].nil?
      Renpy::PyLib.views.delete(self)
      drop_sprites
      @groups = nil
      @scratch.dispose unless @scratch.nil?
      @scratch = nil
    end

    private

    # ---- Screen elements: layout hooks, pointer, bars, viewports and
    # clipped drawing.

    # A click on an input other than the focused one moves the focus there.
    def focus_click
      return false unless Pointer.click?
      hit = @items.find { |o| o.extra.is_a?(Hash) && !o.extra[:input].nil? && over?(o) }
      return false if hit.nil? || hit.equal?(focused_input)
      @input_focus = hit.extra[:input]
      @caret_t = 0
      draw
      true
    end

    # Steps the focused input's caret a frame, redrawing when it blinks.
    def blink_caret
      return if @caret_item.nil?
      @caret_t += 1
      draw if RenpyVN.caret_shown?(@store, @caret_t) != RenpyVN.caret_shown?(@store, @caret_t - 1)
    end

    # Left/Right (and a multiline input's Up/Down) move the caret unless a
    # bar or viewport has the cursor, whose own keys they are.
    def caret_keys(multiline)
      act = active
      cur = @modal && !act.empty? ? @items[act[@index]] : nil
      return [] if !cur.nil? && (cur.kind == :bar || cur.kind == :viewport)
      # A non-modal bar under the pointer takes the arrows (bar_input).
      return [] unless @bar_hover.nil?
      RenpyVN.caret_keys(multiline)
    end

    # The input's new text into its value's target, or its own typed text;
    # then its `changed` function, if any, is called with it.
    def input_set(it, text)
      ex = it.extra
      var = ex[:var]
      case var.nil? ? nil : var[0]
      when nil then @inputs[ex[:input]] = text
      when :screen then @locals[var[1]] = text
      when :store then @store[var[1]] = text
      when :field then Renpy::Python.setattr(var[1], var[2], text)
      when :dict then var[1][var[2]] = text
      when :py then Renpy::PyLib.input_set(var[1], text, it.scope)
      end
      return if ex[:changed].nil?
      begin
        Renpy::Python.call_value(Renpy::Expr.value(ex[:changed], it.scope), [text], {}, @store)
      rescue Renpy::ExprError => e
        $stderr.puts "[RENPY-SCREEN] #{@name}: input changed #{ex[:changed]}: #{e.message}"
      end
    end

    def layout_ctx(ctx)
      ctx[:transforms] = @project.transforms
      ctx[:scroll] = @scroll
      ctx[:inputs] = @inputs
      ctx[:carets] = @carets
      ctx[:anims] = @anims
      ctx[:tfs] = @tfs
      ctx[:drags] = @drags
      ctx[:showifs] = @showifs
      ctx[:ons] = []
      ctx[:notes] = []
      ctx[:wrap] = lambda { |s, size, w| wrap(s, size, w) }
      ctx[:face] = lambda { |props, pre, scope, blk| measured_in(props, pre, scope) { blk.call } }
      ctx[:has_image] = lambda { |n| image_known?(n) }
    end

    # s wrapped to w with the dialogue wrapper, rows joined by "\n" and
    # re-escaped, since the drawing expands text tags again.
    def wrap(s, size, w)
      size = scaled_size(size)
      f = @scratch.font
      old = f.size
      f.size = size unless size.nil?
      runs = Renpy.expand_text(s).select { |seg| seg[1].is_a?(Hash) }
      rows = Renpy.wrap_segments(runs, w, lambda { |str, _st| @scratch.text_size(str).width })
      f.size = old unless size.nil?
      text = rows.map { |row| row.map { |r| r[0] }.join }.join("\n")
      text.gsub("\\") { "\\\\" }.gsub("{") { "{{" }.gsub("}") { "}}" }
    end

    # Hover selects the stop under the pointer; a click there picks it (a
    # bar takes the value under the pointer, and follows it while the
    # press is held). Returns the picked item.
    def pointer_update(act)
      unless @drag.nil?
        return bar_drag if Pointer.down?
        @drag = nil
      end
      return nil unless Pointer.moved? || Pointer.click?
      hit = nil
      act.each_with_index { |i, k| hit = k if over?(@items[i]) }
      return nil if hit.nil?
      if hit != @index
        @index = hit
        draw
      end
      return nil unless Pointer.click?
      it = @items[act[hit]]
      if it.kind == :bar
        @drag = act[hit]
        return bar_click(it)
      end
      it.kind == :viewport ? nil : it
    end

    # A dragged bar's value under the pointer; refresh lays the same tree
    # out again, so the bar keeps its item index.
    def bar_drag
      it = @items[@drag]
      return nil unless Pointer.moved? && !it.nil? && it.kind == :bar
      bar_click(it)
    end

    # Bars a pick can set and viewports that scroll without a button of
    # their own to follow are stops of a modal view's cursor too.
    def element_live?(it)
      return false unless @modal
      return bar_adjustable?(it) if it.kind == :bar
      ex = it.extra
      return false unless ex[:max] > 0 || ex[:xmax] > 0
      @items.none? { |o| o.vp == ex[:key] && (o.kind == :button || o.kind == :imagebutton) && !o.action.nil? }
    end

    def bar_adjustable?(it)
      !it.extra[:var].nil? && (@live.nil? || !it.extra[:changed].nil? || @live.call(Renpy.screen_bar_action(it.extra, 0)))
    end

    def held?(key)
      RGSS::Input.trigger?(key) || RGSS::Input.repeat?(key)
    end

    # -1 / 1 for left / right, else 0.
    def bar_key
      return -1 if held?(RGSS::Input::LEFT)
      return 1 if held?(RGSS::Input::RIGHT)
      0
    end

    # A :bar item whose action stores the bar moved by delta (a step by
    # default).
    def bar_step(it, delta = nil)
      ex = it.extra
      delta = bar_key * ex[:step] if delta.nil?
      Renpy::ScreenItem.new(:bar, it.x, it.y, it.w, it.h, ex[:var], Renpy.screen_bar_action(ex, delta), it.scope,
                            it.props, nil, nil, ex, it.vp)
    end

    def bar_click(it)
      ex = it.extra
      px, py = pointer_at(it)
      frac = ex[:vertical] ? (it.y + it.h - py).to_f / it.h : (px - it.x).to_f / it.w
      target = ex[:range] * frac
      target = target.round if ex[:range].is_a?(Integer)
      bar_step(it, target - ex[:value])
    end

    def edge_scroll
      return if @edge_views.empty? || !Pointer.active?
      vp = @edge_views.find { |it| over?(it) } unless Pointer.down?
      if vp.nil?
        @edge_key = nil
        return
      end
      ex = vp.extra
      x, y = pointer_at(vp)
      pull = [edge_pull(x - vp.x, vp.w, *ex[:edge]), edge_pull(y - vp.y, vp.h, *ex[:edge])]
      if pull == [0.0, 0.0]
        @edge_key = nil
        return
      end
      # Keep subpixel motion between frames even when the layout hasn't moved.
      @edge_fraction = [0.0, 0.0] if @edge_key != ex[:key]
      @edge_key = ex[:key]
      by = pull.each_with_index.map do |d, i|
        @edge_fraction[i] += d
        n = @edge_fraction[i].to_i
        @edge_fraction[i] -= n
        n
      end
      scroll_by(vp, *by)
    end

    # What a frame at this distance from an edge scrolls by.
    def edge_pull(at, size, distance, speed)
      far = size - 1 - at
      near = at < far ? at : far
      return 0.0 if near >= distance || at == far
      d = (1.0 - near.to_f / distance) * speed * Renpy::ATL::FRAME
      at < far ? -d : d
    end

    public

    def scroll_by(vp, dx, dy)
      scroll_to(vp, vp.extra[:off] + dy, vp.extra[:xoff] + dx)
    end

    private

    def scroll_to(vp, off, xoff = vp.extra[:xoff])
      ex = vp.extra
      off = [[off, ex[:max]].min, 0].max
      xoff = [[xoff, ex[:xmax]].min, 0].max
      return false if off == ex[:off] && xoff == ex[:xoff]
      @scroll[ex[:key]] = off
      @scroll["x #{ex[:key]}"] = xoff unless xoff == ex[:xoff]
      refresh(@store)
      true
    end

    # The arrows scroll the focused viewport a row while it can go that way.
    def scroll_focused(vp)
      ex = vp.extra
      dir = 0
      dir = -1 if held?(RGSS::Input::UP) && ex[:off] > 0
      dir = 1 if held?(RGSS::Input::DOWN) && ex[:off] < ex[:max]
      return scroll_by(vp, bar_key * ROW_H, 0) if dir.zero?
      scroll_by(vp, 0, dir * ROW_H)
    end

    # Scrolls the viewport holding the cursor's item so it shows, then
    # redraws.
    def scroll_into_view
      act = active
      it = act.empty? ? nil : @items[act[@index]]
      vp = it.nil? || it.vp.nil? ? nil : @items.find { |o| o.kind == :viewport && o.extra[:key] == it.vp }
      unless vp.nil?
        it = inside(it, vp.tf)
        off = vp.extra[:off]
        off -= vp.y - it.y if it.y < vp.y
        off += it.y + it.h - vp.y - vp.h if it.y + it.h > vp.y + vp.h
        xoff = vp.extra[:xoff]
        # One wider than the viewport is left where it starts.
        xoff -= vp.x - it.x if it.x < vp.x
        xoff += it.x + it.w - vp.x - vp.w if it.w <= vp.w && it.x + it.w > vp.x + vp.w
        return if scroll_to(vp, off, xoff)
      end
      draw
    end

    def container?(it)
      it.extra.is_a?(Hash) && it.extra[:container] == true
    end

    # An item cut to its viewport or drawn with its alpha goes through a
    # bitmap of its own.
    def draw_shown(c, it, x, y, selected)
      a = Renpy.screen_alpha(it.props, it.scope)
      return draw_item(c, it, x, y, selected) if it.clip.nil? && a == 255
      cx, cy, cw, ch = local_rect(it)
      return if a <= 0 || cw <= 0 || ch <= 0
      tmp = RGSS::Bitmap.new(it.w, it.h)
      draw_item(tmp, it, 0, 0, selected)
      c.blt(x + cx - it.x, y + cy - it.y, tmp, RGSS::Rect.new(cx - it.x, cy - it.y, cw, ch), a)
      tmp.dispose
    end

    def outline(c, x, y, w, h, color)
      c.fill_rect(x, y, w, 1, color)
      c.fill_rect(x, y + h - 1, w, 1, color)
      c.fill_rect(x, y, 1, h, color)
      c.fill_rect(x + w - 1, y, 1, h, color)
    end

    # A bar's track and fill; a viewport's vertical scrollbar when it asks
    # for one and has more to show.
    def draw_element(c, it, x, y, selected)
      ex = it.extra
      if it.kind == :bar
        frac = ex[:value].to_f / ex[:range]
        frac = 0.0 if frac < 0
        frac = 1.0 if frac > 1
        return draw_hotbar(c, it, x, y, frac, selected) unless ex[:map].nil?
        draw_bar(c, it, x, y, frac, selected)
      else
        if ex[:max] > 0 && %w[vertical both True].include?(ex[:scrollbars])
          th = it.h * it.h / (it.h + ex[:max])
          ty = (it.h - th) * ex[:off] / ex[:max]
          draw_vscrollbar(c, it, x, y, th, ty, selected)
        end
        if ex[:xmax] > 0 && %w[horizontal both].include?(ex[:scrollbars])
          tw = it.w * it.w / (it.w + ex[:xmax])
          draw_hscrollbar(c, it, x, y, tw, (it.w - tw) * ex[:xoff] / ex[:xmax], selected)
        end
      end
      outline(c, x, y, it.w, it.h, RGSS::Color.new(255, 255, 255, 200)) if selected && !hover_look?(it)
    end

    # Whether the item's own style shows that it is chosen; one that does not
    # is marked, so a game can be played without a mouse.
    def hover_look?(it)
      it.props.any? { |k, _| k.start_with?("hover_") || k.start_with?("text_hover_") }
    end

    # An imagemap hotspot: its rect cut from the state's image.
    def draw_hotspot(c, it, x, y, selected)
      map = it.extra[:map]
      on = chosen?(it)
      state = if !live?(it) then "insensitive"
              elsif on then selected ? "selected_hover" : "selected_idle"
              else selected ? "hover" : "idle"
              end
      draw_crop(c, map[state], it.extra[:crop], 0, 0, it.w, it.h, x, y)
    end

    # An imagemap hotbar: the filled part cut from the selected image, the
    # rest from the plain one, hover ones while it is focused.
    def draw_hotbar(c, it, x, y, frac, selected)
      ex = it.extra
      full = ex[:map][selected ? "selected_hover" : "selected_idle"]
      empty = ex[:map][selected ? "hover" : "idle"]
      if ex[:vertical]
        fh = (it.h * frac).round
        draw_crop(c, empty, ex[:crop], 0, 0, it.w, it.h - fh, x, y)
        draw_crop(c, full, ex[:crop], 0, it.h - fh, it.w, fh, x, y)
      else
        fw = (it.w * frac).round
        draw_crop(c, full, ex[:crop], 0, 0, fw, it.h, x, y)
        draw_crop(c, empty, ex[:crop], fw, 0, it.w - fw, it.h, x, y)
      end
    end

    # The (dx, dy, w, h) part of the crop rect of image name, drawn at
    # (x + dx, y + dy).
    def draw_crop(c, name, crop, dx, dy, w, h, x, y)
      b = image(name)
      return if b.nil? || w <= 0 || h <= 0
      c.blt(x + dx, y + dy, b, RGSS::Rect.new(crop[0] + dx, crop[1] + dy, w, h))
    end
    # ---- end of screen elements

    def follow_selection
      return if @selected_action.nil?
      active.each_with_index { |i, k| @index = k if @items[i].action == @selected_action }
    end

    def live?(it)
      return element_live?(it) if it.kind == :bar || it.kind == :viewport
      return false unless (it.kind == :button || it.kind == :imagebutton) && !it.action.nil?
      @live.nil? || Renpy::Action.parts(it.action).all? { |p| @live.call(p) || Renpy::PyLib.action_live?(p, it.scope) }
    end

    # Whether the button's action says it is selected. An item without an
    # action of its own source (a hotspot's) is asked by what it runs.
    def chosen?(it)
      src = it.props["action"] || it.action
      return false if src.nil?
      Renpy::Action.selected?(src, it.scope, @store, @locals) do |p|
        (!@checked.nil? && @checked.call(p)) || Renpy::PyLib.action_selected?(p, it.scope)
      end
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
      row = Renpy.scaled_row(@store, size.nil? || size + 6 < ROW_H ? ROW_H : size + 6)
      size = scaled_size(size)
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
      [w, row * lines.size]
    end

    # A text size (nil: the default) under the "font size" preference.
    def scaled_size(size)
      k = Renpy.font_scale(@store)
      return size if k == 1.0
      ((size || RGSS::Font.default_size) * k).round
    end

    def update_dynamic(d)
      t = @elapsed - d[:start]
      d[:next] = nil
      ok, pair = Renpy::PyLib.screen_call(d[:fn], [t, t], @store, "DynamicDisplayable")
      return unless ok
      unless pair.is_a?(Array) && pair.size == 2
        note("DynamicDisplayable callback must return (displayable, delay)")
        return
      end
      child, delay = pair
      r = Renpy::PyLib.render(child, RGSS::Graphics.width, RGSS::Graphics.height, t, @store)
      Renpy::PyLib.take_redraws
      d[:render] = r
      d[:next] = @elapsed + Renpy::Expr.num(delay) unless delay.nil?
    rescue Renpy::ExprError => e
      note("DynamicDisplayable: #{e.message}")
    end

    def image_size(name)
      src = @project.images[name]
      callback = src.is_a?(String) ? src[/\ADynamicDisplayable\(\s*([\w.]+)\s*\)\z/, 1] : nil
      unless callback.nil?
        unless @dynamic.key?(name)
          fn = Renpy::Expr.value(callback, @store)
          @dynamic[name] = { fn: fn, start: @elapsed }
          update_dynamic(@dynamic[name])
        end
        r = @dynamic[name][:render]
        return nil if r.nil?
        return [r.data[:w].round, r.data[:h].round]
      end
      b = image(name)
      b.nil? ? nil : [b.width, b.height]
    end

    # Whether name is an image, without logging a missing one (an
    # imagemap's `auto` probes names that need not exist).
    def image_known?(name)
      name.include?(".") ? !image(name).nil? : !Renpy.resolve_image(@project, name).nil?
    end

    # A missing or unloadable image is logged and takes no room.
    def image(name)
      return @images[name] if @images.key?(name)
      @images[name] = RenpyVN.screen_image(@project, name, lambda { |m| note(m) })
    end

    def draw
      drop_sprites
      act = active
      lit = @modal || !@selected_action.nil? ? act[@index] : (@focus.nil? ? nil : act[@focus])
      tell_buttons(lit)
      @caret_item = focused_input
      return draw_units(lit) unless @groups.empty?
      @lit = lit
      draw_run(@items.each_with_index.to_a) unless @items.empty?
      @sprite = @sprites[0]
    end

    # A bar at the focused input's caret, on its row and after the text
    # left of it.
    def draw_caret(c, it, x, y, w, row, align, lines)
      before = plain(it.extra[:before]).split("\n", -1)
      before = [""] if before.empty?
      k = before.size - 1
      lw = c.text_size(lines[k] || "").width
      x += align == 1 ? (w - lw) / 2 : (align == 2 ? w - lw : 0)
      h = row > 12 ? row - 8 : row
      c.fill_rect(x + c.text_size(before.last).width, y + k * row + (row - h) / 2, 2, h, c.font.color)
    end

    def draw_item(c, it, x, y, selected)
      case it.kind
      when :frame
        draw_background(c, it, x, y, selected)
      when :foreground
        paint_prop(c, it.extra[:owner], "foreground", x, y, it.w, it.h, selected)
      when :bar, :viewport
        draw_element(c, it, x, y, selected)
      when :cdd
        draw_cdd(c, it, x, y)
      when :text, :button
        draw_background(c, it, x, y, selected) if it.kind == :button
        c.fill_rect(x, y, it.w, it.h, RGSS::Color.new(255, 255, 255, 64)) if selected && !hover_look?(it)
        return if container?(it)
        on = checked?(it)
        color = on ? item_color_of(it, [selected ? "selected_hover_color" : "selected_idle_color", "selected_color"]) : nil
        color = item_color(it, selected) if color.nil?
        off = it.kind == :button && !live?(it)
        color = item_color_of(it, ["insensitive_color"]) if off
        c.font.color = color.nil? ? RGSS::Color.new(255, 255, 255, 255) : text_color(color)
        button = it.kind == :button
        size = scaled_size(Renpy.screen_size_prop(Renpy::ScreenNode.new(button ? :textbutton : :text, nil, it.props, [], 0), it.scope))
        old = c.font.size
        c.font.size = size unless size.nil?
        pl, pt, pr, pb = button ? Renpy.screen_button_padding(it.props, it.scope) : [0, 0, 0, 0]
        align = item_align(it)
        input = it.extra.is_a?(Hash) && !it.extra[:before].nil? && it.equal?(@caret_item)
        # An input keeps its trailing empty row, where the caret can be.
        lines = input ? plain(it.text).split("\n", -1) : plain(it.text).split("\n")
        # Only the input typing goes to has a caret (Ren'Py's editable one).
        caret = input && RenpyVN.caret_shown?(@store, @caret_t)
        th = it.h - pt - pb
        row = lines.empty? ? th : th / lines.size
        text_look(c, it) do
          lines.each_with_index do |l, k|
            draw_text_line(c, it, x + pl, y + pt + k * row, it.w - pl - pr, row, l, align, selected)
          end
          draw_caret(c, it, x + pl, y + pt, it.w - pl - pr, row, align, lines) if caret
        end
        c.font.size = old unless size.nil?
        paint_prop(c, it, "foreground", x, y, it.w, it.h, selected) if button
      when :image, :imagebutton
        return draw_hotspot(c, it, x, y, selected) if it.extra.is_a?(Hash) && !it.extra[:map].nil?
        name = it.kind == :imagebutton && selected && !it.image.nil? && !image(it.image).nil? ? it.image : it.text
        name = state_look(it, selected) || name if it.extra.is_a?(Hash) && !it.extra[:look].nil?
        if @dynamic.key?(name)
          r = @dynamic[name][:render]
          return r.nil? ? nil : paint_render(c, r, x, y)
        end
        b = name.nil? ? nil : image(name)
        c.blt(x, y, b, RGSS::Rect.new(0, 0, b.width, b.height)) unless b.nil?
        framed = it.kind == :imagebutton && paint_prop(c, it, "foreground", x, y, it.w, it.h, selected)
        c.fill_rect(x, y + it.h - 2, it.w, 2, RGSS::Color.new(255, 255, 255, 160)) if selected && !framed && name == it.text
      end
    end

    # The picture of an imagebutton that is selected or off, if it has one.
    def state_look(it, selected)
      looks = it.extra[:look]
      return looks["insensitive"] unless live?(it)
      chosen?(it) ? looks[selected ? "selected_hover" : "selected_idle"] : nil
    end

    def text_color(hex)
      rgba = Renpy.style_rgba(hex)
      return RGSS::Color.new(255, 255, 255, 255) if rgba.nil?
      RGSS::Color.new(rgba[0], rgba[1], rgba[2], rgba[3])
    end
  end

  # What Show puts over a menu (the title, a ShowMenu screen). The last one
  # with a button takes the input until it goes; the others only run.
  class ScreensOver
    ACTIONS = %w[Show ShowTransient Hide ToggleScreen].freeze

    # live: as ScreenView's; z: over the menu's own.
    def initialize(project, store, live, checked, z = ScreenView::Z + 20)
      @project = project
      @store = store
      @live = live
      @checked = checked
      @z = z
      @views = {}
    end

    # The item picked or fired this frame: in the menu's own view, or a
    # screen over it.
    def update(view)
      top = @views.values.reverse.find { |v| v.modal? || !v.active.empty? }
      @fired = nil
      out = nil
      ([view] + @views.values).each do |v|
        it = v.equal?(top || view) ? v.update : v.tick
        next if it.nil? || !out.nil?
        out = it
        @fired = v
      end
      out
    end

    # Whether a screen over the menu has the input.
    def input?
      @views.values.any? { |v| v.modal? || !v.active.empty? }
    end

    def run(kind, args, scope)
      pos, kw = Renpy.call_values(args.reject { |a| a.match?(/\Atransition\s*=(?!=)/) }.join(", "), scope)
      name = pos.shift || kw.delete("screen") || (@fired.nil? ? nil : @fired.name)
      pos.shift if !pos.empty? && kind != "Hide"
      return hide(name) if kind == "Hide" || (kind == "ToggleScreen" && @views.key?(name))
      sc = @project.screens[name]
      return $stderr.puts("[RENPY-SCREEN] #{kind}: no screen #{name.inspect}") if sc.nil?
      @views.keys.each { |n| hide(n) if Renpy.screen_tag(@project.screens[n]) == Renpy.screen_tag(sc) }
      v = ScreenView.new(@project, sc, @store, true, [pos, kw.reject { |k, _| k.start_with?("_") }], @live)
      v.z = @z + @views.size
      v.checked = @checked
      v.refresh(@store)
      @views[name] = v
      $stderr.puts "[RENPY-SCREEN] show #{name} over the menu"
    end

    def hide(name)
      v = @views.delete(name)
      return if v.nil?
      v.dispose
      $stderr.puts "[RENPY-SCREEN] hide #{name}"
    end

    def refresh
      @views.each_value { |v| v.refresh(@store) }
    end

    def dispose
      @views.each_value { |v| v.dispose }
      @views = {}
    end
  end

  # The game's `screen main_menu()` as the title: Start() runs the game,
  # ShowMenu("load") opens the Load slot picker, Quit() ends the run.
  class ScreenMenuScene
    ACTIONS = (%w[Start ShowMenu Quit NullAction Continue Preference Language] + ScreensOver::ACTIONS + Renpy::Action::DATA + Renpy::VOICE_ACTIONS).freeze

    # on_start takes the Start("label") argument (nil: start).
    # on_replay: what Replay() runs, given its [label, scope].
    attr_writer :on_replay

    def initialize(project, screen, store, on_start, on_load)
      @project = project
      @store = store
      @on_start = on_start
      @on_load = on_load
      @picker = nil
      @prefs = nil
      @view = ScreenView.new(project, screen, store, true, nil, lambda { |src| ScreenMenuScene.runs?(src) })
      @view.checked = lambda { |src| ScreenMenuScene.checked?(@store, src) }
      @over = ScreensOver.new(project, store, lambda { |src| ScreenMenuScene.runs?(src) },
                              lambda { |src| ScreenMenuScene.checked?(@store, src) })
    end

    # Runs the screen's `on "show"` actions once the title is in use.
    def shown
      @view.on_items("show").each { |it| run_actions(it) }
    end

    def self.runs?(src)
      Renpy.screen_actions(src).all? do |name, args|
        next false if args.nil? || !ACTIONS.include?(name)
        next Renpy.pref_name?(Renpy.literal_of(args[0].to_s)) if name == "Preference"
        next true if name != "ShowMenu"
        to = Renpy.literal_of(args[0].to_s)
        to == "load" || Renpy.menu_screen?(to)
      end
    end

    # A Preference button at its current value, or a voice mute in its
    # state, shows selected.
    def self.checked?(store, src)
      Renpy.screen_actions(src).any? do |name, args|
        next false if args.nil?
        next Renpy.voice_action_selected?(store, name, args) if name == "SetVoiceMute" || name == "ToggleVoiceMute"
        next Renpy.language == Renpy.language_arg(args, store) if name == "Language"
        next false if name != "Preference"
        Renpy.preference_selected?(store, Renpy.literal_of(args[0].to_s),
                                   args.size > 1 ? Renpy::Expr.value(args[1], store) : nil)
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

    # The menu a replay was picked in.
    def open_menu(name)
      @prefs = PrefsMenu.new(@project, @store, lambda { |src| ScreenMenuScene.checked?(@store, src) },
                             lambda { |n, v| Renpy.title_change(@project, @store, n, v) }, nil, name)
      @prefs.on_load = lambda { |slot| load_slot(slot) }
      @prefs.on_replay = lambda { |r| replay(r, name) }
    end

    def update
      if @picker
        update_picker
        return
      end
      unless @gallery.nil?
        @gallery = nil unless @gallery.update.nil?
        return
      end
      unless @prefs.nil?
        open = @prefs
        done = open.update
        @prefs = nil if !done.nil? && @prefs.equal?(open)
        return
      end
      it = @over.update(@view)
      run(it) unless it.nil? || it.action.nil?
    end

    private

    def run(it)
      $stderr.puts "[RENPY-SCREEN] main_menu pick #{it.text.inspect}"
      run_actions(it)
    end

    # Runs its actions in order; one that leaves the title stops the rest.
    def run_actions(it)
      Renpy.screen_actions(it.action).each do |name, args|
        $stderr.puts "[RENPY-SCREEN] action #{name}(#{args.nil? ? '' : args.join(', ')})"
        case args.nil? ? nil : name
        when "Start"
          label = args.empty? ? nil : Renpy.literal_of(args[0])
          leave
          @on_start.call(label)
          return
        when "Continue"
          return if load_slot(Renpy::AUTO_SLOT)
        when "ShowMenu"
          to = Renpy.literal_of(args[0].to_s)
          if Renpy.menu_screen?(to)
            open_menu(to)
          else
            @picker = SlotPicker.new(@project, (1..Renpy::SAVE_SLOTS).to_a, "Load")
          end
          return
        when "Preference"
          Renpy.title_preference(@store, @project.dir, Renpy.literal_of(args[0].to_s),
                                 args.size > 1 ? Renpy::Expr.value(args[1], it.scope) : nil)
        when "Language"
          Renpy.choose_language(@project, @store, Renpy.language_arg(args, it.scope))
        when "SetVoiceMute", "ToggleVoiceMute", "VoiceReplay", "PlayCharacterVoice"
          Renpy.title_voice_action(@project, @store, name, args, it.scope)
        when "Quit"
          exit
        when *ScreensOver::ACTIONS
          @over.run(name, args, it.scope)
        when *Renpy::Action::DATA
          Renpy::Action.run(name, args, it.scope, @store, @view.locals)
        when "NullAction"
          nil
        else
          r = Renpy::PyLib.run_action(name, args, it.scope)
          return load_slot(r[1]) if !r.nil? && r[0] == :load
          return replay(r[1], nil) if !r.nil? && r[0] == :replay
          @gallery = GalleryShow.new(@project, @store, r[1]) if !r.nil? && r[0] == :gallery
          next unless r.nil?
          $stderr.puts "[RENPY-SCREEN] action #{name}: not supported at the title; ignored"
        end
      end
      @over.refresh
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
        leave
        @on_load.call(r)
      end
    end

    def replay(what, menu)
      leave
      @on_replay.call(what, menu)
    end

    def leave
      @over.dispose
      @view.dispose
    end

    # Leaves the title for a slot; false when it is empty.
    def load_slot(slot)
      unless Renpy.parse_save(@project.dir, slot)
        $stderr.puts "[RENPY-SCREEN] Continue: slot #{slot} is empty"
        return false
      end
      leave
      @on_load.call(slot)
      true
    end
  end

  # A preference changed at the title: no game runs yet, so the title
  # music's volume is the only one to follow it.
  # A preferences screen's change at the title: a language, or a preference.
  def self.title_change(project, store, name, value)
    return choose_language(project, store, value) if name == "language"
    title_preference(store, project.dir, name, value)
  end

  def self.title_preference(store, dir, name, value)
    r = Renpy.apply_preference(store, dir, name, value)
    RGSS::Audio.bgm_volume((Renpy.mixer_gain(store, "music") * 100).round) if r == "music" || r == "main"
  end

  # The game's main_menu screen as a scene, or nil (logged) when the game
  # has none, the subset cannot draw all of it, or it offers no Start().
  def self.game_main_menu(project, on_start, on_load, on_replay = nil)
    sc = project.screens["main_menu"]
    return nil if sc.nil?
    probs = Renpy.screen_problems(sc, project.screens)
    unless probs.empty?
      $stderr.puts "[RENPY-SCREEN] main_menu: not drawable (#{probs.join(', ')}); built-in title"
      return nil
    end
    store = Renpy.title_store(project)
    PlayScene::Sounds.new(project, store)
    scene = ScreenMenuScene.new(project, sc, store, on_start, on_load)
    scene.on_replay = on_replay
    unless scene.starts?
      $stderr.puts "[RENPY-SCREEN] main_menu: no Start() button; built-in title"
      scene.dispose
      return nil
    end
    $stderr.puts "[RENPY-SCREEN] main_menu: the game's screen is the title"
    scene.shown
    scene
  end

  class PlayScene
    # Whether a screen over the game can run every action in src.
    def self.runs?(src)
      Renpy.screen_actions(src).all? do |name, args|
        next false if args.nil? || !Renpy::StdLib::NATIVE.include?(name)
        next Renpy.pref_name?(Renpy.literal_of(args[0].to_s)) if name == "Preference"
        next true if name != "ShowMenu"
        to = Renpy.show_menu_screen(args)
        to == "save" || to == "history" || Renpy.menu_screen?(to)
      end
    end

    private

    # `call screen`: modal until a Return or Jump action ends it. A screen
    # that is missing, or has neither a button to pick nor a timer, would
    # wait forever, so it is logged and the script goes on.
    def call_screen(name, args = nil, values = nil)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] call: no screen #{name.inspect}"
        return false
      end
      view = ScreenView.new(@project, sc, @store, true, values || Renpy.screen_arg_values(args, @store),
                            lambda { |src| PlayScene.runs?(src) })
      if view.active.empty? && !view.timed?
        $stderr.puts "[RENPY-SCREEN] call #{name}: no button with an action; continuing"
        view.dispose
        return false
      end
      $stderr.puts "[RENPY-SCREEN] call #{name}"
      view.checked = lambda { |src| action_checked?(src) }
      replaced = replace_screens(name)
      @screen_call = view
      run_screen_event(view, replaced ? "replace" : "show")
      true
    end

    # values: [positional, keyword] already evaluated (renpy.show_screen).
    def show_screen(name, args = nil, values = nil)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] show: no screen #{name.inspect}"
        return
      end
      old = @screens_shown[name]
      replaced = replace_screens(name)
      values ||= Renpy.screen_arg_values(args, @store)
      (@screen_args ||= {})[name] = values
      @screens_shown[name] = ScreenView.new(@project, sc, @store, false, values,
                                            lambda { |src| PlayScene.runs?(src) }, old)
      @screens_shown[name].checked = lambda { |src| action_checked?(src) }
      bars = @screens_shown[name].items.count { |it| it.kind == :bar }
      adj = @screens_shown[name].adjustable_bars.size
      $stderr.puts "[RENPY-SCREEN] show #{name}#{bars.zero? ? '' : " (#{bars} bars, #{adj} adjustable over the game)"}"
      run_screen_event(@screens_shown[name], replaced ? "replace" : "show")
    end

    # Takes down the screens shown with name's tag (a screen's own name
    # unless it sets one), which it replaces; whether there were any.
    def replace_screens(name)
      tag = Renpy.screen_tag(@project.screens[name])
      gone = @screens_shown.keys.select { |n| Renpy.screen_tag(@project.screens[n]) == tag }
      gone.each do |n|
        view = @screens_shown.delete(n)
        run_screen_event(view, "replaced")
        # A re-show of the same screen goes on with its transforms.
        n == name ? view.dispose : retire_view(view)
      end
      !gone.empty?
    end

    def hide_screen(name)
      view = @screens_shown.delete(name)
      if view.nil?
        $stderr.puts "[RENPY-SCREEN] hide: #{name.inspect} is not shown"
      else
        run_screen_event(view, "hide")
        retire_view(view)
        $stderr.puts "[RENPY-SCREEN] hide #{name}"
        collect_gens("hidden screen's")
      end
    end

    # renpy.show_screen(name, *args, **kwargs) / renpy.hide_screen(name)
    # from Python: arguments read against scope. The hook, or nil.
    def python_screen_hook(text, scope)
      m = text.match(/\Arenpy\.(show|hide)_screen\((.*)\)\z/m)
      return nil if m.nil?
      args = Renpy.split_args(m[2])
      lambda do
        name = args.empty? ? nil : Renpy::Expr.value(args[0], scope)
        unless name.is_a?(String)
          $stderr.puts "[RENPY-SCREEN] renpy.#{m[1]}_screen(#{m[2]}): needs a screen name"
          return false
        end
        if m[1] == "hide"
          hide_screen(name)
          return false
        end
        pos, kw = Renpy.call_values(args[1..].join(", "), scope)
        drop_screen_options(kw, "renpy.show_screen")
        show_screen(name, nil, [pos, kw])
        false
      end
    end

    # Timers of shown screens run every frame.
    def tick_screens
      @screens_shown.values.each do |v|
        it = v.tick
        next if it.nil? || it.action.nil?
        end_with(run_screen_item(it, v))
      end
    end

    # A drag on a shown viewport or input to a shown bar;
    # true when one took the frame, so that click does not also advance.
    def scroll_or_adjust_screens
      return false if @screens_shown.empty? || !@prefs.nil? || !@history_win.nil?
      @screens_shown.values.each do |v|
        r = v.drag_input
        r = v.drag_viewport ? :held : v.bar_input if r.nil?
        next if r.nil?
        if r.is_a?(Renpy::ScreenItem)
          ending = run_screen_item(r, v)
          @screens_shown.each_value { |o| o.refresh(@store) }
          end_with(ending)
        end
        return true
      end
      false
    end

    # Typing, caret keys or a click this frame into a shown screen's input;
    # true when one took it (Return and Jump outside call screen are
    # dropped, as tick_screens').
    def type_into_screens
      typed = RGSS::Input.text
      @screens_shown.values.each do |v|
        r = v.type_text(typed)
        next if r.nil?
        ending = r.is_a?(Renpy::ScreenItem) ? run_screen_item(r, v) : nil
        @screens_shown.each_value { |o| o.refresh(@store) unless o.equal?(v) }
        end_with(ending)
        return true
      end
      false
    end

    # While a screen is called the scene also holds @waiting, so every
    # `step until @waiting ...` stops; it is cleared when the call ends.
    def update_screen_call
      return update_prefs unless @prefs.nil?
      return update_history if @history_win
      it = @screen_call.update
      return if it.nil? || it.action.nil?
      $stderr.puts "[RENPY-SCREEN] call pick #{it.text.inspect}" if it.kind == :button || it.kind == :imagebutton
      ending = run_screen_item(it, @screen_call)
      return finish_screen_call(ending) unless ending.nil?
      # The action may have taken the screen down (a load, a rollback).
      @screen_call.refresh(@store) unless @screen_call.nil?
      @screens_shown.each_value { |v| v.refresh(@store) }
    end

    # The called screen is left: the script goes on, at the pc ending names
    # or, for :return, where it called.
    def finish_screen_call(ending)
      run_screen_event(@screen_call, "hide")
      retire_view(@screen_call)
      @screen_call = nil
      collect_gens("called screen's")
      @waiting = false
      if ending.is_a?(Integer)
        drop_python("Jump") unless @py_task.nil?
        @pc = ending
      else
        @py_result = @store["_return"] unless @py_task.nil?
      end
      @screens_shown.each_value { |v| v.refresh(@store) }
      advance
    end

    # Runs an item's actions in order; :return or a jump target pc ends the
    # call, the last one wins.
    def run_screen_item(it, view)
      ending = nil
      changed = it.extra.is_a?(Hash) ? it.extra[:changed] : nil
      with_action_view(view) do
        if changed.nil?
          Renpy.screen_actions(it.action).each do |name, args|
            r = run_screen_action(name, args, it.scope, view)
            ending = r unless r.nil?
          end
        else
          ending = action_ending(Renpy::PyLib.tell_bar(changed, it.action, it.scope))
        end
      end
      collect_gens("dropped")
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
        label_ending(:jump, [Renpy::Expr.value(args[0].to_s, scope), [], {}])
      when "Call"
        pos, kw = Renpy.call_values(args.join(", "), scope)
        label_ending(:call, [pos.shift || kw.delete("label"), pos, kw])
      when *Renpy::Action::DATA
        var = Renpy::Action.run(name, args, scope, @store, view.locals)
        unless var.nil?
          @constants.delete(var)
          $stderr.puts "[RENPY-VAR] #{var} = #{Renpy::Expr.repr(@store[var])}"
        end
        nil
      when "Show", "Hide", "ShowTransient", "ToggleScreen"
        screen_action(name, args, scope)
        nil
      when "ShowMenu"
        if Renpy.show_menu_screen(args) == "save" && @picker.nil? && !Renpy.menu_screen?("save")
          @picker = SlotPicker.new(@project, (Renpy::AUTO_SLOT + 1..Renpy::SAVE_SLOTS).to_a, "Save")
        elsif !run_control_action(name, args)
          $stderr.puts "[RENPY-SCREEN] action #{shown}: not supported; ignored"
        end
        nil
      when "Quit"
        quit_action(args, scope)
        nil
      when "Language"
        set_language(Renpy.language_arg(args, scope))
        nil
      when "NullAction"
        nil
      else
        handled, ending = run_py_action(name, args, scope)
        return ending if handled
        $stderr.puts "[RENPY-SCREEN] action #{shown}: not supported; ignored" unless run_control_action(name, args, scope)
        nil
      end
    end

    # The game's `screen choice(items)` for a menu's rows, or nil to use
    # the built-in window: its problems are logged once, and a screen that
    # does not draw one button per row is not used.
    def choice_screen_view(rows, name = "choice", extra = {})
      sc = @project.screens[name]
      @choice_screen_off ||= {}
      $stderr.puts "[RENPY-SCREEN] menu: no screen #{name}; built-in choice window" if sc.nil? && name != "choice"
      return nil if sc.nil? || @choice_screen_off[name]
      probs = Renpy.screen_problems(sc, @project.screens)
      unless probs.empty?
        $stderr.puts "[RENPY-SCREEN] #{name}: not drawable (#{probs.join(', ')}); built-in choice window"
        @choice_screen_off[name] = true
        return nil
      end
      view = ScreenView.new(@project, sc, @store, false, [[Renpy.choice_items(rows.map { |r| r[0] })], extra])
      n = view.items.select { |it| it.action.to_s.start_with?("_choice(") }.size
      if n != rows.size
        $stderr.puts "[RENPY-SCREEN] #{name}: drew #{n} of #{rows.size} options; built-in choice window"
        view.dispose
        return nil
      end
      $stderr.puts "[RENPY-SCREEN] #{name}: #{rows.size} options through the game's screen"
      view
    end

    # The game's `screen say(who, what)` sets where the dialogue window sits
    # and its width (and height, when the screen fixes one); the window's
    # text drawing, paging and stages stay built in. Only a window holding
    # `text what id "what"` with its own position and width counts.
    def apply_say_screen
      @say_h = SAY_H
      @say_bottom = RGSS::Graphics.height
      init_play_style
      sc = @project.screens["say"]
      return if sc.nil?
      geo = say_screen_window(sc)
      if geo.is_a?(String)
        $stderr.puts "[RENPY-SCREEN] say: #{geo}; built-in say window"
        return
      end
      return apply_say_geo(geo) if geo.is_a?(Hash)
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
      items = say_items(sc, "Who")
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
      return say_geo(sc, items, win, what) if say_placed?(what)
      [win.x, win.y, win.w, win.h, %w[ysize yfill xysize area].any? { |k| pr.key?(k) }]
    end
  end

  # ---- Screen elements: the mouse and `on` events.

  # The mouse, sampled once a frame (main_loop) from mruby-rgss: a move
  # and a fresh press are this frame's edges, so hovering selects and a
  # click picks. Backends without a mouse report (0, 0) unpressed: no edges.
  module Pointer
    @x = 0
    @y = 0
    @down = false
    @moved = false
    @click = false
    @up = false
    @rel = [0, 0]
    @active = false

    def self.poll
      x = RGSS::Input.mouse_x
      y = RGSS::Input.mouse_y
      down = RGSS::Input.mouse_pressed?
      @moved = x != @x || y != @y
      @click = down && !@down
      @up = !down && @down
      @rel = [x - @x, y - @y]
      @active = true if @moved || down
      @x = x
      @y = y
      @down = down
    end

    def self.x
      @x
    end

    def self.y
      @y
    end

    def self.active?
      @active
    end

    def self.moved?
      @moved
    end

    def self.click?
      @click
    end

    def self.down?
      @down
    end

    # A press kept back until the button came up (PlayScene#widget_events).
    def self.click_now
      @click = true
    end

    # The button came up this frame.
    def self.up?
      @up
    end

    # How far it moved this frame, [x, y].
    def self.rel
      @rel
    end

    def self.over?(r)
      @x >= r[0] && @y >= r[1] && @x < r[0] + r[2] && @y < r[1] + r[3]
    end
  end

  class SlotPicker
    # Hover moves the cursor to the row under the pointer; true on a click
    # there. Rows sit under the title row inside the window's 16px inset.
    def pointer_pick
      return false unless Pointer.moved? || Pointer.click?
      hit = nil
      @slots.each_index do |i|
        hit = i if Pointer.over?([@window.x + 16, @window.y + 48 + i * 28, @window.width - 32, 28])
      end
      return false if hit.nil?
      if hit != @index
        @index = hit
        refresh
      end
      Pointer.click?
    end
  end

  class PlayScene
    private

    # Hover moves the menu cursor to the option under the pointer; true on
    # a click there. Built-in rows sit 8px into the window's 16px inset.
    def pointer_choice
      return false unless Pointer.moved? || Pointer.click?
      hit = nil
      if @choice_view.nil?
        win = @choices_win
        @choice_rows.each_index do |i|
          hit = i if Pointer.over?([win.x + 16, win.y + 24 + i * 28, win.width - 32, 28])
        end
      else
        @choice_view.items.each do |it|
          m = it.action.to_s.match(/\A_choice\((\d+)\)\z/)
          hit = m[1].to_i if !m.nil? && @choice_view.over?(it)
        end
      end
      return false if hit.nil?
      if hit != @choice_index
        @choice_index = hit
        refresh_choices
      end
      Pointer.click?
    end

    # Runs view's `on` actions for event; a Return or Jump there ends
    # nothing. Nested past a few levels (a screen showing itself on show)
    # the event is dropped.
    def run_screen_event(view, event)
      @screen_events = (@screen_events || 0) + 1
      items = view.on_items(event)
      if @screen_events > 4 && !items.empty?
        $stderr.puts "[RENPY-SCREEN] #{view.name}: on #{event.inspect} nested too deep; dropped"
        items = []
      end
      items.each do |it|
        $stderr.puts "[RENPY-SCREEN] #{view.name}: on #{event.inspect}"
        ending = run_screen_item(it, view)
        $stderr.puts "[RENPY-SCREEN] #{view.name}: Return/Jump in on #{event.inspect}; ignored" unless ending.nil?
      end
    ensure
      @screen_events -= 1
    end
  end
  # ---- end of screen elements
end

# ---- Screen transforms: `at` on a displayable or a whole screen.

module Renpy
  # A displayable drawn through one transform. In its parent's coordinates it
  # is the w x h box at (x, y) the transform makes of its cw x ch child, whose
  # items keep the child's own coordinates. rec is what outlives a layout:
  # { player:, instrs:, state: the button state it was last told }. clip and
  # vp are as a ScreenItem's; units are the items and groups right inside.
  class ScreenGroup
    attr_accessor :x, :y, :clip, :vp, :parent, :slot, :units, :stale, :base, :pic, :pic_key, :origin, :seen, :parts
    attr_reader :rec, :cw, :ch, :w, :h

    def initialize(rec, cw, ch)
      @rec = rec
      @cw = cw
      @ch = ch
      @x = 0
      @y = 0
      @units = []
      @stale = true
      @origin = [0, 0]
      measure
    end

    def player
      @rec[:player]
    end

    def measure
      @w, @h = extent.map { |v| v.round }
    end

    # The box the child takes. A camera's `rotate` turns its view instead.
    def extent
      pl = player
      return pl.extent(*pl.child_size) unless camera?
      w, h = pl.child_size
      [w * pl.zoom_x, h * pl.zoom_y]
    end

    # Whether its transform has `perspective`, and so is a camera in front of
    # the child.
    def camera?
      !player.space("perspective").nil?
    end

    def staged?
      player.staged?
    end

    # Whether an effect needs the child as one picture first; what is 3D in
    # there is flat from here on.
    def flat?
      player.blur > 0 || !player.layout.nil? || !player.shader.nil?
    end

    # A GLTFModel right inside it.
    def models
      @units.select { |u, i| !i.nil? && !Renpy.screen_model(u).nil? }
    end

    # Whether one flat picture cannot show it: it leaves the plane, or
    # something in it does, is a model or blends with what is on the screen.
    def deep?
      return true if staged?
      return false if flat?
      @units.any? { |u, i| i.nil? ? u.apart? : !Renpy.screen_model(u).nil? }
    end

    # Whether what it lies in cannot have it drawn into its own picture.
    def apart?
      player.blend_type != 0 || deep?
    end

    # [4x4 matrix, a camera's two factors for Model.place or nil]: from the child's
    # coordinates to [x * w, y * w, z, w] of the parent's, in the order of
    # Ren'Py's RenderTransform. outer: the lens around it, nil for none;
    # near things have the smaller z / w, and only -1 to 1 is seen.
    def stand(outer, store)
      st = Renpy::Stage
      pl = player
      pw, ph = pl.picture
      cx, cy = child_crop
      down = pl.mirror_y
      sx = pl.mirror? == down ? pl.zoom_x : -pl.zoom_x
      sy = down ? -pl.zoom_y : pl.zoom_y
      z = pl.zoom
      if camera?
        lens = lens(store)
        see = st.mul(pl.view(@w, @h, lens), st.mul(st.scale(sx, sy, z), st.offset(-cx, -cy, 0)))
        # A crop or a flip moves the picture the camera took.
        to = st.offset(@x + (sx < 0 ? @w : 0) - out_crop(0) * sx, @y + (sy < 0 ? @h : 0) - out_crop(1) * sy, 0)
        return [st.mul(to, st.mul(ScreenGroup.projection(@w, @h, lens), see)), [st.mul(to, st.projection(@w, @h, lens)), see]]
      end
      r = pl.placement[3] * Math::PI / 180.0
      c = Math.cos(r)
      s = Math.sin(r)
      a = c * sx
      b = -s * sy
      d = s * sx
      e = c * sy
      px = pw / 2.0 + cx + out_crop(0)
      py = ph / 2.0 + cy + out_crop(1)
      m = [a, b, 0.0, @x + @w / 2.0 - a * px - b * py, d, e, 0.0, @y + @h / 2.0 - d * px - e * py,
           0.0, 0.0, z.to_f, 0.0, 0.0, 0.0, 0.0, 1.0]
      if pl.staged?
        w = RGSS::Graphics.width.to_f
        h = RGSS::Graphics.height.to_f
        eye = [w / 2.0, h / 2.0, (outer || st.lens(true, w, store))[1]]
        m = st.mul(pl.stand(@x, @y, @w, @h, outer, eye), m)
      end
      [m, nil]
    end

    def lens(store)
      Renpy::Stage.lens(player.space("perspective"), RGSS::Graphics.width.to_f, store)
    end

    # Matrix.perspective of Ren'Py over its middle number.
    def self.projection(w, h, lens)
      m = Renpy::Stage.projection(w, h, lens)
      n, p, f = lens
      m[10] = -(f + n) / (f - n).to_f / p
      m[11] = (f + n - 2.0 * f * n / p) / (f - n)
      m
    end

    # The crop's corner where it cuts the child (as rotate has it), and where
    # it cuts the transformed picture to the box instead.
    def child_crop
      c = player.crop_box
      c.nil? || !turned? ? [0, 0] : [c[0], c[1]]
    end

    def out_crop(i)
      c = player.crop_box
      c.nil? || turned? ? 0 : c[i]
    end

    def turned?
      !player.sprite[4].nil?
    end

    # What cuts its child: [whether in the child's coordinates, rect].
    def cut
      c = player.crop_box
      return nil if c.nil?
      turned? ? [true, c] : [false, [@x, @y, @w, @h]]
    end

    def top
      g = self
      g = g.parent until g.parent.nil?
      g
    end

    # What moves the box, and so may move its neighbours.
    def spot
      e = extent
      # A camera stays where it is and looks elsewhere.
      pl = camera? ? {} : player.placed(@cw, @ch)
      [e[0].round, e[1].round, pl.map { |k, v| v.is_a?(Array) ? [k, v] : [k, v.nil? ? nil : v.round] }]
    end

    # What changes the picture in it.
    def look
      pl = player
      _, _, opacity, _, turned, crop = pl.sprite
      [opacity, pl.zoom_x, pl.zoom_y, pl.mirror?, turned, crop, pl.layout, pl.matrix, pl.blur, pl.shader,
       pl.uniforms.dup, pl.blend_type, pl.nearest] + (pl.staged? ? [placed_in_space(pl)] : [])
    end

    # The 3D state of a player: where it stands does not count.
    def placed_in_space(pl)
      Renpy::Stage::NUMBERS.map { |p| pl.number(p) } + Renpy::Stage::VALUES.map { |p| pl.space(p) } +
        (camera? ? pl.camera_at(@w, @h) : [])
    end

    # Whether the child's own box is all the picture has: a crop, tiles and a
    # shader work on that box, not on what sticks out of it.
    def boxed?
      !player.crop_box.nil? || !player.layout.nil? || !player.shader.nil?
    end

    # Where the picture's top-left is in child coordinates.
    def picture_at
      boxed? ? [0, 0] : @origin
    end

    # [a, b, c, d, e, f]: the picture's (x, y) is drawn at
    # (a*x + b*y + c, d*x + e*y + f) of the parent. The picture is flipped,
    # scaled and turned clockwise about its middle, in the box's middle.
    def map
      pl = player
      pw, ph = pl.picture
      down = pl.mirror_y
      sx = pl.mirror? == down ? pl.zoom_x : -pl.zoom_x
      sy = down ? -pl.zoom_y : pl.zoom_y
      r = pl.placement[3] * Math::PI / 180.0
      c = Math.cos(r)
      s = Math.sin(r)
      a = c * sx
      b = -s * sy
      d = s * sx
      e = c * sy
      ew, eh = pl.extent(*pl.child_size)
      ox, oy = picture_at
      px = pw / 2.0 - ox
      py = ph / 2.0 - oy
      [a, b, @x + ew / 2.0 - a * px - b * py, d, e, @y + eh / 2.0 - d * px - e * py]
    end

    # The inverse of map; nil when the picture has no area.
    def back
      a, b, c, d, e, f = map
      det = a * e - b * d
      return nil if det.abs < 1.0e-9
      [e / det, -b / det, (b * f - c * e) / det, -d / det, a / det, (c * d - a * f) / det]
    end

    # The box [x, y, w, h] of the parent a pw x ph picture covers.
    def cover(pw, ph)
      a, b, c, d, e, f = map
      xs = [c, a * pw + c, b * ph + c, a * pw + b * ph + c]
      ys = [f, d * pw + f, e * ph + f, d * pw + e * ph + f]
      # Rounding dust must not add a row to a picture at its own size.
      x0 = (xs.min + 0.001).floor
      y0 = (ys.min + 0.001).floor
      [x0, y0, (xs.max - 0.001).ceil - x0, (ys.max - 0.001).ceil - y0]
    end

    # The child's point drawn at (px, py) of the parent; nil where strict and
    # nothing of the child is drawn there.
    def into(px, py, strict)
      return nil if strict && !@clip.nil? && !(px >= @clip[0] && py >= @clip[1] &&
                                               px < @clip[0] + @clip[2] && py < @clip[1] + @clip[3])
      m = back
      return nil if m.nil?
      ox, oy = picture_at
      x = m[0] * px + m[1] * py + m[2] + ox
      y = m[3] * px + m[4] * py + m[5] + oy
      crop = player.crop_box
      unless crop.nil?
        return nil if strict && !(x >= 0 && y >= 0 && x < crop[2] && y < crop[3])
        x += crop[0]
        y += crop[1]
      end
      lay = player.layout
      return [x, y] if lay.nil?
      hit = lay[2].find { |sx, sy| x >= sx && y >= sy && x < sx + @cw && y < sy + @ch }
      return strict ? nil : [x, y] if hit.nil?
      [x - hit[0], y - hit[1]]
    end

    # Takes the place its transform now gives it in the container that laid
    # it out (screen_slot), whose other children do not depend on it.
    def settle
      place, scope, cw, ch, x, y = @slot
      measure
      at = Renpy.screen_group_place(place, self, scope)
      nx = Renpy.screen_place(at, scope, "x", @w, cw)
      ny = Renpy.screen_place(at, scope, "y", @h, ch)
      @x += nx - x
      @y += ny - y
      @slot = [place, scope, cw, ch, nx, ny]
    end
  end

  class ATL
    # Whether an `on` it runs at the top has a handler for event name.
    def handles?(name)
      @instrs.any? { |i| i[0] == :on && !ATL.handler_for(i[1], name).nil? }
    end

    def img_size
      @img
    end

    # The value of one of Stage::NUMBERS.
    def number(name)
      @state[name]
    end

    # The child is now w x h: a fraction it is anchored by stays the same.
    def resize(w, h)
      scale_anchors(w, h)
      @img = [w, h]
      @child_box = @img
    end
  end

  # Placement a container can apply itself, from its own size.
  SCREEN_PLACES = %w[xpos xanchor ypos yanchor].freeze

  # `at` (and an `at transform:` block) on a displayable. Positions its
  # transforms only ever set at once become the node's own properties, which
  # its container resolves; what is left goes to node.tfs, innermost first,
  # as [key, label, instructions].
  def self.screen_at(node, scope, ctx, id = node.object_id)
    src = node.props["at"]
    block = node.props["at transform"]
    return node if src.nil? && block.nil?
    props = {}
    node.props.each { |k, v| props[k] = v unless k == "at" || k == "at transform" }
    list = src.nil? ? [] : screen_transforms(src, scope, ctx)
    list.push(["transform", ATL.expand(block, ctx[:transforms] || {})]) unless block.nil?
    count = ctx[:tf_count] ||= {}
    n = count[id] = (count[id] || 0) + 1
    tfs = []
    list.each_with_index do |t, i|
      # A position set by an inner transform must not hide behind an outer
      # one's, so only transforms with no player inside them are taken.
      rest = tfs.empty? ? screen_hoist(t[1], props) : t[1]
      tfs.push(["#{id}:#{n}:#{i}", t[0], rest]) unless rest.empty?
    end
    out = ScreenNode.new(node.kind, node.arg, props, node.children, node.line_no, node.prefix)
    out.tfs = tfs unless tfs.empty? || ctx[:transforms].nil?
    out
  end

  # The transforms of an `at` value as [[label, instructions], ...].
  def self.screen_transforms(src, scope, ctx)
    s = src.strip
    s = s[1...-1] if screen_wrapped?(s)
    out = []
    transform_names(s).each { |name| screen_transform(name, scope, ctx, out) unless name.empty? }
    out
  end

  # Whether one pair of brackets holds all of s: a list, or a tuple.
  def self.screen_wrapped?(s)
    return false unless s.start_with?("[", "(")
    depth = 0
    k = 0
    while k < s.size
      depth += 1 if "([{".include?(s[k])
      depth -= 1 if ")]}".include?(s[k])
      break if depth.zero?
      k += 1
    end
    k == s.size - 1
  end

  def self.screen_transform(name, scope, ctx, out)
    transforms = ctx[:transforms] || {}
    head, args = transform_call(name)
    if transforms.key?(head)
      pos, kw = screen_arg_values(args, scope)
      out.push([name, ATL.expand(ATL.bind(transforms[head], pos, kw, head), transforms)])
    elsif TRANSFORMS.key?(name)
      out.push([name, ATL.expand([[:inherit, name]], transforms)])
    else
      # A transform's name inside an expression (`a if x else b`) stands for
      # itself: the script layer keeps ATL transforms out of the store.
      names = {}
      name.split(/[^\w]+/).each { |w| names[w] = w if transforms.key?(w) || (TRANSFORMS.key?(w) && !scope.key?(w)) }
      text = name.start_with?("Position(") ? "Transform#{name[8..]}" : name
      v = Expr.value(text, names.empty? ? scope : ScreenScope.new(names, scope, ctx[:store]))
      screen_transform_value(v, name, scope, ctx, out)
    end
  end

  def self.screen_transform_value(v, label, scope, ctx, out)
    if v.is_a?(Array)
      v.each { |x| screen_transform_value(x, label, scope, ctx, out) }
    elsif v.is_a?(PyNative) && v.kind == :disp && v.data[:type] == "Transform" && v.data[:child].nil?
      out.push([label, ATL.object_instrs(v.data[:props], label)])
    elsif v.is_a?(String) && ((ctx[:transforms] || {}).key?(v) || TRANSFORMS.key?(v))
      screen_transform(v, scope, ctx, out)
    else
      screen_note(ctx, "at #{label}: unknown transform; not applied")
    end
  end

  # Moves the positions instrs set before anything takes time, and nowhere
  # else, into props. The instructions left; [] when they do nothing.
  def self.screen_hoist(instrs, props)
    lead = instrs.take_while { |i| i[0] == :set }
    used = {}
    screen_count_props(instrs, used)
    # These read or work out the position themselves.
    unless used[:function] || (ATL::POLAR + %w[transform_anchor perspective point_to]).any? { |p| used.key?(p) }
      first = {}
      screen_count_props(lead, first)
      take = SCREEN_PLACES.select { |p| used[p] == first[p] && used.key?(p) }
      lead = lead.map do |ins|
        ins[1].each { |p, v| props[p] = v.to_s if take.include?(p) && v.is_a?(Numeric) }
        [:set, ins[1].reject { |p, v| take.include?(p) && v.is_a?(Numeric) }]
      end
      instrs = lead + instrs[lead.size..]
    end
    instrs.all? { |i| i[0] == :set && i[1].empty? } ? [] : instrs
  end

  def self.screen_count_props(instrs, out)
    instrs.each do |ins|
      case ins[0]
      when :set then ins[1].each { |p, _| out[p] = (out[p] || 0) + 1 }
      when :interp then ins[3].each { |p, _| out[p] = (out[p] || 0) + 1 }
      when :function then out[:function] = true
      else
        ATL.map_bodies(ins) do |b|
          screen_count_props(b, out)
          b
        end
      end
    end
  end

  # box, whose own place is given, drawn through tfs: a box as big as the
  # outermost makes it, placed by what they set.
  def self.screen_group_box(box, place, tfs, scope, ctx, aw, ah)
    first = place
    g = nil
    tfs.each do |key, label, instrs|
      rec = screen_player(ctx, key, label, instrs, aw, ah, box.w, box.h)
      inner = screen_shown_child(rec, key, label, scope, ctx, aw, ah)
      unless inner.nil?
        box = inner
        rec[:player].resize(box.w, box.h) if rec[:player].img_size != [box.w, box.h]
        place = box.place || {}
      end
      g = ScreenGroup.new(rec, box.w, box.h)
      box.items.each do |it|
        t = it.tf.nil? ? nil : it.tf.top
        if t.nil?
          it.tf = g
        elsif !t.equal?(g)
          t.parent = g
        end
      end
      place = screen_group_place(place, g, scope)
      box = ScreenBox.new(g.w, g.h, box.items)
    end
    box.place = place
    # One transform alone can be placed again without its container.
    g.slot = [first, scope] if tfs.size == 1
    box
  end

  # The box of the displayable or the `contains` blocks a step of rec's
  # player put in its child's place; nil while the child is its own.
  def self.screen_shown_child(rec, key, label, scope, ctx, aw, ah)
    pl = rec[:player]
    return nil if pl.children.zero?
    if rec[:shown] != pl.children
      rec[:shown] = pl.children
      rec[:bodies] = pl.take_contains
    end
    return screen_child_box(pl.child, scope, ctx, aw, ah) if rec[:bodies].nil?
    # Each is a transform of its own in a box as big as the room there is.
    items = []
    rec[:bodies].each_with_index do |body, i|
      own = "#{key}:#{pl.children}:#{i}"
      box = screen_group_box(ScreenBox.new(0, 0, []), {}, [[own, "#{label} contains #{i + 1}", body]], scope, ctx, aw, ah)
      screen_note(ctx, "at #{label}: contains block #{i + 1}: no displayable to draw") if box.items.empty?
      x = screen_place(box.place, scope, "x", box.w, aw)
      y = screen_place(box.place, scope, "y", box.h, ah)
      screen_slot(box, aw, ah, x, y)
      screen_shift(box, x, y, items)
    end
    ScreenBox.new(aw, ah, items)
  end

  # What a step's displayable is as a screen's child: a call, a colour or an
  # image's name.
  def self.screen_child_box(src, scope, ctx, aw, ah)
    return ScreenBox.new(0, 0, []) unless src.is_a?(String)
    d = PyLib.displayable_of(src.match?(/\A[A-Za-z_][\w.]*\(/) ? src : Expr.repr(src), scope)
    return PyLib.displayable_box(d, scope, {}, aw, ah) unless d.nil?
    w, h = ctx[:image].call(src) || [0, 0]
    ScreenBox.new(w, h, [ScreenItem.new(:image, 0, 0, w, h, src, nil, scope, {}, nil)])
  end

  # The GLTFModel an item shows, as its data; nil for any other item.
  def self.screen_model(it)
    d = it.kind == :cdd ? it.extra[:cdd] : nil
    d.is_a?(PyNative) && d.kind == :disp && d.data[:type] == "GLTFModel" ? d.data : nil
  end

  # The record of the transform key stands for, made or brought up to date.
  # What a transform is told with changed arguments starts it over.
  def self.screen_player(ctx, key, label, instrs, aw, ah, w, h)
    recs = ctx[:tfs] ||= {}
    (ctx[:tf_used] ||= {})[key] = true
    rec = recs[key]
    if rec.nil? || rec[:instrs] != instrs
      pl = ATL.new(instrs, "screen #{label}", aw, ah, w, h, "topleft").advance(0.0)
      rec = recs[key] = { player: pl, instrs: instrs, state: nil }
    elsif rec[:player].children.zero? && rec[:player].img_size != [w, h]
      rec[:player].resize(w, h)
    end
    ev = (ctx[:tf_events] ||= {}).delete(key)
    rec[:player].event(ev) unless ev.nil?
    rec
  end

  # place with what g's transform sets over it; offsets add up.
  def self.screen_group_place(place, g, scope)
    out = place.dup
    # As in Ren'Py, a camera's position is its own, not the picture's.
    if g.camera?
      %w[align xalign yalign xcenter ycenter pos anchor area].each { |k| out.delete(k) }
      SCREEN_PLACES.each { |k| out[k] = "0" }
      return out
    end
    pl = g.player.placed(g.cw, g.ch)
    { "x" => g.w, "y" => g.h }.each do |ax, size|
      out["#{ax}pos"] = pl["#{ax}pos"].round.to_s unless pl["#{ax}pos"].nil?
      out["#{ax}anchor"] = ATL.in_box(pl["#{ax}anchor"], size).round.to_s unless pl["#{ax}anchor"].nil?
      off = pl["#{ax}offset"].round
      out["#{ax}offset"] = (screen_int(place["#{ax}offset"], scope) + off).to_s unless off.zero?
    end
    out
  end

  # box is about to be placed at (x, y) of a cw x ch container that keeps its
  # size whatever its children do.
  def self.screen_slot(box, cw, ch, x, y)
    it = box.items[0]
    # Only a transform's own box has a place.
    return if box.place.nil? || it.nil? || it.tf.nil?
    g = it.tf.top
    return if g.slot.nil?
    g.slot = [g.slot[0], g.slot[1], cw, ch, x, y]
  end

  # The item or, for one drawn through transforms, the group that stands for
  # it among the items outside.
  def self.screen_unit(it)
    it.tf.nil? ? it : it.tf.top
  end
end

class RenpyVN
  class ScreenView
    # Everything the view draws with, in order.
    attr_reader :sprites

    # The player records; a view that takes over a screen goes on with them.
    attr_reader :tfs

    def visible=(v)
      (@sprites || []).each { |s| s.visible = v }
    end

    # Whether item it is drawn under the pointer.
    def over?(it)
      return Pointer.over?(local_rect(it)) && !masked_out?(it) if it.tf.nil?
      p = pointer_at(it, true)
      return false if p.nil?
      x, y, w, h = local_rect(it)
      p[0] >= x && p[1] >= y && p[0] < x + w && p[1] < y + h && !masked_out?(it)
    end

    # Whether a `showif` finished the hide it was kept for.
    def showif_over?
      @showifs.any? { |_, st| st[:on] == :leaving && st[:keys].none? { |k| @tfs.key?(k) && @tfs[k][:player].hiding? } }
    end

    # The box item it is seen in on screen, [x, y, w, h].
    def shown_rect(it)
      r = local_rect(it)
      return deep_rect(it, r) if in_depth?(it.tf)
      g = it.tf
      until g.nil?
        r = seen_rect(g, r)
        g = g.parent
      end
      r
    end

    # A frame of the transforms: a view nothing moves in is left as drawn.
    def step_transforms
      return if @groups.nil? || @groups.empty?
      again = false
      moved = false
      @groups.each do |g|
        pl = g.player
        clock = Renpy::Shader.clocked?(pl.shader) || g.models.any? { |u, _| Renpy::Model.ticking?(Renpy.screen_model(u)) }
        pl.advance(Renpy::ATL::FRAME) unless pl.done?
        next if pl.done? && !clock && g.seen == true
        # Another child has another size.
        again = true if !pl.children.zero? && pl.children != g.rec[:shown]
        spot = g.spot
        if spot != g.rec[:spot]
          g.rec[:spot] = spot
          if g.slot.nil? || g.slot.size < 3
            again = true
          else
            g.settle
            redo_parent(g)
            moved = true
          end
        end
        look = g.look
        if clock || look != g.rec[:look]
          g.rec[:look] = look
          g.pic_key = nil if clock
          redo_parent(g)
          moved = true
        end
        g.seen = pl.done?
      end
      return refresh(@store) if again
      return unless moved
      # Sprites are drawn in the order they were made: one more or less
      # needs them all again.
      mark_outer
      return draw if @group_sprites.any? { |_, g, plan| sprite_plan(g) != plan }
      @group_sprites.each { |sprs, g, _| place_group(sprs, g) }
    end

    # Tells the transforms the screen goes away; true when one has something
    # to play first (step_leaving).
    def leave
      return false if @tfs.nil?
      busy = false
      @tfs.each_value { |rec| busy = true if rec[:player].event("hide") }
      busy
    end

    # A frame of a screen on its way out; true once it is done.
    def step_leaving
      step_transforms
      @tfs.values.none? { |rec| rec[:player].hiding? }
    end

    private

    def local_rect(it)
      it.clip.nil? ? [it.x, it.y, it.w, it.h] : it.clip
    end

    # The part of g's parent the rect r of its child is seen in.
    def seen_rect(g, r)
      a, b, c, d, e, f = g.map
      ox, oy = g.picture_at
      crop = g.player.crop_box
      unless crop.nil?
        r = Renpy.screen_clip(r, crop)
        ox += crop[0]
        oy += crop[1]
      end
      xs = []
      ys = []
      [[r[0], r[1]], [r[0] + r[2], r[1]], [r[0], r[1] + r[3]], [r[0] + r[2], r[1] + r[3]]].each do |x, y|
        xs.push((a * (x - ox) + b * (y - oy) + c).round)
        ys.push((d * (x - ox) + e * (y - oy) + f).round)
      end
      out = [xs.min, ys.min, xs.max - xs.min, ys.max - ys.min]
      g.clip.nil? ? out : Renpy.screen_clip(out, g.clip)
    end

    # The pointer in the coordinates item it is laid out in; nil where strict
    # and what holds it is not drawn there.
    def pointer_at(it, strict = false)
      p = [Pointer.x, Pointer.y]
      return p if it.tf.nil?
      return deep_pointer(it.tf, p, strict) if in_depth?(it.tf)
      chain = []
      g = it.tf
      until g.nil?
        chain.push(g)
        g = g.parent
      end
      chain.reverse.each do |h|
        q = h.into(p[0], p[1], strict)
        return strict ? nil : p if q.nil?
        p = q
      end
      p
    end

    # What of item it lies right in g (nil: the screen): it, or a group.
    def inside(it, g)
      return it if it.tf.nil? || it.tf.equal?(g)
      t = it.tf
      t = t.parent until t.parent.nil? || t.parent.equal?(g)
      t
    end

    # After a layout: the groups, inner ones first, and what lies right in
    # each and in the screen, in the order it is drawn.
    def index_groups(ctx)
      used = ctx[:tf_used] || {}
      @tfs.delete_if { |k, _| !used.key?(k) }
      @units = []
      @groups = []
      return if @tfs.empty?
      known = {}
      @items.each_with_index do |it, i|
        unit = [it, i]
        g = it.tf
        until g.nil?
          g.units.push(unit)
          break if known.key?(g.object_id)
          known[g.object_id] = true
          @groups.push(g)
          unit = [g, nil]
          g = g.parent
        end
        @units.push(unit) if g.nil?
      end
      # A parent is found after the first child in it: deepest first.
      depth = lambda do |g|
        n = 0
        n += 1 until (g = g.parent).nil?
        n
      end
      @groups = @groups.each_with_index.sort_by { |g, i| [-depth.call(g), i] }.map { |g, _| g }
      @groups.each { |g| g.rec[:spot] = g.spot }
    end

    # A changed picture is drawn into every one around it.
    def mark_outer
      @groups.each { |g| redo_parent(g) if g.stale }
    end

    # g looks different, and so does the picture it is drawn into.
    def redo_parent(g)
      g.parent.stale = true unless g.parent.nil? || (g.apart? && !g.parent.flat?)
    end

    # `hover`, `idle`, `insensitive` and their selected_ kinds, to the
    # transforms around and inside each button whose state changed.
    def tell_buttons(lit)
      return if @groups.nil? || @groups.empty?
      states = {}
      @items.each_with_index do |it, i|
        next unless it.kind == :button || it.kind == :imagebutton
        st = if live?(it) then i == lit ? "hover" : "idle"
             else "insensitive"
             end
        st = "selected_#{st}" if checked?(it)
        near = []
        last = container?(it) ? i + it.extra[:kids] : i
        (i..last).each do |k|
          g = @items[k].tf
          # Up to the button's own group for a child, all the way for itself.
          until g.nil? || (k > i && g.equal?(it.tf))
            near.push(g)
            g = g.parent
          end
        end
        near.each { |g| states[g.object_id] = [g, st] if states[g.object_id].nil? || i == lit }
      end
      states.each_value do |g, st|
        old = g.rec[:state]
        next if old == st
        g.rec[:state] = st
        # A first state only starts what `show` did not.
        g.player.event(st) unless old.nil? && !st.end_with?("hover") && g.player.handles?("show")
      end
    end

    def drop_sprites
      drop_groups
      (@sprites || []).each do |s|
        s.bitmap.dispose unless s.bitmap.nil? || s.bitmap.disposed?
        s.dispose
      end
      @sprites = []
      @group_sprites = []
      @deep_shown = {}
      @sprite = nil
    end

    def drop_groups
      (@drawn_groups || []).each do |g|
        g.pic.dispose unless g.pic.nil? || g.pic.equal?(g.base)
        g.base.dispose unless g.base.nil?
        g.pic = nil
        g.base = nil
        drop_parts(g)
        g.stale = true
      end
      @drawn_groups = []
    end

    # The view's sprites: the items outside any group on one bitmap for each
    # run of them, and a sprite for each group, which then moves alone.
    def draw_units(lit)
      @lit = lit
      @drawn_groups = @groups
      run = []
      (@units + [nil]).each do |u|
        if !u.nil? && !u[1].nil?
          run.push(u)
          next
        end
        draw_run(run) unless run.empty?
        run = []
        next if u.nil?
        plan = sprite_plan(u[0])
        sprs = plan.map do
          spr = RGSS::Sprite.new
          spr.z = @z
          @sprites.push(spr)
          spr
        end
        @group_sprites.push([sprs, u[0], plan])
        place_group(sprs, u[0])
      end
      @groups.each { |g| g.rec[:look] = g.look }
      @sprite = @sprites[0]
    end

    def draw_run(run)
      box = Renpy.screen_clip(around(run.map { |it, _| local_rect(it) }),
                              [0, 0, RGSS::Graphics.width, RGSS::Graphics.height])
      return if box[2] <= 0 || box[3] <= 0
      spr = RGSS::Sprite.new
      spr.x = box[0]
      spr.y = box[1]
      spr.z = @z
      @sprites.push(spr)
      spr.bitmap = RGSS::Bitmap.new(box[2], box[3])
      run.each { |it, i| draw_shown(spr.bitmap, it, it.x - box[0], it.y - box[1], lit?(i)) }
    end

    def lit?(i)
      i == @lit || i == @bar_hover
    end

    # The box around the rects that have an area.
    def around(rects)
      rects = rects.select { |r| r[2] > 0 && r[3] > 0 }
      return [0, 0, 0, 0] if rects.empty?
      x = rects.map { |r| r[0] }.min
      y = rects.map { |r| r[1] }.min
      [x, y, rects.map { |r| r[0] + r[2] }.max - x, rects.map { |r| r[1] + r[3] }.max - y]
    end

    # As PlayScene#blend_sprite.
    def blend_sprite(spr, pl)
      spr.blend_type = pl.blend_type
      near = pl.nearest
      spr._nearest = near.nil? ? Renpy::Expr.truthy?(@store["config.nearest_neighbor"]) : near
    end

    # A group's picture on its sprite, which does the scaling and turning; a
    # clipped one is drawn cut to its viewport instead.
    def place_group(sprs, g)
      return place_deep(sprs, g) if g.deep?
      spr = sprs[0]
      pic = group_picture(g)
      own = spr.bitmap
      own = nil if own.equal?(g.pic) || own.equal?(g.base) || (!own.nil? && own.disposed?)
      if pic.nil?
        spr.bitmap = nil
        own.dispose unless own.nil?
        return
      end
      pl = g.player
      unless g.clip.nil?
        x, y, w, h = Renpy.screen_clip(g.clip, [0, 0, RGSS::Graphics.width, RGSS::Graphics.height])
        cut = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
        put_group(cut, g, x, y) if w > 0 && h > 0
        spr.bitmap = cut
        own.dispose unless own.nil?
        spr.x = x
        spr.y = y
        blend_sprite(spr, pl)
        return
      end
      # The backend turns and scales a sprite about its picture's middle.
      a, b, c, d, e, f = g.map
      hw = pic.width / 2.0
      hh = pic.height / 2.0
      spr.bitmap = pic unless spr.bitmap.equal?(pic)
      _, _, opacity, _, turned = pl.sprite
      unless turned.nil?
        spr.ox = pic.width / 2
        spr.oy = pic.height / 2
        spr.angle = -turned
      end
      spr.x = (a * hw + b * hh + c - hw).round
      spr.y = (d * hw + e * hh + f - hh).round
      spr.zoom_x = pl.zoom_x
      spr.zoom_y = pl.zoom_y
      spr.mirror = pl.mirror?
      spr.opacity = opacity
      blend_sprite(spr, pl)
    end

    # g's child drawn, then its effects over it in Ren'Py's order: blur, tile
    # and pan, crop, shader, matrixcolor. nil when there is nothing to draw.
    def group_picture(g)
      if g.stale || g.base.nil?
        g.pic.dispose unless g.pic.nil? || g.pic.equal?(g.base)
        g.base.dispose unless g.base.nil?
        g.pic = nil
        g.base = draw_child(g)
        g.stale = false
        g.pic_key = nil
      end
      return nil if g.base.nil?
      pl = g.player
      # Out of the plane the crop is not the picture's (ScreenGroup#cut), and
      # what the colours change is drawn with them (draw_batch).
      crop = g.staged? ? nil : pl.crop_box
      return nil if !crop.nil? && (crop[2] < 1 || crop[3] < 1)
      shader = Renpy::Shader.effect(pl.shader, pl.uniforms)
      key = [crop, pl.layout, g.staged? ? nil : pl.matrix, pl.blur, shader]
      return g.pic if !g.pic.nil? && key == g.pic_key
      g.pic.dispose unless g.pic.nil? || g.pic.equal?(g.base)
      g.pic_key = key
      g.pic = effects(g, crop, shader)
    end

    def effects(g, crop, shader)
      pl = g.player
      pic = g.base
      if pl.blur > 0
        pic = through(g, pic, pic.width, pic.height) { |to, from| to._blur_blt(from, pl.blur) }
      end
      lay = pl.layout
      unless lay.nil?
        pic = through(g, pic, lay[0], lay[1]) do |to, from|
          all = RGSS::Rect.new(0, 0, from.width, from.height)
          lay[2].each { |x, y| to.blt(x, y, from, all) }
        end
      end
      unless crop.nil?
        pic = through(g, pic, crop[2], crop[3]) do |to, from|
          to.blt(0, 0, from, RGSS::Rect.new(crop[0], crop[1], crop[2], crop[3]))
        end
      end
      painter = Renpy::PyLib.painter
      if !shader.nil? && painter.nil?
        note("shader: needs a running game; not drawn")
      elsif !shader.nil?
        pic = through(g, pic, pic.width, pic.height) do |to, from|
          to.blt(0, 0, from, RGSS::Rect.new(0, 0, from.width, from.height)) unless painter.shade(to, from, shader)
        end
      end
      m = g.staged? ? nil : pl.matrix
      return pic if m.nil?
      through(g, pic, pic.width, pic.height) { |to, from| to._matrix_blt(from, *m) }
    end

    # A new w x h bitmap the block draws from onto; from goes unless it is
    # g's child, which is kept.
    def through(g, from, w, h)
      to = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
      yield to, from
      from.dispose unless from.equal?(g.base)
      to
    end

    # What lies in g on a bitmap of its own; g.origin is its corner.
    def draw_child(g)
      whole = [0, 0, g.cw, g.ch]
      box = if g.boxed? then whole
            else around([whole] + g.units.map { |u, _| u.is_a?(Renpy::ScreenGroup) ? group_rect(u) : local_rect(u) })
            end
      g.origin = [box[0], box[1]]
      units_picture(g.units, box)
    end

    def units_picture(units, box)
      return nil if box[2] < 1 || box[3] < 1
      b = RGSS::Bitmap.new(box[2], box[3])
      units.each do |u, i|
        if i.nil?
          put_group(b, u, box[0], box[1])
        else
          draw_shown(b, u, u.x - box[0], u.y - box[1], lit?(i))
        end
      end
      b
    end

    def group_rect(g)
      return deep_box(plates_of(g), RGSS::Graphics.width, RGSS::Graphics.height) if g.deep?
      pic = group_picture(g)
      return [0, 0, 0, 0] if pic.nil?
      r = g.cover(pic.width, pic.height)
      g.clip.nil? ? r : Renpy.screen_clip(r, g.clip)
    end

    # g on dst, whose corner is at (ox, oy) of what g lies in.
    def put_group(dst, g, ox, oy)
      blend = g.player.blend_type
      return draw_plates(dst, plates_of(g), ox, oy, true) if g.deep?
      pic = group_picture(g)
      return if pic.nil?
      alpha = g.player.sprite[2]
      m = g.back
      return if alpha <= 0 || m.nil?
      a, b, c, d, e, f = g.map
      still = (a - 1.0).abs < 0.001 && (e - 1.0).abs < 0.001 && b.abs < 0.001 && d.abs < 0.001
      room = [ox, oy, dst.width, dst.height]
      room = Renpy.screen_clip(room, g.clip) unless g.clip.nil?
      seen = still ? [c.round, f.round, pic.width, pic.height] : g.cover(pic.width, pic.height)
      x, y, w, h = Renpy.screen_clip(seen, room)
      return if w <= 0 || h <= 0
      if still
        part = RGSS::Rect.new(x - seen[0], y - seen[1], w, h)
        return dst.blt(x - ox, y - oy, pic, part, alpha) if blend == 0
        tmp = RGSS::Bitmap.new(w, h)
        tmp.blt(0, 0, pic, part)
        dst._blend_blt(x - ox, y - oy, tmp, alpha, blend)
        tmp.dispose
        return
      end
      tmp = RGSS::Bitmap.new(w, h)
      tmp._warp_blt(pic, 0, 0, pic.width, pic.height,
                    m[0], m[1], m[0] * x + m[1] * y + m[2], m[3], m[4], m[3] * x + m[4] * y + m[5],
                    0.0, 0.0, 1.0, 0.5, 2.0)
      dst._blend_blt(x - ox, y - oy, tmp, alpha, blend) if blend != 0
      dst.blt(x - ox, y - oy, tmp, RGSS::Rect.new(0, 0, w, h), alpha) if blend == 0
      tmp.dispose
    end
  end

  # Groups one flat picture cannot show (ScreenGroup#deep?), drawn as plates:
  # flat pictures and models, each with its own way onto the screen. A plate
  # is { pic:, at: [x, y] in the coordinates m takes, m:, place: (the factors of m
  # Model.place takes, nil outside a camera), cuts: [[matrix, rect], ...], colors:,
  # alpha:, blend:, near:, cull:, depth: the group whose gl_depth it is in,
  # model:, lens: }.
  class ScreenView
    private

    # What all of a group's plates inherit from around it.
    PLATE = { m: Renpy::Stage::IDENTITY, place: nil, cuts: [], colors: [], alpha: 1.0, mode: nil,
              over: 1.0, near: nil, cull: nil, depth: nil, lens: nil }.freeze

    # The plates of g in the coordinates of what g lies in, in the order
    # they are drawn.
    def plates_of(g, up = PLATE)
      pl = g.player
      alpha = up[:alpha] * pl.sprite[2] / 255.0
      return [] if alpha <= 0
      st = Renpy::Stage
      at = up.dup
      at[:alpha] = alpha
      at[:mode] = pl.blend_mode || up[:mode]
      at[:over] = up[:over] * (1.0 - pl.additive)
      at[:near] = pl.nearest unless pl.nearest.nil?
      at[:cull] = pl.space("gl_cull_face") || up[:cull]
      at[:depth] = up[:depth] || (pl.space("gl_depth") ? g : nil)
      at[:lens] = g.lens(@store) if g.camera?
      deep = g.deep?
      cut = deep ? g.cut : nil
      own = [[st::IDENTITY, g.clip], [st::IDENTITY, cut.nil? || cut[0] ? nil : cut[1]]].reject { |c| c[1].nil? }
      m, camera = g.stand(up[:lens], @store)
      at[:cuts] = (up[:cuts] + own).map { |c, r| [st.mul(c, m), r] }
      at[:cuts].push([st::IDENTITY, cut[1]]) if !cut.nil? && cut[0]
      at[:m] = st.mul(up[:m], m)
      at[:place] = plate_place(up, m, camera, at[:lens])
      at[:colors] = up[:colors] + [pl.matrix] if deep && !pl.matrix.nil?
      return whole_plate(g, at, deep) if !deep || g.flat?
      parts_of(g).flat_map do |u, pic, corner|
        next plate(at, pic, corner) unless pic.nil?
        next plates_of(u, at) if u.is_a?(Renpy::ScreenGroup)
        model_plate(at, u)
      end
    end

    def plate_place(up, m, camera, lens)
      st = Renpy::Stage
      return up[:place].nil? ? nil : up[:place].merge({ model: st.mul(up[:place][:model], m) }) if camera.nil?
      proj = st.mul(up[:m], camera[0])
      # Model.place's z is the eye's own.
      Renpy::Model.place(st::IDENTITY, camera[1], proj[0, 8] + [0.0, 0.0, 1.0, 0.0] + proj[12, 4], lens)
    end

    def plate(at, pic, corner, more = {})
      blend = Renpy::ATL.blend_type(at[:mode], 1.0 - at[:over])
      [at.merge({ pic: pic, at: corner, blend: blend }).merge(more)]
    end

    # g's picture with its effects, a crop and colours in it unless deep.
    def whole_plate(g, at, deep)
      pic = group_picture(g)
      return [] if pic.nil?
      crop = deep ? nil : g.player.crop_box
      x, y = g.picture_at
      plate(at, pic, crop.nil? ? [x, y] : [x + crop[0], y + crop[1]])
    end

    # A model fills the depth it is drawn in, so without a camera Ren'Py
    # shows but the sliver of it that lies in the plane.
    def model_plate(at, it)
      if at[:lens].nil?
        note("GLTFModel without perspective around it: not drawn")
        return []
      end
      st = Renpy::Stage
      to = st.offset(it.x, it.y, 0)
      d = Renpy.screen_model(it)
      place = at[:place].merge({ model: st.mul(at[:place][:model], to) })
      plate(at, nil, [0, 0], { model: d, m: st.mul(at[:m], to), place: place, time: Renpy::Model.ticking?(d) ? Renpy::Shader.time : nil })
    end

    # What lies in g as [thing, picture, its corner]: runs of what is flat on
    # one picture, the rest as it is with no picture.
    def parts_of(g)
      return g.parts unless g.stale || g.parts.nil?
      drop_parts(g)
      out = []
      run = []
      (g.units + [nil]).each do |u|
        alone = !u.nil? && (u[1].nil? ? u[0].apart? : !Renpy.screen_model(u[0]).nil?)
        next run.push(u) unless u.nil? || alone
        unless run.empty?
          box = around(run.map { |x, _| x.is_a?(Renpy::ScreenGroup) ? group_rect(x) : local_rect(x) })
          pic = units_picture(run, box)
          out.push([nil, pic, box[0, 2]]) unless pic.nil?
          run = []
        end
        out.push([u[0], nil, nil]) if alone
      end
      g.stale = false
      g.parts = out
    end

    def drop_parts(g)
      (g.parts || []).each { |_, pic, _| pic.dispose unless pic.nil? }
      g.parts = nil
    end

    # What each sprite of a group outside any other shows, as [how it blends,
    # whether by the nearest pixel]: one for the plates that cover, one for
    # each that does not.
    def sprite_plan(g)
      return [nil] unless g.deep?
      (@deep_runs ||= {})[g.object_id] = runs = []
      plates_of(g).each do |p|
        last = runs.last
        if p[:blend] == 0 && !last.nil? && last[0] == 0
          last[2].push(p)
        else
          runs.push([p[:blend], p[:blend] == 0 ? nil : p[:near], [p]])
        end
      end
      runs.push([0, nil, []]) if runs.empty?
      runs.map { |r| r[0, 2] }
    end

    def place_deep(sprs, g)
      runs = (@deep_runs || {}).delete(g.object_id)
      if runs.nil?
        sprite_plan(g)
        runs = @deep_runs.delete(g.object_id)
      end
      @deep_shown ||= {}
      sprs.each_with_index do |spr, i|
        _, _, list = runs[i]
        old = @deep_shown[spr.object_id]
        # The list holds the pictures, so a new one is never taken for an old.
        next if !old.nil? && old == list
        @deep_shown[spr.object_id] = list
        x, y, w, h = deep_box(list, RGSS::Graphics.width, RGSS::Graphics.height, 0)
        b = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
        draw_plates(b, list, x, y) if w > 0 && h > 0
        spr.bitmap.dispose unless spr.bitmap.nil?
        spr.bitmap = b
        spr.x = x
        spr.y = y
        spr.blend_type = runs[i][0]
      end
    end

    # The box plates cover, within a screen and `rim` of them on each side.
    def deep_box(list, sw, sh, rim = 1)
      room = [-sw * rim, -sh * rim, sw * (2 * rim + 1), sh * (2 * rim + 1)]
      around(list.map { |p| Renpy.screen_clip(plate_box(p, room), room) })
    end

    def plate_box(p, room)
      pts = if p[:model].nil?
              plate_outline(p).map { |u, v| seen_point(p[:m], u, v, 0.0) }
            else
              box = Renpy::Model.box(p[:model])
              return [0, 0, 0, 0] if box.nil?
              Renpy::Model.corners(box).map { |c| seen_point(p[:m], *c) }
            end
      return [0, 0, 0, 0] if pts.size < 3
      return room if pts.any? { |q| q[2] < 1.0e-4 }
      xs = pts.map { |q| q[0] / q[2] }
      ys = pts.map { |q| q[1] / q[2] }
      # Rounding dust must not add a row (ScreenGroup#cover).
      x0, x1 = xs.minmax
      y0, y1 = ys.minmax
      x0 = (x0 + 0.001).floor
      y0 = (y0 + 0.001).floor
      box = [x0, y0, (x1 - 0.001).ceil - x0, (y1 - 0.001).ceil - y0]
      p[:model].nil? ? box : flat_cuts(p, box)
    end

    def seen_point(m, u, v, z)
      [0, 4, 12].map { |r| m[r] * u + m[r + 1] * v + m[r + 2] * z + m[r + 3] }
    end

    # A model is cut to the box of each cut on the screen.
    def flat_cuts(p, box)
      p[:cuts].each do |c, r|
        back = Renpy::Stage.inverse(Renpy::Stage.plane(c, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]))
        next if back.nil?
        pts = [[r[0], r[1]], [r[0] + r[2], r[1]], [r[0], r[1] + r[3]], [r[0] + r[2], r[1] + r[3]]].map do |x, y|
          u, v, k = Renpy::Stage.point(back, x, y)
          seen_point(p[:m], u / k, v / k, 0.0)
        end
        next if pts.any? { |q| q[2] < 1.0e-4 }
        xs = pts.map { |q| (q[0] / q[2]).round }
        ys = pts.map { |q| (q[1] / q[2]).round }
        box = Renpy.screen_clip(box, [xs.min, ys.min, xs.max - xs.min, ys.max - ys.min])
      end
      box
    end

    # What of a flat plate is seen, as an outline in the coordinates m takes:
    # inside its cuts and from -1 to 1 in depth. Without `perspective` that
    # leaves but the line where a turned picture crosses the plane.
    def plate_outline(p)
      x, y = p[:at]
      w = p[:pic].width
      h = p[:pic].height
      pts = [[x, y], [x + w, y], [x + w, y + h], [x, y + h]].map { |q| q.map(&:to_f) }
      p[:cuts].each do |c, r|
        [[0, 1.0, r[0]], [0, -1.0, r[0] + r[2]], [4, 1.0, r[1]], [4, -1.0, r[1] + r[3]]].each do |row, sign, edge|
          pts = Renpy::Stage.clip(pts) { |u, v| sign * (row_at(c, row, u, v) - edge * row_at(c, 12, u, v)) }
        end
      end
      m = p[:m]
      [1.0, -1.0].each { |s| pts = Renpy::Stage.clip(pts) { |u, v| row_at(m, 12, u, v) + s * row_at(m, 8, u, v) } }
      pts = Renpy::Stage.clip(pts) { |u, v| row_at(m, 12, u, v) - 1.0e-4 }
      Renpy::Stage.culled?(p[:cull], Renpy::Stage.plane(m, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0])) ? [] : pts
    end

    def row_at(m, r, u, v)
      m[r] * u + m[r + 1] * v + m[r + 3]
    end

    # The plates on dst, whose corner is at (ox, oy): those of one gl_depth
    # together, any other alone. blended: by their own blending, which is
    # otherwise the sprite's.
    def draw_plates(dst, list, ox, oy, blended = false)
      batch = []
      (list + [nil]).each do |p|
        next batch.push(p) if !p.nil? && !batch.empty? && !p[:depth].nil? && p[:depth].equal?(batch[0][:depth])
        draw_batch(dst, batch, ox, oy, blended ? batch[0][:blend] : 0) unless batch.empty?
        batch = [p]
      end
    end

    def draw_batch(dst, batch, ox, oy, blend = 0)
      room = [ox, oy, dst.width, dst.height]
      x, y, w, h = around(batch.map { |p| Renpy.screen_clip(plate_box(p, room), room) })
      return if w <= 0 || h <= 0
      first = batch[0]
      return blt_plate(dst, first, x, y, w, h, ox, oy) if batch.size == 1 && blend == 0 && still?(first)
      # Colours and opacity go over the result where all share them.
      same = batch.all? { |p| p[:alpha] == first[:alpha] && p[:colors] == first[:colors] }
      tmp = RGSS::Bitmap.new(w, h)
      if batch.size == 1 && !first[:model].nil?
        Renpy::PyLib.painter.model_onto(tmp, first[:model], first[:place], [[], {}], x, y)
      elsif batch.any? { |p| !p[:model].nil? && !Renpy::Model.plain?(p[:model][:shaders]) }
        draw_shaded(tmp, batch, x, y, same)
      else
        mesh_plates(tmp, batch, x, y, same)
      end
      out = same ? colored(tmp, first[:colors]) : tmp
      alpha = same ? (first[:alpha] * 255).round : 255
      if blend == 0
        dst.blt(x - ox, y - oy, out, RGSS::Rect.new(0, 0, w, h), alpha)
      else
        dst._blend_blt(x - ox, y - oy, out, alpha, blend)
      end
      out.dispose unless out.equal?(tmp)
      tmp.dispose
    end

    # plates on out, whose corner is the screen's (x, y), with one depth
    # buffer. same: their colours and opacity are left to the caller. keep:
    # out keeps the depths Painter#model_onto gives.
    def mesh_plates(out, plates, x, y, same, keep = false)
      drop = []
      list = plates.flat_map do |p|
        next model_meshes(p, x, y) unless p[:model].nil?
        pic = same ? p[:pic] : colored(p[:pic], p[:colors])
        drop.push(pic) unless pic.equal?(p[:pic])
        [flat_mesh(p, pic, x, y, same ? 1.0 : p[:alpha], keep ? seen_through(p[:place]) : facing(p[:m]))]
      end
      lens = plates[0][:lens]
      near, far = lens.nil? ? [1.0e-4, 1.0e6] : Renpy::Stage.range(lens)
      out._mesh_blt(list, near, far, keep)
      drop.each(&:dispose)
    end

    # As mesh_plates where a model has a shader: that draws on a picture of
    # its own, so each plate does, less what the ones before it hide.
    def draw_shaded(out, plates, x, y, same)
      all = RGSS::Rect.new(0, 0, out.width, out.height)
      before = []
      plates.each do |p|
        own = RGSS::Bitmap.new(out.width, out.height)
        if p[:model].nil?
          mesh_plates(own, [p], x, y, true, true)
        else
          Renpy::PyLib.painter.model_onto(own, p[:model], p[:place], [[], {}], x, y, true)
        end
        own._depth_cut(x, y, [[own, x, y]] + before) unless before.empty?
        seen = same ? own : colored(own, p[:colors])
        out.blt(0, 0, seen, all, same ? 255 : (p[:alpha] * 255).round)
        seen.dispose unless seen.equal?(own)
        before.push([own, x, y])
      end
      before.each { |b| b[0].dispose }
    end

    # Bitmap#_mesh_blt takes the greater z for the nearer.
    def facing(m)
      Renpy::Stage.mul(Renpy::Stage.scale(1, 1, -1), m)
    end

    def model_meshes(p, x, y)
      painter = Renpy::PyLib.painter
      return [] if painter.nil?
      m = Renpy::Stage.mul(Renpy::Stage.offset(-x, -y, 0), facing(p[:m]))
      plain = Renpy::Model.plain?(p[:model][:shaders])
      place = p[:place]
      Renpy::Model.meshes(p[:model], m, Renpy::Stage.mul(place[:view], place[:model]), painter.model_base(p[:model]), plain)
    end

    def seen_through(place)
      Renpy::Stage.mul(place[:proj], Renpy::Stage.mul(place[:view], place[:model]))
    end

    def flat_mesh(p, pic, x, y, alpha, m)
      pts = plate_outline(p)
      pts = [[0.0, 0.0]] * 3 if pts.size < 3
      ax, ay = p[:at]
      list = lambda { |a, n| [a.pack("e*"), 0, 0, 5126, n, pts.size] }
      [pic, [1.0, 1.0, 1.0, alpha], nil, false, 0, Renpy::Stage.mul(Renpy::Stage.offset(-x, -y, 0), m), 2,
       list.call(pts.flat_map { |u, v| [u, v, 0.0] }, 3),
       list.call(pts.flat_map { |u, v| [(u - ax) / pic.width.to_f, (v - ay) / pic.height.to_f] }, 2), nil, nil]
    end

    # Whether a plate is only moved, by whole pixels, and cut to a box.
    def still?(p)
      return false unless p[:model].nil?
      m = p[:m]
      [m[0] - 1.0, m[1], m[4], m[5] - 1.0, m[12], m[13], m[15] - 1.0].all? { |v| v.abs < 1.0e-6 } &&
        p[:cuts].all? { |c, _| c[1].abs < 1.0e-6 && c[4].abs < 1.0e-6 && c[12].abs < 1.0e-6 && c[13].abs < 1.0e-6 }
    end

    def blt_plate(dst, p, x, y, w, h, ox, oy)
      pic = colored(p[:pic], p[:colors])
      left = (p[:m][3] + p[:at][0]).round
      top = (p[:m][7] + p[:at][1]).round
      dst.blt(x - ox, y - oy, pic, RGSS::Rect.new(x - left, y - top, w, h), (p[:alpha] * 255).round)
      pic.dispose unless pic.equal?(p[:pic])
    end

    # A picture through colour matrices, the innermost last; itself for none.
    def colored(pic, colors)
      return pic if colors.empty?
      out = RGSS::Bitmap.new(pic.width, pic.height)
      out._matrix_blt(pic, *colors.inject { |a, b| Renpy::ColorMatrix.mul(a, b) })
      out
    end

    # ---- the pointer there

    def in_depth?(g)
      until g.nil?
        return true if g.staged?
        g = g.parent
      end
      false
    end

    # As pointer_at: the point of g's child seen at p of the screen. Ren'Py
    # maps the pointer as if every picture stood upright; this takes the
    # point that is drawn there.
    def deep_pointer(g, p, strict)
      st = Renpy::Stage
      chain = []
      until g.nil?
        chain.push(g)
        g = g.parent
      end
      m = st::IDENTITY
      lens = nil
      at = p
      chain.reverse.each do |h|
        cut = h.cut
        return nil if strict && !([h.clip] + (cut.nil? || cut[0] ? [] : [cut[1]])).compact.all? { |r| in_rect?(at, r) }
        m = st.mul(m, h.stand(lens, @store)[0])
        lens = h.lens(@store) if h.camera?
        at = seen_at(m, p)
        return strict ? nil : p if at.nil?
        return nil if strict && !cut.nil? && cut[0] && !in_rect?(at, cut[1])
        lay = h.player.layout
        next if lay.nil?
        hit = lay[2].find { |x, y| in_rect?(at, [x, y, h.cw, h.ch]) }
        return strict ? nil : at if hit.nil?
        m = st.mul(m, st.offset(hit[0], hit[1], 0))
        at = [at[0] - hit[0], at[1] - hit[1]]
      end
      return nil if strict && row_at(m, 8, *at).abs > row_at(m, 12, *at)
      at
    end

    def in_rect?(p, r)
      p[0] >= r[0] && p[1] >= r[1] && p[0] < r[0] + r[2] && p[1] < r[1] + r[3]
    end

    # The point of the plane m stands somewhere that is seen at p; nil for
    # one behind the viewer or a plane seen edge on.
    def seen_at(m, p)
      back = Renpy::Stage.inverse(Renpy::Stage.plane(m, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]))
      return nil if back.nil?
      u, v, k = Renpy::Stage.point(back, p[0], p[1])
      k <= 0 ? nil : [u / k, v / k]
    end

    # As shown_rect.
    def deep_rect(it, r)
      m = Renpy::Stage::IDENTITY
      lens = nil
      chain = []
      g = it.tf
      until g.nil?
        chain.push(g)
        g = g.parent
      end
      chain.reverse.each do |h|
        m = Renpy::Stage.mul(m, h.stand(lens, @store)[0])
        lens = h.lens(@store) if h.camera?
      end
      pts = [[r[0], r[1]], [r[0] + r[2], r[1]], [r[0], r[1] + r[3]], [r[0] + r[2], r[1] + r[3]]].map { |u, v| seen_point(m, u, v, 0.0) }
      return [0, 0, 0, 0] if pts.any? { |q| q[2] < 1.0e-4 }
      xs = pts.map { |q| (q[0] / q[2]).round }
      ys = pts.map { |q| (q[1] / q[2]).round }
      [xs.min, ys.min, xs.max - xs.min, ys.max - ys.min]
    end
  end

  class PlayScene
    private

    # The transforms of the screens tick_screens does not run, and the
    # screens still playing their way out.
    def tick_screen_transforms
      @choice_view.step_transforms if !@choice_view.nil? && @choice_view.equal?(@choices_win)
      @ctc_view.step_transforms unless @ctc_view.nil?
      (@overlays || []).each { |v| v.step_transforms }
      return if @screens_leaving.nil? || @screens_leaving.empty?
      @screens_leaving.reject! do |v|
        next false unless v.step_leaving
        v.dispose
        true
      end
    end

    # A screen that is hidden: gone at once, or after its transforms' `on
    # hide`.
    def retire_view(view)
      return view.dispose unless view.leave
      $stderr.puts "[RENPY-SCREEN] #{view.name}: plays its hide"
      (@screens_leaving ||= []).push(view)
    end
  end
end
