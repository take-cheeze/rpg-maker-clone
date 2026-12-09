# A subset of ATL, Ren'Py's animation and transformation language
# (renpy.org/doc/html/atl.html): `transform name:` blocks and `show ...:`
# blocks parse into a flat instruction list, and an ATL player steps it by
# frame time into sprite x/y/opacity/zoom. Pure logic, no RGSS: the runtime
# copies #sprite onto its RGSS::Sprite.
#
# Instructions: [:set, pairs], [:interp, warper, seconds, pairs, source],
# [:pause, seconds], [:repeat, count or nil], [:inherit, name], [:child,
# displayable source], [:params, parameter list] (first, in a
# `transform t(x=0.5):`); pairs are [[prop, value], ...] over PROPS, value
# an Integer (pixels) or a Float (fraction of the screen for *pos, of the
# image for *anchor), [:var, name] for a parameter until ATL.bind, and for
# crop an [x, y, w, h] Array; FLAGS take true or false.
module Renpy
  class ATL
    PROPS = %w[xpos ypos xanchor yanchor xoffset yoffset alpha zoom rotate].freeze
    # True/False properties: set by a step, never interpolated.
    FLAGS = %w[rotate_pad transform_anchor].freeze
    WARPERS = %w[linear ease easein easeout].freeze
    # Frames run at 60 fps (RenpyVN#main_loop).
    FRAME = 1.0 / 60

    # Body lines [[line_no, indent, text], ...] -> [instructions,
    # [[line_no, text], ...] it could not read]. `block:` and an `on show:`
    # handler (the event a shown image starts with) are read in line; any
    # other nested block (`parallel:`, `choice:`, `on hide:` ...) is unread
    # as a whole, opener and body.
    def self.parse(lines, params = nil)
      out = []
      bad = []
      vars = []
      unless params.nil?
        out.push([:params, params])
        vars = Renpy.split_args(params).map { |a| a.sub(/=.*\z/m, "").strip }
      end
      parse_block(lines, 0, lines.size, out, params.nil? ? 0 : 1, bad, vars)
      [out, bad]
    end

    # lines[from...to] at one indent into out. A `repeat` there goes back to
    # this block's first instruction: [:repeat, count, index], index counted
    # without the [:params] head (skip), as ATL.bind leaves the list.
    def self.parse_block(lines, from, to, out, skip, bad, vars)
      return if from >= to
      base = lines[from][1]
      start = out.size - skip
      i = from
      while i < to
        ln, indent, text = lines[i]
        i += 1
        if indent > base
          bad.push([ln, text])
          next
        end
        if text.end_with?(":")
          j = i
          j += 1 while j < to && lines[j][1] > indent
          if inline_block?(text[0...-1].strip)
            parse_block(lines, i, j, out, skip, bad, vars)
          else
            bad.push([ln, text])
            lines[i...j].each { |l| bad.push([l[0], l[2]]) }
          end
          i = j
          next
        end
        ins = parse_line(text, vars)
        if ins.nil?
          bad.push([ln, text])
        elsif ins[0] == :repeat
          out.push([:repeat, ins[1], start])
        else
          out.push(ins)
        end
      end
    end

    def self.inline_block?(opener)
      return true if opener == "block"
      m = opener.match(/\Aon\s+(.+)\z/)
      !m.nil? && m[1].split(",").map(&:strip).include?("show")
    end

    def self.parse_line(text, vars = [])
      # A string line is a displayable: the image shown from here on.
      lit = text.match(/\A("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\z/)
      return [:child, Renpy.unquote(lit[1])] unless lit.nil?
      words = tokens(text)
      return nil if words.empty?
      head = words[0]
      if words.size == 1 && number(head)
        return [:pause, number(head).to_f]
      end
      if head == "pause" && words.size == 2 && value(words[1], vars)
        v = value(words[1], vars)
        return [:pause, v.is_a?(Array) ? v : v.to_f]
      end
      if head == "repeat" && words.size <= 2
        return [:repeat, nil] if words.size == 1
        n = number(words[1])
        return n.is_a?(Integer) && n > 0 ? [:repeat, n] : nil
      end
      if WARPERS.include?(head)
        t = words.size >= 2 ? value(words[1], vars) : nil
        return nil if t.nil?
        pairs = props(words[2..], vars)
        # crop and the flags are set, never interpolated here.
        return nil if pairs.nil? || pairs.any? { |p, _| p == "crop" || FLAGS.include?(p) }
        return [:interp, head, t.is_a?(Array) ? t : t.to_f, pairs, text]
      end
      return [:pass] if text == "pass"
      if words.size == 1 && head.match(/\A[A-Za-z_]\w*\z/)
        return [:inherit, head]
      end
      pairs = props(words, vars)
      return nil if pairs.nil?
      # Only no-op properties (subpixel): a step that sets nothing.
      pairs.empty? ? [:pass] : [:set, pairs]
    end

    # A number, or [:var, name] for a transform parameter; nil otherwise.
    # A parenthesized expression over parameters is [:expr, source],
    # evaluated by ATL.bind.
    def self.value(s, vars)
      n = number(s)
      return n unless n.nil?
      return [:var, s] if vars.include?(s)
      m = s.match(/\A\((.+)\)\z/m)
      return nil if m.nil? || m[1].split(/[^\w.]+/).none? { |w| vars.include?(w) }
      [:expr, m[1]]
    end

    # Words split at spaces outside parentheses: "pos (0.5, 1.0)" stays two.
    def self.tokens(text)
      out = []
      buf = ""
      depth = 0
      i = 0
      while i < text.size
        c = text[i]
        depth += 1 if c == "("
        depth -= 1 if c == ")" && depth > 0
        if (c == " " || c == "\t") && depth == 0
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

    # An Integer, a Float, or nil for anything else.
    def self.number(s)
      return s.to_i if s.match(/\A-?\d+\z/)
      return s.to_f if s.match(/\A-?(\d+\.\d*|\.\d+)\z/)
      nil
    end

    # Property words as pairs over PROPS: xalign/yalign set pos and anchor
    # together; pos/anchor/align take an (x, y) pair. nil if any is unknown.
    def self.props(words, vars = [])
      pairs = []
      i = 0
      while i < words.size
        name = words[i]
        arg = words[i + 1]
        return nil if arg.nil?
        if name == "crop"
          m = arg.match(/\A\(\s*([^,\s]+)\s*,\s*([^,\s]+)\s*,\s*([^,\s]+)\s*,\s*([^,\s]+)\s*\)\z/)
          return nil if m.nil?
          q = [m[1], m[2], m[3], m[4]].map { |c| number(c) }
          return nil if q.any? { |c| c.nil? }
          pairs.push(["crop", q])
        elsif name == "subpixel"
          # Sub-pixel placement only refines drawing; sprites sit on whole pixels.
          return nil unless arg == "True" || arg == "False"
        elsif FLAGS.include?(name)
          return nil unless arg == "True" || arg == "False"
          pairs.push([name, arg == "True"])
        elsif %w[pos anchor align].include?(name)
          m = arg.match(/\A\(\s*([^,\s]+)\s*,\s*([^,\s]+)\s*\)\z/)
          return nil if m.nil?
          x = value(m[1], vars)
          y = value(m[2], vars)
          return nil if x.nil? || y.nil?
          if name == "align"
            pairs.push(["xpos", x], ["xanchor", x], ["ypos", y], ["yanchor", y])
          else
            pairs.push(["x#{name}", x], ["y#{name}", y])
          end
        else
          v = value(arg, vars)
          return nil if v.nil?
          if name == "xalign" || name == "yalign"
            pairs.push(["#{name[0]}pos", v], ["#{name[0]}anchor", v])
          elsif name == "xcenter" || name == "ycenter"
            pairs.push(["#{name[0]}pos", v], ["#{name[0]}anchor", 0.5])
          elsif PROPS.include?(name)
            pairs.push([name, v])
          else
            return nil
          end
        end
        i += 2
      end
      pairs
    end

    # Inlines inherited transforms: a built-in TRANSFORMS name becomes its
    # position, an ATL one its instructions. depth bounds a cycle.
    # A repeat's target index moves with the instructions an inlined
    # transform adds before it, and an inlined one's points into its copy.
    def self.expand(instrs, transforms, depth = 0)
      out = []
      at = []
      instrs.each_with_index do |ins, i|
        at[i] = out.size
        if ins[0] != :inherit
          out.push(ins[0] == :repeat ? [:repeat, ins[1], at[ins[2] || 0]] : ins)
          next
        end
        name = ins[1]
        b = TRANSFORMS[name]
        if !b.nil?
          out.push([:set, [["xpos", b[0] / 2.0], ["xanchor", b[1] / 2.0], ["ypos", b[2] / 2.0], ["yanchor", b[3] / 2.0]]])
        elsif transforms.key?(name) && depth < 8
          base = out.size
          expand(bind(transforms[name], [], {}, name), transforms, depth + 1).each do |x|
            out.push(x[0] == :repeat ? [:repeat, x[1], (x[2] || 0) + base] : x)
          end
        else
          $stderr.puts "[RENPY-ATL] unknown transform #{name.inspect}; not inherited"
        end
      end
      out
    end

    # The instructions with their [:params] dropped and every [:var] replaced
    # by its argument: positional pos, then keyword kw, then the default.
    # A parameter with none of them logs and reads as 0.
    def self.bind(instrs, pos, kw, label)
      return instrs if instrs.empty? || instrs[0][0] != :params
      env = {}
      Renpy.split_args(instrs[0][1]).each_with_index do |a, i|
        m = a.match(/\A([A-Za-z_]\w*)\s*(?:=(.*))?\z/m)
        next if m.nil?
        if i < pos.size
          env[m[1]] = pos[i]
        elsif kw.key?(m[1])
          env[m[1]] = kw[m[1]]
        elsif !m[2].nil?
          env[m[1]] = Expr.value(m[2].strip, {})
        else
          $stderr.puts "[RENPY-ATL] #{label}: parameter #{m[1]} not given; 0"
          env[m[1]] = 0
        end
      end
      # Only numbers reach the player's properties and timings.
      env.keys.each do |k|
        next if env[k].is_a?(Numeric)
        $stderr.puts "[RENPY-ATL] #{label}: parameter #{k} = #{env[k].inspect} is not a number; 0"
        env[k] = 0
      end
      instrs[1..].map { |ins| bind_value(ins, env) }
    end

    def self.bind_value(v, env)
      return v unless v.is_a?(Array)
      return env[v[1]] if v.size == 2 && v[0] == :var
      if v.size == 2 && v[0] == :expr
        r = Expr.value(v[1], env)
        return r.is_a?(Numeric) ? r : 0
      end
      v.map { |x| bind_value(x, env) }
    end

    # Warped progress for t in 0..1 (Ren'Py's warpers.py).
    def self.warp(name, t)
      case name
      when "ease" then 0.5 - Math.cos(Math::PI * t) / 2.0
      when "easein" then Math.cos((1.0 - t) * Math::PI / 2.0)
      when "easeout" then 1.0 - Math.cos(t * Math::PI / 2.0)
      else t
      end
    end

    # label names the log lines ("eileen slide"). The state starts where
    # the built-in transform `from` (or default) puts the image, unzoomed
    # and opaque; positions and anchors are kept in pixels.
    def initialize(instrs, label, scr_w, scr_h, img_w, img_h, from = "default")
      @instrs = instrs
      @label = label
      @dims = { "xpos" => scr_w, "ypos" => scr_h, "xanchor" => img_w, "yanchor" => img_h }
      b = TRANSFORMS[from] || TRANSFORMS["default"]
      @state = { "xpos" => scr_w * b[0] / 2.0, "xanchor" => img_w * b[1] / 2.0,
                 "ypos" => scr_h * b[2] / 2.0, "yanchor" => img_h * b[3] / 2.0,
                 "xoffset" => 0.0, "yoffset" => 0.0, "alpha" => 1.0, "zoom" => 1.0, "rotate" => 0.0 }
      @img = [img_w, img_h]
      # Rotation and crop reach the sprite only once a step names them, so
      # a plain transform leaves the sprite's own angle and src_rect alone.
      @rotates = false
      @crop = nil
      @flags = { "rotate_pad" => true, "transform_anchor" => false }
      # The rotated image's own [degrees, rotate_pad] (base_rotate), nil: none.
      @base = nil
      # Properties a step wrote (a wrapping transform inherits the rest),
      # and anchors given as Integer pixels rather than fractions.
      @set = {}
      @anchor_px = {}
      @elapsed = 0.0
      # The displayable a [:child] step showed last, and how many it has.
      @child = nil
      @children = 0
      @taken = 0
      @pc = 0
      @t = 0.0
      @from = nil
      @to = nil
      @counts = {}
      @done = false
    end

    def done?
      @done
    end

    attr_reader :child, :children, :elapsed

    # The displayable a step showed since the last call, else nil.
    def take_child
      return nil if @taken == @children
      @taken = @children
      @child
    end

    # A property value in pixels (Float) or as is for alpha/zoom.
    def resolve(prop, v)
      total = @dims[prop]
      return v.to_f if total.nil? || v.is_a?(Integer)
      v * total
    end

    # Advances dt seconds; returns self.
    def advance(dt)
      left = dt
      @elapsed += dt unless @done
      until @done
        ins = @instrs[@pc]
        if ins.nil?
          finish
          break
        end
        case ins[0]
        when :set
          ins[1].each do |p, v|
            if p == "crop"
              @crop = crop_px(v)
            elsif FLAGS.include?(p)
              @flags[p] = v
            else
              note_set(p, v)
              @state[p] = resolve(p, v)
            end
          end
          @pc += 1
        when :child
          @child = ins[1]
          @children += 1
          @pc += 1
        when :pause
          need = ins[1] - @t
          if left < need
            @t += left
            break
          end
          left -= need
          next_step
        when :interp
          if @from.nil?
            @from = @state.dup
            ins[3].each do |p, v|
              note_set(p, v)
              @state[p] = resolve(p, v)
            end
            @to = @state.dup
            @state = @from.dup
            $stderr.puts "[RENPY-ATL] #{@label}: #{ins[4]} (#{xy(@from)} -> #{xy(@to)})"
          end
          need = ins[2] - @t
          if left < need
            @t += left
            k = ATL.warp(ins[1], @t / ins[2])
            @to.each { |p, v| @state[p] = @from[p] + (v - @from[p]) * k }
            break
          end
          left -= need
          @state = @to
          next_step
        when :repeat
          n = (@counts[@pc] || 0) + 1
          @counts[@pc] = n
          # A repeat over nothing that takes time would spin within one
          # frame, so it ends its block instead.
          back = ins[2] || 0
          if timed?(back, @pc) && (ins[1].nil? || n < ins[1])
            # Inner repeats count afresh on each pass.
            (back...@pc).each { |k| @counts.delete(k) }
            @pc = back
          else
            @pc += 1
          end
        else
          @pc += 1
        end
      end
      self
    end

    # Top-left [x, y], opacity 0..255, zoom, rotate (degrees clockwise, nil
    # until set) and crop ([x, y, w, h] pixels or nil) for an RGSS::Sprite:
    # zoom scales the image from its top-left, a rotated one turns and
    # scales about its centre (PlayScene#turn).
    def sprite
      z = @state["zoom"]
      turned = @rotates || !@base.nil?
      cx, cy, _, deg = placement
      hw = turned ? @img[0] / 2.0 : @img[0] * z / 2.0
      hh = turned ? @img[1] / 2.0 : @img[1] * z / 2.0
      [(cx - hw).round, (cy - hh).round,
       [[(@state["alpha"] * 255).round, 0].max, 255].min, z,
       turned ? deg : nil, @crop]
    end

    # [centre x, centre y, zoom, rotate degrees clockwise, alpha] of the
    # child on screen: the anchor places the box the child is drawn in
    # (extent), the child turned about its centre in the box's middle. A
    # rotated image is a child the size of its own box, and the angles add
    # up, as Ren'Py's nested Transforms do.
    def placement
      cw, ch = child_size
      bw, bh = extent(cw, ch)
      ax, ay = anchor_raw(cw, ch)
      [@state["xpos"] - ATL.in_box(ax, bw) + bw / 2.0 + @state["xoffset"],
       @state["ypos"] - ATL.in_box(ay, bh) + bh / 2.0 + @state["yoffset"],
       @state["zoom"], angle + (@base.nil? ? 0.0 : @base[0]), @state["alpha"]]
    end

    # The image as this transform's child: a rotated image is its box.
    def child_size
      return @img if @base.nil?
      Renpy.rotate_extent(@img[0], @img[1], @base[0], @base[1])
    end

    # The box a cw x ch child is drawn in: zoomed, then the rotate_pad
    # square or, with rotate_pad False, the turned child's bounding box.
    def extent(cw, ch)
      z = @state["zoom"]
      return [cw * z, ch * z] unless @rotates
      Renpy.rotate_extent(cw * z, ch * z, @state["rotate"], @flags["rotate_pad"])
    end

    # The anchor per axis as [:frac, f] of the box or [:px, v] in it. With
    # transform_anchor it is a point of the child, zoomed and turned about
    # the child's centre into the box (accelerator.pyx's reverse matrix).
    def anchor_raw(cw, ch)
      raw = [anchor_of("xanchor", 0), anchor_of("yanchor", 1)]
      return raw unless @flags["transform_anchor"]
      bw, bh = extent(cw, ch)
      ax = ATL.in_box(raw[0], cw) - cw / 2.0
      ay = ATL.in_box(raw[1], ch) - ch / 2.0
      z = @state["zoom"]
      r = angle * Math::PI / 180.0
      c = Math.cos(r)
      s = Math.sin(r)
      [[:px, z * (ax * c - ay * s) + bw / 2.0], [:px, z * (ax * s + ay * c) + bh / 2.0]]
    end

    # For a transform wrapped by another (layer transforms): the placement
    # properties a step set, nil for the ones the wrapper inherits, and the
    # offsets, which add up.
    def placed(cw, ch)
      ax, ay = anchor_raw(cw, ch)
      tfa = @flags["transform_anchor"]
      { "xpos" => @set["xpos"] ? @state["xpos"] : nil, "ypos" => @set["ypos"] ? @state["ypos"] : nil,
        "xanchor" => @set["xanchor"] || tfa ? ax : nil, "yanchor" => @set["yanchor"] || tfa ? ay : nil,
        "xoffset" => @state["xoffset"], "yoffset" => @state["yoffset"] }
    end

    def zoom
      @state["zoom"]
    end

    def alpha
      @state["alpha"]
    end

    # Degrees this transform turns its child by; 0 until a step sets it.
    def angle
      @rotates ? @state["rotate"] : 0.0
    end

    # The child is an image already turned by deg in its own box (rotate_pad
    # pad), as a rotated image Transform shows it.
    def base_rotate(deg, pad = true)
      @base = [deg.to_f, pad]
    end

    # A raw anchor ([:frac, f] or [:px, v]) in pixels of a box size wide.
    def self.in_box(raw, size)
      raw[0] == :px ? raw[1] : raw[1] * size
    end

    private

    def note_set(p, v)
      @rotates = true if p == "rotate"
      @set[p] = true
      @anchor_px[p] = v.is_a?(Integer) if p == "xanchor" || p == "yanchor"
    end

    # Ren'Py reads an Integer anchor as pixels, a Float as a fraction.
    def anchor_of(p, i)
      return [:px, @state[p]] if @anchor_px[p]
      [:frac, @img[i] == 0 ? 0.0 : @state[p] / @img[i]]
    end

    # A Float is a fraction of the image, an Integer pixels.
    def crop_px(q)
      out = []
      4.times { |i| out.push(q[i].is_a?(Float) ? (q[i] * @img[i % 2]).round : q[i]) }
      out
    end

    def timed?(from, to)
      @instrs[from...to].any? { |i| (i[0] == :pause && i[1].is_a?(Numeric) && i[1] > 0) || (i[0] == :interp && i[2].is_a?(Numeric) && i[2] > 0) }
    end

    def next_step
      @pc += 1
      @t = 0.0
      @from = nil
    end

    def finish
      @done = true
      $stderr.puts "[RENPY-ATL] #{@label}: end at #{xy(@state)}"
    end

    def xy(st)
      z = st["zoom"]
      "#{(st['xpos'] - st['xanchor'] * z + st['xoffset']).round},#{(st['ypos'] - st['yanchor'] * z + st['yoffset']).round}"
    end
  end
end
