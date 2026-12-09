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
# crop an [x, y, w, h] Array.
module Renpy
  class ATL
    PROPS = %w[xpos ypos xanchor yanchor xoffset yoffset alpha zoom rotate].freeze
    WARPERS = %w[linear ease easein easeout].freeze
    # Frames run at 60 fps (RenpyVN#main_loop).
    FRAME = 1.0 / 60

    # Body lines [[line_no, indent, text], ...] -> [instructions,
    # [[line_no, text], ...] it could not read]. A nested block (`block:`,
    # `parallel:`, `on show:` ...) is unread as a whole, opener and body.
    def self.parse(lines, params = nil)
      out = []
      bad = []
      vars = []
      unless params.nil?
        out.push([:params, params])
        vars = Renpy.split_args(params).map { |a| a.sub(/=.*\z/m, "").strip }
      end
      base = lines.empty? ? 0 : lines[0][1]
      nested = nil
      lines.each do |ln, indent, text|
        if !nested.nil? && indent > nested
          bad.push([ln, text])
          next
        end
        nested = nil
        if indent > base || text.end_with?(":")
          nested = indent if text.end_with?(":")
          bad.push([ln, text])
          next
        end
        ins = parse_line(text, vars)
        if ins.nil?
          bad.push([ln, text])
        else
          out.push(ins)
        end
      end
      [out, bad]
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
        # crop is set, never interpolated here.
        return nil if pairs.nil? || pairs.any? { |p, _| p == "crop" }
        return [:interp, head, t.is_a?(Array) ? t : t.to_f, pairs, text]
      end
      if words.size == 1 && head.match(/\A[A-Za-z_]\w*\z/)
        return [:inherit, head]
      end
      pairs = props(words, vars)
      pairs.nil? || pairs.empty? ? nil : [:set, pairs]
    end

    # A number, or [:var, name] for a transform parameter; nil otherwise.
    def self.value(s, vars)
      n = number(s)
      return n unless n.nil?
      vars.include?(s) ? [:var, s] : nil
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
    def self.expand(instrs, transforms, depth = 0)
      out = []
      instrs.each do |ins|
        if ins[0] != :inherit
          out.push(ins)
          next
        end
        name = ins[1]
        b = TRANSFORMS[name]
        if !b.nil?
          out.push([:set, [["xpos", b[0] / 2.0], ["xanchor", b[1] / 2.0], ["ypos", b[2] / 2.0], ["yanchor", b[3] / 2.0]]])
        elsif transforms.key?(name) && depth < 8
          expand(bind(transforms[name], [], {}, name), transforms, depth + 1).each { |x| out.push(x) }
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
      # The displayable a [:child] step showed last, and how many it has.
      @child = nil
      @children = 0
      @taken = 0
      @pc = 0
      @t = 0.0
      @from = nil
      @to = nil
      @counts = {}
      # Index of the first step that takes time: a `repeat` before it would
      # spin within one frame, so it ends the transform instead.
      @first_timed = instrs.index { |i| (i[0] == :pause && i[1] > 0) || (i[0] == :interp && i[2] > 0) }
      @done = false
    end

    def done?
      @done
    end

    attr_reader :child, :children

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
            else
              @rotates = true if p == "rotate"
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
              @rotates = true if p == "rotate"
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
          if !@first_timed.nil? && @first_timed < @pc && (ins[1].nil? || n < ins[1])
            @pc = 0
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
      if @rotates
        cx, cy = placement
        x = cx - @img[0] / 2.0
        y = cy - @img[1] / 2.0
      else
        x = @state["xpos"] - @state["xanchor"] * z + @state["xoffset"]
        y = @state["ypos"] - @state["yanchor"] * z + @state["yoffset"]
      end
      [x.round, y.round,
       [[(@state["alpha"] * 255).round, 0].max, 255].min, z,
       @rotates ? @state["rotate"] : nil, @crop]
    end

    # [centre x, centre y, zoom, rotate degrees clockwise, alpha] of the
    # child on screen. Once rotate is set the anchor places the rotate box
    # (rotate_pad, Ren'Py's default): a square as wide as the zoomed
    # child's diagonal, the child turned about its centre in the middle.
    def placement
      z = @state["zoom"]
      bw = @img[0] * z
      bh = @img[1] * z
      bw = bh = Math.sqrt(bw * bw + bh * bh) if @rotates
      fx = @img[0] == 0 ? 0.0 : @state["xanchor"] / @img[0]
      fy = @img[1] == 0 ? 0.0 : @state["yanchor"] / @img[1]
      [@state["xpos"] - fx * bw + bw / 2.0 + @state["xoffset"],
       @state["ypos"] - fy * bh + bh / 2.0 + @state["yoffset"],
       z, @rotates ? @state["rotate"] : 0.0, @state["alpha"]]
    end

    # Starts the child turned by deg, as a rotated image Transform shows it.
    def base_rotate(deg)
      @rotates = true
      @state["rotate"] = deg.to_f
    end

    private

    # A Float is a fraction of the image, an Integer pixels.
    def crop_px(q)
      out = []
      4.times { |i| out.push(q[i].is_a?(Float) ? (q[i] * @img[i % 2]).round : q[i]) }
      out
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
