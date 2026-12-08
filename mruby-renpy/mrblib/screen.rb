# Ren'Py screen language, a basic subset (renpy.org/doc/html/screens.html):
# `screen name():` blocks parse into a ScreenNode tree (pure, so the CRuby
# harness covers it) and PlayScene draws one as a vertical stack of rows in
# a window, running textbutton actions for `call screen`.
module Renpy
  # kind: :screen :vbox :hbox :frame :window :fixed :text :textbutton :null
  # :add :if :elif :else. arg: the text / button label / image source, or an
  # if condition. props: property name -> source text, `action` included.
  ScreenNode = Struct.new(:kind, :arg, :props, :children, :line_no)

  # A parsed screen; ignored lists the statements the subset does not run
  # (first word and line), reported once each time the screen is shown.
  class Screen
    attr_reader :name, :root, :ignored

    def initialize(name, root, ignored)
      @name = name
      @root = root
      @ignored = ignored
    end
  end

  SCREEN_CONTAINERS = { "vbox" => :vbox, "hbox" => :hbox, "frame" => :frame,
                        "window" => :window, "fixed" => :fixed }.freeze
  # `label` is the screen displayable, drawn as text.
  SCREEN_LEAVES = { "text" => :text, "label" => :text, "textbutton" => :textbutton,
                    "null" => :null, "add" => :add }.freeze
  # Two-word statements that would otherwise read as `property value`.
  SCREEN_STATEMENTS = %w[use has key on timer default transclude python].freeze

  # lines: the body as [[line_no, indent, text], ...], comments stripped.
  # Never raises: whatever the subset cannot read lands in Screen#ignored.
  def self.parse_screen(name, line_no, lines)
    root = ScreenNode.new(:screen, name, {}, [], line_no)
    ignored = []
    i = 0
    while i < lines.size
      i = screen_block(lines, i, root, ignored)
    end
    Screen.new(name, root, ignored)
  end

  # Parses the run of lines at lines[i]'s indent into parent; returns the
  # index of the first line indented less.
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
      elsif (m = body.match(/\A(if|elif)\s+(.+)\z/m))
        node = ScreenNode.new(m[1] == "if" ? :if : :elif, m[2], {}, [], ln)
      elsif body == "else"
        node = ScreenNode.new(:else, nil, {}, [], ln)
      elsif SCREEN_CONTAINERS.key?(word)
        node = ScreenNode.new(SCREEN_CONTAINERS[word], nil, {}, [], ln)
        screen_props(node, toks[1..], ignored, ln)
      elsif SCREEN_LEAVES.key?(word)
        kind = SCREEN_LEAVES[word]
        rest = toks[1..]
        arg = nil
        arg = rest.shift unless kind == :null
        node = ScreenNode.new(kind, arg, {}, [], ln)
        screen_props(node, rest, ignored, ln)
      elsif toks.size == 2 && !opens && word.match?(/\A[a-z_]\w*\z/) && !SCREEN_STATEMENTS.include?(word)
        parent.props[word] = toks[1]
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

  # The screen flattened to draw rows against store, top to bottom:
  # [:text, str], [:button, label, action source or nil], [:space, px],
  # [:image, name]. if/elif/else keep the first branch that holds; a
  # container's `spacing` becomes a space row between its children.
  def self.screen_rows(node, store, out = [])
    gap = screen_int(node.props["spacing"], store)
    taken = false
    first = true
    node.children.each do |ch|
      case ch.kind
      when :if
        taken = Expr.truthy?(Expr.value(ch.arg, store))
        next unless taken
      when :elif
        next if taken
        taken = Expr.truthy?(Expr.value(ch.arg, store))
        next unless taken
      when :else
        next if taken
      end
      out.push([:space, gap]) if gap > 0 && !first
      first = false
      case ch.kind
      when :text
        out.push([:text, screen_text(ch.arg, store)])
      when :textbutton
        out.push([:button, screen_text(ch.arg, store), ch.props["action"]])
      when :null
        out.push([:space, screen_int(ch.props["height"], store)])
      when :add
        out.push([:image, screen_text(ch.arg, store)])
      else
        screen_rows(ch, store, out)
      end
    end
    out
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

  # Where the screen's window sits: xalign/yalign/xpos/ypos from the screen
  # itself or, when it does not set them, its first child (`frame: xalign
  # 0.5`). Integer pos is pixels, float pos a fraction; centred otherwise.
  def self.screen_origin(root, w, h, scr_w, scr_h, store)
    props = root.props
    ch = root.children.first
    placed = %w[xalign yalign xpos ypos].any? { |k| props.key?(k) }
    props = ch.props if !placed && !ch.nil? && SCREEN_CONTAINERS.values.include?(ch.kind)
    [screen_axis(props["xpos"], props["xalign"], w, scr_w, store),
     screen_axis(props["ypos"], props["yalign"], h, scr_h, store)]
  end

  def self.screen_axis(pos, align, size, scr, store)
    unless pos.nil?
      v = Expr.value(pos, store)
      return v if v.is_a?(Integer)
      return (scr * v).to_i if v.is_a?(Float)
    end
    a = align.nil? ? 0.5 : Expr.value(align, store)
    a = 0.5 unless a.is_a?(Integer) || a.is_a?(Float)
    ((scr - size) * a).to_i
  end
end

class RenpyVN
  # One displayed screen: its rows in a window. Modal views (call screen)
  # move a cursor over the textbuttons that have an action; shown screens
  # draw their buttons but take no input.
  class ScreenView
    ROW_H = 28
    WIDTH = 480

    attr_reader :name

    def initialize(project, screen, store, modal)
      @project = project
      @screen = screen
      @name = screen.name
      @modal = modal
      @index = 0
      @window = nil
      unless screen.ignored.empty?
        $stderr.puts "[RENPY-SCREEN] #{@name}: ignored #{screen.ignored.join(', ')}"
      end
      refresh(store)
    end

    # Row indices of the buttons a pick can land on.
    def active
      out = []
      @rows.each_with_index { |r, i| out.push(i) if r[0] == :button && !r[2].nil? }
      out
    end

    # The picked row ([:button, label, action]) on confirm, else nil.
    def update
      act = active
      return nil if act.empty?
      if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @index = (@index - 1) % act.size
        draw
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @index = (@index + 1) % act.size
        draw
      elsif RGSS::Input.trigger?(RGSS::Input::C)
        return @rows[act[@index]]
      end
      nil
    end

    # Re-evaluates the tree (store changes, if branches) and redraws.
    def refresh(store)
      @rows = Renpy.screen_rows(@screen.root, store)
      @images = {}
      h = 32
      @rows.each { |r| h += row_height(r) }
      sw = RGSS::Graphics.width
      sh = RGSS::Graphics.height
      w = WIDTH < sw ? WIDTH : sw
      h = sh if h > sh
      x, y = Renpy.screen_origin(@screen.root, w, h, sw, sh, store)
      @window.dispose unless @window.nil?
      @window = RenpyVN.text_window(x, y, w, h)
      @window.z = 150
      @index = 0 if @index >= active.size
      draw
    end

    def dispose
      @window.dispose unless @window.nil?
      @window = nil
    end

    private

    def row_height(r)
      case r[0]
      when :space then r[1]
      when :image
        b = image(r[1])
        b.nil? ? 0 : b.height
      else ROW_H
      end
    end

    # A missing or unloadable image is logged and takes no room.
    def image(name)
      return @images[name] if @images.key?(name)
      rel = Renpy.resolve_image(@project, name)
      bmp = nil
      if rel.nil?
        $stderr.puts "[RENPY-SCREEN] #{@name}: add: no image for #{name.inspect}"
      else
        begin
          bmp = RGSS::Bitmap.new(File.join(@project.dir, rel))
        rescue StandardError => e
          $stderr.puts "[RENPY-SCREEN] #{@name}: add: #{rel.inspect} failed to load: #{e.message}"
        end
      end
      @images[name] = bmp
    end

    def draw
      c = @window.contents
      c.clear
      act = active
      sel = @modal && !act.empty? ? act[@index] : nil
      y = 0
      @rows.each_with_index do |r, i|
        case r[0]
        when :text, :button
          plain = Renpy.expand_text(r[1]).select { |seg| seg[1].is_a?(Hash) }.map { |seg| seg[0] }.join
          live = r[0] == :text || !r[2].nil?
          c.font.color = live ? RGSS::Color.new(255, 255, 255, 255) : RGSS::Color.new(128, 128, 128, 255)
          mark = r[0] == :button ? (i == sel ? "> " : "  ") : ""
          c.draw_text(8, y, c.width - 16, ROW_H, mark + plain)
          @window.cursor_rect = RGSS::Rect.new(0, y, c.width, ROW_H) if i == sel
        when :image
          b = image(r[1])
          c.blt(8, y, b, RGSS::Rect.new(0, 0, b.width, b.height)) unless b.nil?
        end
        y += row_height(r)
      end
      c.font.color = RGSS::Color.new(255, 255, 255, 255)
    end
  end

  class PlayScene
    private

    # `call screen`: modal until a Return or Jump action ends it. A screen
    # that is missing, or has no button to pick, would wait forever, so it
    # is logged and the script goes on.
    def call_screen(name)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] call: no screen #{name.inspect}"
        return false
      end
      view = ScreenView.new(@project, sc, @store, true)
      if view.active.empty?
        $stderr.puts "[RENPY-SCREEN] call #{name}: no button with an action; continuing"
        view.dispose
        return false
      end
      $stderr.puts "[RENPY-SCREEN] call #{name}"
      @screen_call = view
      true
    end

    def show_screen(name)
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-SCREEN] show: no screen #{name.inspect}"
        return
      end
      @screens_shown[name].dispose if @screens_shown.key?(name)
      @screens_shown[name] = ScreenView.new(@project, sc, @store, false)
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

    # While a screen is called the scene also holds @waiting, so every
    # `step until @waiting ...` stops; it is cleared when the call ends.
    def update_screen_call
      row = @screen_call.update
      return if row.nil?
      $stderr.puts "[RENPY-SCREEN] call pick #{row[1].inspect}"
      ending = nil
      Renpy.screen_actions(row[2]).each do |name, args|
        r = run_screen_action(name, args)
        ending = r unless r.nil?
      end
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
      step until @waiting || @choices_win || done?
    end

    # Runs one action; :return or a jump target pc ends the call, nil not.
    def run_screen_action(name, args)
      shown = args.nil? ? name : "#{name}(#{args.join(', ')})"
      $stderr.puts "[RENPY-SCREEN] action #{shown}"
      case args.nil? ? nil : name
      when "Return"
        v = args.empty? ? nil : Renpy::Expr.value(args[0], @store)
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
      when "SetVariable"
        var = Renpy.literal_of(args[0].to_s)
        if var.nil? || args.size < 2
          $stderr.puts "[RENPY-SCREEN] SetVariable: needs a name string and a value"
        else
          run_assign(var, args[1])
        end
        nil
      when "NullAction"
        nil
      else
        $stderr.puts "[RENPY-SCREEN] action #{shown}: not supported; ignored"
        nil
      end
    end
  end
end
