# A subset of ATL, Ren'Py's animation and transformation language
# (renpy.org/doc/html/atl.html): `transform name:` blocks and `show ...:`
# blocks parse into a flat instruction list, and an ATL player steps it by
# frame time into sprite x/y/opacity/zoom. Pure logic, no RGSS: the runtime
# copies #sprite onto its RGSS::Sprite.
#
# Instructions: [:set, pairs], [:interp, warper, seconds, pairs, source,
# knots, [clockwise or counterclockwise, circles]] (the last two when given),
# [:pause, seconds], [:repeat, count or nil], [:inherit, name], [:child,
# displayable source], [:params, parameter list] (first, in a
# `transform t(x=0.5):`); pairs are [[prop, value], ...] over PROPS, value
# an Integer (pixels) or a Float (fraction of the screen for *pos, of the
# image for *anchor), [:var, name] for a parameter until ATL.bind, and for
# crop an [x, y, w, h] Array; FLAGS take true or false. Block statements
# hold their own instruction lists (a repeat in one counts within it):
# [:parallel, [body, ...]], [:choice, [[weight, body], ...]], [:on, {event
# => body}]; consecutive ones of a kind merge, as in Ren'Py. [:event, name]
# raises an event for an enclosing `on`. [:time, seconds] waits until its
# block has run that long, cutting short the step before it. [:function,
# source] calls a Python function each frame until it returns None;
# [:contains, [body, ...]] replaces the child by transforms of their own,
# which the runtime draws (PlayScene#take_contains).
module Renpy
  # Ren'Py's colour matrices (matrixcolor): 16 numbers in row order over
  # premultiplied red, green, blue and alpha. Bitmap#_matrix_blt applies one.
  module ColorMatrix
    IDENTITY = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0].freeze
    NAMES = %w[Matrix IdentityMatrix SaturationMatrix TintMatrix BrightnessMatrix OpacityMatrix ContrastMatrix
               ColorizeMatrix HueMatrix InvertMatrix SepiaMatrix].freeze
    DESAT = [0.2126, 0.7152, 0.0722].freeze

    # a * b: b's change first, then a's.
    def self.mul(a, b)
      out = []
      4.times do |r|
        4.times do |c|
          out.push(a[r * 4] * b[c] + a[r * 4 + 1] * b[4 + c] + a[r * 4 + 2] * b[8 + c] + a[r * 4 + 3] * b[12 + c])
        end
      end
      out
    end

    def self.lerp(a, b, k)
      (0...16).map { |i| a[i] + (b[i] - a[i]) * k }
    end

    # A colour as [r, g, b, a] over 0..1; nil if it is none.
    def self.rgba(v)
      q = v.is_a?(Array) ? v : Renpy.style_rgba(v)
      return nil if q.nil? || q.size < 3 || q.any? { |c| !c.is_a?(Numeric) }
      [q[0] / 255.0, q[1] / 255.0, q[2] / 255.0, (q[3] || 255) / 255.0]
    end

    def self.scale(r, g, b, a)
      [r, 0.0, 0.0, 0.0, 0.0, g, 0.0, 0.0, 0.0, 0.0, b, 0.0, 0.0, 0.0, 0.0, a]
    end

    # d on each colour's own channel, v of the alpha added to it.
    def self.level(d, v)
      [d, 0.0, 0.0, v, 0.0, d, 0.0, v, 0.0, 0.0, d, v, 0.0, 0.0, 0.0, 1.0]
    end

    def self.saturation(v, desat)
      d = desat.is_a?(Array) && desat.size == 3 ? desat : DESAT
      out = []
      3.times do |row|
        3.times { |c| out.push(d[c] + ((row == c ? 1.0 : 0.0) - d[c]) * v) }
        out.push(0.0)
      end
      out + [0.0, 0.0, 0.0, 1.0]
    end

    def self.hue(deg)
      h = Math::PI * deg / 180.0
      c = Math.cos(h)
      s = Math.sin(h)
      r = 0.213
      g = 0.715
      b = 0.072
      [r + c * (1 - r) - s * r, g - c * g - s * g, b - c * b + s * (1 - b), 0.0,
       r - c * r + s * 0.143, g + c * (1 - g) + s * 0.140, b - c * b - s * 0.283, 0.0,
       r - c * r - s * (1 - r), g - c * g + s * g, b + c * (1 - b) + s * b, 0.0,
       0.0, 0.0, 0.0, 1.0]
    end

    # The matrix a constructor call makes, nil for arguments it cannot take.
    def self.build(name, args, kw)
      v = args[0].nil? ? kw["value"] : args[0]
      v = 1.0 if v.nil?
      case name
      when "IdentityMatrix" then IDENTITY.dup
      when "Matrix"
        v.is_a?(Array) && v.size == 16 && v.all? { |n| n.is_a?(Numeric) } ? v.map(&:to_f) : nil
      when "TintMatrix", "SepiaMatrix"
        tint = args[0] || kw["color"] || kw["tint"] || (name == "SepiaMatrix" ? "#ffeec2" : nil)
        q = rgba(tint)
        return nil if q.nil?
        m = scale(1 - (1 - q[0]) * q[3], 1 - (1 - q[1]) * q[3], 1 - (1 - q[2]) * q[3], 1.0)
        name == "SepiaMatrix" ? mul(m, saturation(0.0, args[1] || kw["desat"])) : m
      when "ColorizeMatrix"
        k = rgba(args[0] || kw["black_color"])
        w = rgba(args[1] || kw["white_color"])
        return nil if k.nil? || w.nil?
        [w[0] - k[0], 0.0, 0.0, k[0], 0.0, w[1] - k[1], 0.0, k[1], 0.0, 0.0, w[2] - k[2], k[2], 0.0, 0.0, 0.0, 1.0]
      else
        return nil unless v.is_a?(Numeric)
        case name
        when "SaturationMatrix" then saturation(v, args[1] || kw["desat"])
        when "BrightnessMatrix" then level(1.0, v.to_f)
        when "OpacityMatrix" then scale(v.to_f, v.to_f, v.to_f, v.to_f)
        when "ContrastMatrix" then level(v.to_f, v / -2.0 + 0.5)
        when "HueMatrix" then hue(v)
        when "InvertMatrix" then level(1.0 - 2 * v, v.to_f)
        end
      end
    end

    # An argument written out in a script: a number, a quoted colour or a
    # tuple of those. :bad for anything else (a name, a call).
    def self.literal(s)
      t = s.strip
      n = ATL.number(t)
      return n unless n.nil?
      return t[1...-1] if t.size >= 2 && (t[0] == '"' || t[0] == "'") && t[-1] == t[0]
      if (t.start_with?("(") && t.end_with?(")")) || (t.start_with?("[") && t.end_with?("]"))
        items = Renpy.split_args(t[1...-1]).map { |x| literal(x) }
        return items.include?(:bad) ? :bad : items
      end
      t == "None" ? nil : :bad
    end

    # A matrixcolor written in ATL, as `A(...) * B(...)`; nil if it is not
    # constructor calls over written-out arguments.
    def self.parse(src)
      out = nil
      split_factors(src).each do |f|
        m = f.strip.match(/\A(\w+)\((.*)\)\z/m)
        return nil if m.nil? || !NAMES.include?(m[1])
        args = []
        kw = {}
        Renpy.split_args(m[2]).each do |a|
          k = a.match(/\A\s*(\w+)\s*=(?!=)(.*)\z/m)
          v = literal(k.nil? ? a : k[2])
          return nil if v == :bad
          k.nil? ? args.push(v) : kw[k[1]] = v
        end
        one = build(m[1], args, kw)
        return nil if one.nil?
        out = out.nil? ? one : mul(out, one)
      end
      out
    end

    # src cut at each `*` outside brackets and quotes.
    def self.split_factors(src)
      out = []
      buf = ""
      depth = 0
      quote = nil
      src.each_char do |c|
        if !quote.nil?
          quote = nil if c == quote
        elsif c == '"' || c == "'"
          quote = c
        elsif c == "(" || c == "["
          depth += 1
        elsif c == ")" || c == "]"
          depth -= 1
        elsif c == "*" && depth == 0
          out.push(buf)
          buf = ""
          next
        end
        buf += c
      end
      out.push(buf)
    end
  end

  # Ren'Py's shader parts (renpy.register_shader) and the program a
  # transform's `shader` property names: GLSL ES 3.00 when a part is written
  # in it, 1.00 otherwise. Bitmap#_shader_blt runs one.
  module Shader
    # name => { vars: declarations (attribute/varying spelling), vertex/
    #           fragment: [[priority, text], ...], vfun/ffun: functions,
    #           modern: written in GLSL ES 3.00, defaults: uniform => value }
    PARTS = {
      "renpy.geometry" => { vars: ["uniform mat4 u_transform", "attribute vec4 a_position"],
                            vertex: [[100, "gl_Position = u_transform * a_position;\n"]], fragment: [],
                            vfun: "", ffun: "", modern: false, defaults: {} },
      "renpy.texture" => { vars: ["uniform float u_lod_bias", "uniform sampler2D tex0", "attribute vec2 a_tex_coord",
                                  "varying vec2 v_tex_coord"],
                           vertex: [[200, "v_tex_coord = a_tex_coord;\n"]],
                           fragment: [[200, "gl_FragColor = texture2D(tex0, v_tex_coord.xy, u_lod_bias);\n"]],
                           vfun: "", ffun: "", modern: false, defaults: {} },
    }
    BASE = %w[renpy.geometry renpy.texture].freeze
    PRECISION = "#ifdef GL_FRAGMENT_PRECISION_HIGH\nprecision highp float;\nprecision highp int;\n#else\n" \
                "precision mediump float;\nprecision mediump int;\n#endif\n"
    # What only GLSL ES 1.00 has, and what only 3.00 has.
    OLD_WORDS = /\b(gl_FragColor|texture2D\w*|textureCube\w*|attribute|varying)\b/
    NEW_WORDS = /\bfragment_color\b|\b(texture|textureLod|textureProj|textureSize|texelFetch)\s*\(/
    # Each name's 3.00 spelling, the longer names first.
    TO_MODERN = [["texture2DProjLodEXT", "textureProjLod"], ["texture2DLodEXT", "textureLod"],
                 ["texture2DProjLod", "textureProjLod"], ["texture2DLod", "textureLod"], ["texture2DProj", "textureProj"],
                 ["texture2D", "texture"], ["textureCubeLod", "textureLod"], ["textureCube", "texture"],
                 ["gl_FragColor", "fragment_color"]].freeze
    # Uniforms that change every frame, so a picture using one is redrawn.
    CLOCKED = %w[u_time u_random].freeze
    # Endings Ren'Py computes a uniform's value from another's for.
    SUFFIXES = %w[res virtual_size premul inverse transpose inverse_transpose].freeze
    # GL properties that change nothing where a picture is drawn 1:1.
    MOOT = %w[mesh_pad gl_mipmap gl_anisotropic gl_pixel_perfect gl_drawable_resolution].freeze
    IDENTITY = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0].freeze
    # name list => [vertex, fragment, clocked?, defaults, names with one of
    # SUFFIXES], or :bad once reported.
    PROGRAMS = {}
    @frames = 0

    # A frame passed: what u_time reads.
    def self.tick
      @frames += 1
    end

    def self.time
      @frames / 60.0
    end

    # renpy.register_shader(name, variables=..., vertex_300=..., ...).
    def self.register(name, kw)
      part = { vars: [], vertex: [], fragment: [], vfun: "", ffun: "", modern: false, defaults: {} }
      ns = name.split(".").join("_")
      all = ""
      kw.each do |k, v|
        if k.start_with?("default_")
          part[:defaults][localize(k[8..], ns)] = v
          next
        end
        # local: nested transforms draw one after the other here, so each
        # already has its own uniforms.
        next if k == "local" || k == "glsl"
        next unless v.is_a?(String)
        v = localize(v, ns)
        all += v + "\n"
        m = k.match(/\A(vertex|fragment)_(\d+|first|last)\z/)
        if !m.nil?
          at = m[2] == "first" ? -1 : (m[2] == "last" ? 1_000_000 : m[2].to_i)
          part[m[1] == "vertex" ? :vertex : :fragment].push([at, v + "\n"])
        elsif k == "variables"
          part[:vars] = v.split(";").map { |d| variable(d) }.reject { |d| d.empty? }
          part[:modern] = true if v.match?(/\b(in|out)\s+\w+\s+\w+/)
        elsif k == "vertex_functions"
          part[:vfun] = v + "\n"
        elsif k == "fragment_functions"
          part[:ffun] = v + "\n"
        else
          $stderr.puts "[RENPY-SHADER] #{name}: #{k} is not supported; left out"
        end
      end
      if kw["glsl"].is_a?(Integer)
        part[:modern] = kw["glsl"] >= 300
      elsif all.match?(OLD_WORDS)
        part[:modern] = false
      elsif all.match?(NEW_WORDS)
        part[:modern] = true
      end
      PARTS[name] = part
      PROGRAMS.clear
      $stderr.puts "[RENPY-SHADER] registered #{name}"
    end

    # u__x, a__x, v__x and l__x are the part's own: u_<part>_x.
    def self.localize(text, ns)
      %w[u a v l].each { |c| text = text.gsub(/\b#{c}__(?=\w)/, "#{c}_#{ns}_") }
      text
    end

    # A declaration on one line, `in` and `out` as attribute and varying.
    def self.variable(d)
      d.split.map { |w| w == "in" ? "attribute" : (w == "out" ? "varying" : w) }.join(" ")
    end

    # The program for a `shader` property's names over the base parts, a
    # leading "-" taking one out; nil (logged once) if a part is unknown.
    def self.program(names)
      got = PROGRAMS[names]
      return got == :bad ? nil : got unless got.nil?
      list = BASE.dup
      names.each do |n|
        if n.start_with?("-")
          list.delete(n[1..])
        elsif !list.include?(n)
          list.push(n)
        end
      end
      missing = list.reject { |n| PARTS.key?(n) }
      unless missing.empty?
        $stderr.puts "[RENPY-SHADER] #{missing.join(', ')}: no such shader registered; drawn without"
        PROGRAMS[names] = :bad
        return nil
      end
      modern = list.any? { |n| PARTS[n][:modern] }
      vertex = stage(list, :vertex, :vfun, modern)
      fragment = stage(list, :fragment, :ffun, modern)
      vars = list.flat_map { |n| PARTS[n][:vars] }.uniq
      head = modern ? "#version 300 es\n" : "#version 100\n"
      v = head + declarations(vars, vertex, fragment, false, modern) + vertex
      f = head + PRECISION + (modern ? "out vec4 fragment_color;\n" : "") +
          declarations(vars, fragment, vertex, true, modern) + fragment
      words = (vertex + fragment).scan(/[A-Za-z_]\w*/).uniq
      derived = words.select { |w| !suffix(w).nil? }
      derived.each do |w|
        v = v.gsub(/\b#{w}\b/, emitted(w))
        f = f.gsub(/\b#{w}\b/, emitted(w))
      end
      defaults = {}
      list.each { |n| defaults.merge!(PARTS[n][:defaults]) }
      PROGRAMS[names] = [v, f, CLOCKED.any? { |u| words.include?(u) }, defaults, derived]
    end

    # A name with one of SUFFIXES as the program spells it: WebGL refuses
    # two underscores in a row.
    def self.emitted(word)
      suffix(word).join("_LOCAL_")
    end

    # ["u_mask", "res"] for "u_mask__res"; nil for a plain name.
    def self.suffix(word)
      SUFFIXES.each do |s|
        return [word[0, word.size - s.size - 2], s] if word.end_with?("__" + s) && word.size > s.size + 2
      end
      nil
    end

    # One stage's functions and main(), its parts in priority order.
    def self.stage(list, key, fun, modern)
      parts = []
      list.each_with_index do |n, i|
        PARTS[n][key].each { |prio, text| parts.push([prio, i, spelled(text, PARTS[n], modern)]) }
      end
      parts.sort! { |a, b| a[0] == b[0] ? a[1] <=> b[1] : a[0] <=> b[0] }
      list.map { |n| spelled(PARTS[n][fun], PARTS[n], modern) }.join + "void main() {\n" + parts.map { |q| q[2] }.join + "}\n"
    end

    # A part's text for the program's dialect. (A part in 3.00 makes the
    # program 3.00, so only the one way is needed.)
    def self.spelled(text, part, modern)
      return text if part[:modern] || !modern
      TO_MODERN.each { |old, new| text = text.gsub(/\b#{old}\b/, new) }
      text
    end

    # The variables a stage's text names. A varying is declared on both
    # sides once either names it; an attribute only in the vertex stage.
    def self.declarations(vars, body, other, fragment, modern)
      words = body.scan(/[A-Za-z_]\w*/)
      others = other.scan(/[A-Za-z_]\w*/)
      out = ""
      vars.each do |d|
        q = d.split
        name = d.sub(/\s*\[.*\z/, "").split[-1]
        attribute = q.include?("attribute")
        varying = q.include?("varying")
        next if attribute && fragment
        next unless words.include?(name) || (varying && others.include?(name))
        if modern
          q = q.map { |w| w == "attribute" ? "in" : (w == "varying" ? (fragment ? "in" : "out") : w) }
        end
        out += q.join(" ") + ";\n"
      end
      out
    end

    # Whether a transform property is one of the program's inputs.
    def self.input?(name)
      name.start_with?("u_") || name == "mesh" || name == "gl_color_mask" ||
        name.start_with?("gl_texture_wrap") || name.start_with?("gl_texture_scaling")
    end

    # An input's value: floats, or what a sampler shows (an image's name, a
    # displayable or a Render). nil if it is neither.
    def self.value(name, v)
      if name == "mesh"
        return [2.0, 2.0] if v.nil? || v == true || v == false
        f = floats(v)
        return !f.nil? && f.size == 2 && f.all? { |n| n >= 2 } ? f : nil
      end
      return (v.is_a?(String) ? [v.start_with?("nearest") ? 0.0 : 1.0] : nil) if name.start_with?("gl_texture_scaling")
      f = floats(v)
      return f if !f.nil? || !(name.start_with?("u_") || name.start_with?("tex"))
      return (v.empty? || v.start_with?("#") ? nil : v) if v.is_a?(String)
      return v if v.is_a?(PyNative) && v.kind == :render
      PyLib.displayable?(v) ? v : nil
    end

    # A uniform's value as floats: a number, a tuple of them (or of tuples,
    # for an array), a Matrix (by columns, as GL reads one), or a colour
    # (premultiplied, as Ren'Py hands a vec4 one). nil if it is none.
    def self.floats(v)
      return [v.to_f] if v.is_a?(Numeric)
      return [v ? 1.0 : 0.0] if v == true || v == false
      if v.is_a?(Array)
        out = []
        v.each do |x|
          f = x.is_a?(String) ? nil : floats(x)
          return nil if f.nil?
          out += f
        end
        return out.empty? ? nil : out
      end
      return transposed(v.data[:m]) if v.is_a?(PyNative) && v.kind == :matrix
      return nil unless v.is_a?(String)
      c = ColorMatrix.rgba(v)
      c.nil? ? nil : [c[0] * c[3], c[1] * c[3], c[2] * c[3], c[3]]
    end

    # [vertex, fragment, uniform lines, redrawn every frame?, textures by
    # name, names with one of SUFFIXES] for Painter#shade, or nil: no shader
    # named, or one that is unknown.
    def self.effect(names, uniforms)
      return nil if names.nil? || names.empty?
      pr = program(names)
      return nil if pr.nil?
      given = pr[3].empty? ? uniforms : defaults(pr[3]).merge(uniforms)
      text = ""
      textures = {}
      given.each { |k, v| v.is_a?(Array) ? text += line(k, v) : textures[k] = v }
      pr[4].each do |w|
        base, how = suffix(w)
        v = given[base]
        text += line(emitted(w), derived(v, how)) if v.is_a?(Array) && how != "res" && how != "virtual_size"
      end
      [pr[0], pr[1], text, pr[2] || textures.any? { |_, v| PyLib.live?(v) }, textures, pr[4]]
    end

    # register_shader's default_ values; one that can be called is.
    def self.defaults(list)
      out = {}
      list.each do |name, v|
        f = default_of(name, v)
        f.nil? ? PyLib.note_once("register_shader default_#{name}: not a uniform's value; not applied") : out[name] = f
      end
      out
    end

    def self.default_of(name, v)
      f = value(name, v)
      f.nil? && !v.nil? ? value(name, Python.call_value(v, [], [], PyRef.store || {})) : f
    rescue ExprError => e
      $stderr.puts "[RENPY-SHADER] default_#{name}: #{e.message}"
      nil
    end

    def self.line(name, values)
      "#{name} #{values.join(' ')}\n"
    end

    # The names a `shader` value gives: one string or a list of them.
    def self.names(v)
      return [v] if v.is_a?(String)
      return v if v.is_a?(Array) && v.all? { |x| x.is_a?(String) }
      nil
    end

    # Whether what a `shader` value names changes with every frame.
    def self.clocked?(v)
      n = names(v)
      return false if n.nil? || n.empty?
      pr = program(n)
      !pr.nil? && pr[2]
    end

    # The uniforms the engine supplies, for an effect on a picture and its
    # textures' sizes, name => [w, h] with the picture's as tex0. A model
    # gives its own matrices (by columns) and the size of what it draws on.
    def self.standard(sh, sizes, mats = nil, size = nil)
      w, h = size || sizes["tex0"]
      sw = RGSS::Graphics.width
      sg = RGSS::Graphics.height
      out = mats.nil? ? "u_lod_bias 0\n" : "u_lod_bias -0.6\n" # config.gl_lod_bias, where halved copies are read
      mats ||= flat_matrices(w, h)
      out += "u_pixels_per_unit 1\nu_model_size #{w} #{h}\nu_viewport 0 0 #{w} #{h}\n" \
            "u_virtual_size #{sw} #{sg}\nu_drawable_size #{sw} #{sg}\n" \
            "u_time #{time}\nu_random #{rand} #{rand} #{rand} #{rand}\n"
      mats.each { |k, m| out += line(k, m) }
      sizes.each { |k, wh| out += line("res" + k[3..], wh) if k.start_with?("tex") }
      sh[5].each do |name|
        base, how = suffix(name)
        if !mats[base].nil?
          out += line(emitted(name), derived(mats[base], how))
        elsif !sizes[base].nil?
          out += line(emitted(name), sizes[base])
        end
      end
      out + sh[2]
    end

    # Pixels to clip space, the top row at y = 1.
    def self.flat_matrices(w, h)
      view = [2.0 / w, 0.0, 0.0, 0.0, 0.0, -2.0 / h, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -1.0, 1.0, 0.0, 1.0]
      { "u_transform" => view, "u_projectionview" => view, "u_projection" => view, "u_view" => IDENTITY, "u_model" => IDENTITY }
    end

    # v put through one of SUFFIXES' operations.
    def self.derived(v, how)
      case how
      when "premul" then [v[0] * v[3].to_f, v[1].to_f * v[3].to_f, v[2].to_f * v[3].to_f, v[3].to_f]
      when "inverse" then inverted(v)
      when "transpose" then transposed(v)
      when "inverse_transpose" then transposed(inverted(v))
      else v
      end
    end

    def self.transposed(m)
      (0...16).map { |i| m[i % 4 * 4 + i / 4].to_f }
    end

    # A 4x4 matrix's inverse by elimination; the identity for one without.
    def self.inverted(m)
      rows = (0...4).map { |r| (0...4).map { |c| m[r * 4 + c].to_f } + (0...4).map { |c| r == c ? 1.0 : 0.0 } }
      4.times do |c|
        p = (c...4).max_by { |r| rows[r][c].abs }
        return IDENTITY if rows[p][c] == 0.0
        rows[c], rows[p] = rows[p], rows[c]
        k = rows[c][c]
        rows[c] = rows[c].map { |x| x / k }
        4.times do |r|
          next if r == c
          f = rows[r][c]
          rows[r] = (0...8).map { |i| rows[r][i] - f * rows[c][i] }
        end
      end
      rows.flat_map { |r| r[4, 4] }
    end
  end

  class ATL
    PROPS = %w[xpos ypos xanchor yanchor xoffset yoffset alpha zoom xzoom yzoom rotate angle radius anchorangle anchorradius blur
               zpos xrotate yrotate zrotate].freeze
    CHILD_CALLS = %w[Solid Image Composite LiveComposite Transform im\.Scale im\.Flip].freeze
    # The position seen from the around point and the anchor from the
    # anchoraround point: angle in degrees clockwise from straight up.
    SPIN = %w[angle radius anchorangle anchorradius].freeze
    ANCHORS = %w[xanchor yanchor xanchoraround yanchoraround].freeze
    AROUND = %w[xaround yaround xanchoraround yanchoraround].freeze
    POLAR = (SPIN + AROUND).freeze
    # What a circular motion takes over from a step's own properties.
    PLACES = (%w[xpos ypos xanchor yanchor] + AROUND).freeze
    # True/False properties: set by a step, never interpolated.
    FLAGS = %w[rotate_pad transform_anchor zzoom crop_relative show_cancels_hide fit nearest blend].freeze
    # The size, tiling and drawing properties, whose None or absence leaves
    # the image as it is; maxsize and the corners are kept an axis each.
    PLACE = %w[xpos ypos xanchor yanchor].freeze
    # Where a camera puts what it shows.
    NOWHERE = { "xpos" => 0.0, "ypos" => 0.0, "xanchor" => [:px, 0.0], "yanchor" => [:px, 0.0], "xoffset" => 0.0, "yoffset" => 0.0 }.freeze
    # ATL.in_box's kinds by the names a save writes.
    ANCHOR_KINDS = { "px" => :px, "frac" => :frac, "both" => :both }.freeze

    START_FLAGS = { "rotate_pad" => true, "transform_anchor" => false, "zzoom" => false,
              "crop_relative" => true, "show_cancels_hide" => true, "fit" => nil,
              "nearest" => nil, "blend" => "normal" }.freeze

    LAYOUT = { "xsize" => nil, "ysize" => nil, "xmaxsize" => nil, "ymaxsize" => nil,
               "xcorner1" => nil, "ycorner1" => nil, "xcorner2" => nil, "ycorner2" => nil,
               "xpan" => nil, "ypan" => nil, "xtile" => 1, "ytile" => 1, "additive" => 0.0, "fps" => nil }.freeze
    SIZES = %w[xsize ysize xmaxsize ymaxsize].freeze
    # `blend` modes as Sprite#blend_type=; "normal" leaves it to additive.
    BLENDS = { "normal" => nil, "add" => 511, "multiply" => 8, "min" => 10, "max" => 11 }.freeze
    # gl_blend_func's colour half for each of them.
    BLEND_FUNCS = { "GL_FUNC_ADD,GL_ONE,GL_ONE_MINUS_SRC_ALPHA" => "normal", "GL_FUNC_ADD,GL_ONE,GL_ONE" => "add",
                    "GL_FUNC_ADD,GL_DST_COLOR,GL_ONE_MINUS_SRC_ALPHA" => "multiply",
                    "GL_MIN,GL_ONE,GL_ONE" => "min", "GL_MAX,GL_ONE,GL_ONE" => "max" }.freeze
    FITS = %w[contain cover fill scale-down scale-up].freeze
    # The shapes the ease*_x warpers share; easeout_x is the function
    # itself, easein_x its mirror and ease_x one half of each.
    WARP_SHAPES = %w[quad cubic quart quint expo circ back elastic bounce].freeze
    WARPERS = (%w[linear ease easein easeout] +
               %w[ease easein easeout].map { |e| WARP_SHAPES.map { |s| "#{e}_#{s}" } }.flatten).freeze
    # Frames run at 60 fps (RenpyVN#main_loop).
    FRAME = 1.0 / 60

    # Body lines [[line_no, indent, text], ...] -> [instructions,
    # [[line_no, text], ...] it could not read]. `block:` is read in line;
    # any other nested block (`contains:` ...) is unread as a whole, opener
    # and body.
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
      # The block statement just read, which a next one of its kind joins.
      prev = nil
      while i < to
        ln, indent, text = lines[i]
        i += 1
        if indent > base
          bad.push([ln, text])
          next
        end
        if text.end_with?(":") && warper?(text)
          # `linear 1.0:` over lines of properties is one long line.
          text = text[0...-1].strip
          while i < to && lines[i][1] > indent
            text += " #{lines[i][2]}" unless lines[i][2] == "pass"
            i += 1
          end
        elsif text.end_with?(":")
          j = i
          j += 1 while j < to && lines[j][1] > indent
          kind, arg = opener(text[0...-1].strip)
          if kind == :block
            parse_block(lines, i, j, out, skip, bad, vars)
            prev = nil
          elsif kind.nil?
            bad.push([ln, text])
            lines[i...j].each { |l| bad.push([l[0], l[2]]) }
            prev = nil
          else
            body = []
            parse_block(lines, i, j, body, 0, bad, vars)
            unless !prev.nil? && prev[0] == kind
              prev = [kind, kind == :on ? {} : []]
              out.push(prev)
            end
            if kind == :on
              arg.each { |e| prev[1][e] = body }
            else
              prev[1].push(kind == :choice ? [arg, body] : body)
            end
          end
          i = j
          next
        end
        prev = nil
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

    def self.warper?(text)
      head = text[/\A\w+/]
      head == "warp" || WARPERS.include?(head)
    end

    # [kind, argument] of a block opener: [:block], [:parallel], [:choice,
    # weight], [:on, event names]; nil for one not read.
    def self.opener(text)
      return [:block, nil] if text == "block"
      return [:parallel, nil] if text == "parallel"
      return [:contains, nil] if text == "contains"
      m = text.match(/\Achoice(?:\s+(\S+))?\z/)
      unless m.nil?
        return [:choice, 1.0] if m[1].nil?
        w = number(m[1])
        return w.nil? ? nil : [:choice, w.to_f]
      end
      m = text.match(/\Aon\s+(.+)\z/)
      return nil if m.nil?
      names = m[1].split(",").map(&:strip)
      names.all? { |n| n.match(/\A[A-Za-z_]\w*\z/) } ? [:on, names] : nil
    end

    def self.parse_line(text, vars = [])
      # A string line is a displayable: the image shown from here on.
      # A trailing `with <trans>` requests a child-change blend; the pure
      # ATL player has no blend handle, so swap instantly (drop the clause).
      lit = text.match(/\A("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')(?:\s+with\s+.+)?\z/)
      return [:child, Renpy.unquote(lit[1])] unless lit.nil?
      # A displayable made in line is the child too.
      return [:child, text] if text.match?(/\A(#{CHILD_CALLS.join('|')})\(.*\)\z/m)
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
      return [:function, text[8..].strip] if head == "function" && words.size >= 2
      return [:child, Renpy.literal_of(text[8..]) || text[8..].strip] if head == "contains" && words.size >= 2
      if (head == "time" || head == "delay") && words.size == 2
        # delay: how long a transition written in ATL lasts (PlayScene#atl_transition).
        v = value(words[1], vars)
        return v.nil? ? nil : [head.to_sym, v.is_a?(Array) ? v : v.to_f]
      end
      if head == "repeat" && words.size <= 2
        return [:repeat, nil] if words.size == 1
        n = number(words[1])
        return n.is_a?(Integer) && n > 0 ? [:repeat, n] : nil
      end
      if head == "warp" && words.size >= 3
        # Compiled user-warper form: `warp <name> <seconds> [props...]`.
        # The Python warper isn't callable; ATL.warp falls back to linear.
        warper = words[1]
        wt = value(words[2], vars)
        return nil if wt.nil?
        words, spin = spin_of(words, vars)
        return nil if words.nil?
        plain, knots = knots_of(words[3..], vars)
        wpairs = plain.nil? ? nil : props(plain, vars)
        return nil if wpairs.nil? || wpairs.any? { |p, _| FLAGS.include?(p) }
        return [:interp, warper, wt.is_a?(Array) ? wt : wt.to_f, wpairs, text] + turns(knots, spin)
      end
      if WARPERS.include?(head)
        t = words.size >= 2 ? value(words[1], vars) : nil
        return nil if t.nil?
        words, spin = spin_of(words, vars)
        return nil if words.nil?
        plain, knots = knots_of(words[2..], vars)
        pairs = plain.nil? ? nil : props(plain, vars)
        # The flags are set, never interpolated.
        return nil if pairs.nil? || pairs.any? { |p, _| FLAGS.include?(p) }
        return [:interp, head, t.is_a?(Array) ? t : t.to_f, pairs, text] + turns(knots, spin)
      end
      return [:pass] if text == "pass"
      return [:event, words[1]] if head == "event" && words.size == 2 && words[1].match(/\A[A-Za-z_]\w*\z/)
      if words.size == 1 && head.match(/\A[A-Za-z_]\w*\z/)
        return [:inherit, head]
      end
      words, = spin_of(words, vars)
      pairs = words.nil? ? nil : props(words, vars)
      return nil if pairs.nil?
      # Only no-op properties (subpixel): a step that sets nothing.
      pairs.empty? ? [:pass] : [:set, pairs]
    end

    # The words without `clockwise`, `counterclockwise` and `circles n`, and
    # [direction, n] when they give one; nil for a count that is not read.
    def self.spin_of(words, vars)
      out = []
      dir = nil
      circles = 0
      i = 0
      while i < words.size
        case words[i]
        when "clockwise", "counterclockwise" then dir = words[i]
        when "circles"
          circles = words[i + 1].nil? ? nil : value(words[i + 1], vars)
          return nil if circles.nil?
          i += 1
        else out.push(words[i])
        end
        i += 1
      end
      [out, dir.nil? ? nil : [dir, circles]]
    end

    # What an :interp ends in: its knots and its direction, when it has any.
    def self.turns(knots, spin)
      return knots.empty? ? [] : [knots] if spin.nil?
      [knots, spin]
    end

    # The words without `knot v`, and the knots as [[property, value], ...]
    # in their order; nil when one is no number of the property before it.
    def self.knots_of(words, vars)
      return [words, []] unless words.include?("knot")
      out = []
      knots = []
      i = 0
      while i < words.size
        if words[i] == "knot"
          pairs = out.size < 2 || words[i + 1].nil? ? nil : props([out[-2], words[i + 1]], vars)
          return nil if pairs.nil? || pairs.empty? || pairs.any? { |p, v| FLAGS.include?(p) || (v.is_a?(Array) && !%i[var expr].include?(v[0])) || v.is_a?(String) || v.nil? }
          knots.concat(pairs)
          i += 2
        else
          out.push(words[i])
          i += 1
        end
      end
      [out, knots]
    end

    # The value at k of the curve through pts, the start and end ones first
    # and last (atl.py's interpolate_spline): a Bezier curve with one or two
    # knots, Catmull-Rom with more.
    def self.spline(pts, k)
      u = 1.0 - k
      case pts.size
      when 2 then u * pts[0] + k * pts[1]
      when 3 then u * u * pts[0] + 2 * u * k * pts[1] + k * k * pts[2]
      when 4 then u * u * u * pts[0] + 3 * u * u * k * pts[1] + 3 * u * k * k * pts[2] + k * k * k * pts[3]
      else
        return pts[0] if k <= 0
        return pts.last if k >= 1
        q = [pts[1], pts[0]] + pts[2...-2] + [pts.last, pts[-2]]
        n = q.size - 3
        i = (k * n).floor
        i = n - 1 if i >= n
        t = k * n - i
        a, b, c, d = q[i, 4]
        t2 = t * t
        t3 = t2 * t
        ((2 * t2 - t3 - t) * a + (3 * t3 - 5 * t2 + 2) * b + (4 * t2 - 3 * t3 + t) * c + (t3 - t2) * d) / 2.0
      end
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

    # Words split at spaces outside brackets: "pos (0.5, 1.0)" stays two.
    def self.tokens(text)
      out = []
      buf = ""
      depth = 0
      i = 0
      while i < text.size
        c = text[i]
        depth += 1 if c == "(" || c == "["
        depth -= 1 if (c == ")" || c == "]") && depth > 0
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
        b = TRANSFORMS[name]
        unless b.nil?
          # Placement keywords (center/truecenter/...) take no value.
          pairs.push(["xpos", b[0] / 2.0], ["xanchor", b[1] / 2.0],
                     ["ypos", b[2] / 2.0], ["yanchor", b[3] / 2.0])
          i += 1
          next
        end
        arg = words[i + 1]
        return nil if arg.nil?
        if name == "matrixcolor"
          # The value runs on over each `*`.
          while words[i + 2] == "*" && !words[i + 3].nil?
            arg = "#{arg} * #{words[i + 3]}"
            i += 2
          end
          # Arguments that are not written out wait for the store and the
          # transform's own arguments (Player#matrix_of).
          pairs.push(["matrixcolor", ColorMatrix.parse(arg) || [:mexpr, arg]])
        elsif Stage::VALUES.include?(name)
          while words[i + 2] == "*" && !words[i + 3].nil?
            arg = "#{arg} * #{words[i + 3]}"
            i += 2
          end
          pairs.push([name, [:mexpr, arg]])
        elsif arg == "None" && Stage::NUMBERS.include?(name)
          pairs.push([name, 0.0])
        elsif name == "shader"
          v = ColorMatrix.literal(arg)
          names = v == :bad ? nil : Shader.names(v)
          return nil if names.nil?
          pairs.push(["shader", names])
        elsif Shader.input?(name)
          # As matrixcolor: what is not written out waits for the store.
          # A plain mesh is what a sprite's picture is drawn on anyway.
          v = ColorMatrix.literal(arg)
          f = v == :bad ? nil : Shader.value(name, v)
          pairs.push([name, f.nil? ? [:mexpr, arg] : f]) unless name == "mesh" && %w[True False None].include?(arg)
        elsif Shader::MOOT.include?(name)
          # Nothing to do.
        elsif name == "gl_blend_func" && !blend_func(arg).nil?
          pairs.push(["blend", blend_func(arg)])
        elsif name.start_with?("gl_")
          $stderr.puts "[RENPY-ATL] #{name} #{arg}: not applied"
        elsif arg == "None" && (name == "crop" || name == "rotate")
          pairs.push([name, nil])
        elsif name == "crop"
          m = arg.match(/\A\(\s*([^,\s]+)\s*,\s*([^,\s]+)\s*,\s*([^,\s]+)\s*,\s*([^,\s]+)\s*\)\z/)
          q = m.nil? ? [nil] : [m[1], m[2], m[3], m[4]].map { |c| number(c) }
          pairs.push(["crop", q.any?(&:nil?) ? [:mexpr, arg] : q])
        elsif name == "subpixel" || name == "events"
          # Sub-pixel placement only refines drawing; sprites sit on whole
          # pixels. events: a still takes none either way.
          return nil unless arg == "True" || arg == "False"
        elsif name == "nearest"
          return nil unless %w[True False None].include?(arg)
          pairs.push([name, arg == "None" ? nil : arg == "True"])
        elsif name == "blend"
          v = arg == "None" ? "normal" : arg.gsub(/\A["']|["']\z/, "")
          return nil unless BLENDS.key?(v)
          pairs.push([name, v])
        elsif name == "fit"
          v = arg == "None" ? nil : arg.gsub(/\A["']|["']\z/, "")
          return nil unless v.nil? || FITS.include?(v)
          pairs.push(["fit", v])
        elsif %w[xysize size maxsize corner1 corner2].include?(name)
          q = pair_of(arg, vars)
          return nil if q.nil?
          # size and maxsize are whole pixels.
          q = q.map { |v| v.is_a?(Float) ? v.to_i : v } if name == "size" || name == "maxsize"
          base = name == "xysize" ? "size" : name
          pairs.push(["x#{base}", q[0]], ["y#{base}", q[1]])
        elsif arg == "None" && LAYOUT.key?(name)
          pairs.push([name, LAYOUT[name]])
        elsif FLAGS.include?(name)
          return nil unless arg == "True" || arg == "False"
          pairs.push([name, arg == "True"])
        elsif %w[pos anchor align offset around anchoraround alignaround xycenter].include?(name)
          m = arg.match(/\A\(\s*([^,\s]+)\s*,\s*([^,\s]+)\s*\)\z/)
          return nil if m.nil?
          x = value(m[1], vars)
          y = value(m[2], vars)
          return nil if x.nil? || y.nil?
          if name == "align"
            pairs.push(["xpos", x], ["xanchor", x], ["ypos", y], ["yanchor", y])
          elsif name == "alignaround"
            pairs.push(["xanchor", x], ["yanchor", y], ["xaround", x], ["yaround", y],
                       ["xanchoraround", x], ["yanchoraround", y])
          elsif name == "xycenter"
            pairs.push(["xpos", x], ["xanchor", 0.5], ["ypos", y], ["yanchor", 0.5])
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
          elsif PROPS.include?(name) || AROUND.include?(name) || LAYOUT.key?(name)
            pairs.push([name, v])
          else
            return nil
          end
        end
        i += 2
      end
      # crop_relative says how the crop beside it reads.
      pairs.select { |p, _| p == "crop_relative" } + pairs.reject { |p, _| p == "crop_relative" }
    end

    # The `blend` mode a written out gl_blend_func tuple is, else nil.
    def self.blend_func(arg)
      BLEND_FUNCS[arg.scan(/GL_\w+/)[0, 3].join(",")]
    end

    # `(x, y)` as two values, nil for a None in it; `None` is a pair of
    # them. nil when it is neither.
    def self.pair_of(arg, vars)
      return [nil, nil] if arg == "None"
      m = arg.match(/\A\(\s*([^,\s]+)\s*,\s*([^,\s]+)\s*\)\z/)
      return nil if m.nil?
      out = [m[1], m[2]].map { |c| c == "None" ? nil : value(c, vars) }
      out[0].nil? && m[1] != "None" || out[1].nil? && m[2] != "None" ? nil : out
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
          if ins[0] == :repeat
            out.push([:repeat, ins[1], at[ins[2] || 0]])
          else
            out.push(ATL.map_bodies(ins) { |b| expand(b, transforms, depth) })
          end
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
      # Only numbers reach the player's properties and timings; a matrix
      # expression keeps the arguments as they were given.
      raw = env.dup
      env.keys.each do |k|
        next if env[k].is_a?(Numeric)
        if matrix_words(instrs).include?(k)
          env[k] = 0
          next
        end
        $stderr.puts "[RENPY-ATL] #{label}: parameter #{k} = #{env[k].inspect} is not a number; 0"
        env[k] = 0
      end
      instrs[1..].map { |ins| bind_value(ins, env, raw) }
    end

    # The names the instructions' unevaluated matrix expressions mention.
    def self.matrix_words(v)
      return [] unless v.is_a?(Array)
      return v[1].scan(/[A-Za-z_]\w*/) if v.size >= 2 && v[0] == :mexpr && v[1].is_a?(String)
      v.flat_map { |x| matrix_words(x) }
    end

    # A block statement with fn applied to each of its bodies; any other
    # instruction as it is.
    def self.map_bodies(ins, &fn)
      case ins[0]
      when :parallel, :contains then [ins[0], ins[1].map { |b| fn.call(b) }]
      when :choice then [:choice, ins[1].map { |w, b| [w, fn.call(b)] }]
      when :on
        h = {}
        ins[1].each { |k, b| h[k] = fn.call(b) }
        [:on, h]
      else ins
      end
    end

    # The first displayable a [:child] step shows, looking into blocks.
    def self.first_child(instrs)
      instrs.each do |ins|
        return ins if ins[0] == :child
        found = nil
        map_bodies(ins) { |b| found ||= first_child(b) }
        return found unless found.nil?
      end
      nil
    end

    # The instructions an image comes to rest by, for a static draw: a
    # parallel's bodies in turn, a choice's first, an `on`'s show handler.
    def self.resting(instrs)
      out = []
      instrs.each do |ins|
        case ins[0]
        when :parallel then ins[1].each { |b| out.concat(resting(b)) }
        when :choice then out.concat(resting(ins[1][0][1])) unless ins[1].empty?
        when :on then out.concat(resting(ins[1]["show"] || ins[1]["start"] || []))
        else out.push(ins)
        end
      end
      out
    end

    # Seeds the RNG `choice` picks with; nil goes back to Kernel#rand.
    def self.seed(n)
      @rng = n.nil? ? nil : Random.new(n)
    end

    def self.random
      @rng.nil? ? rand : @rng.rand
    end

    # A body of [[weight, body], ...] picked by weight.
    def self.pick(choices)
      total = 0.0
      choices.each { |w, _| total += w }
      r = random * total
      choices.each do |w, b|
        return b if r < w
        r -= w
      end
      choices.last[1]
    end

    # The handler an event runs: its name, else the name less its first
    # `_` part (selected_hover -> hover); nil when none is there.
    def self.handler_for(handlers, ev)
      while !ev.nil? && !ev.empty?
        return ev if handlers.key?(ev)
        ev = ev.partition("_")[2]
      end
      nil
    end

    # Whether a pass over instrs takes time, so a repeat over it cannot spin.
    def self.timed?(instrs)
      instrs.any? do |i|
        case i[0]
        when :pause, :time then i[1].is_a?(Numeric) && i[1] > 0
        when :interp then i[2].is_a?(Numeric) && i[2] > 0
        when :parallel then i[1].any? { |b| timed?(b) }
        when :choice then !i[1].empty? && i[1].all? { |_, b| timed?(b) }
        when :on, :function then true
        else false
        end
      end
    end

    # What a function left on its Transform as property pairs: the numbers
    # it changed, with pos / anchor / align / offset / around spelled out.
    def self.function_pairs(props, given)
      out = []
      props.each do |k, v|
        next if given[k] == v
        if %w[pos anchor offset around anchoraround].include?(k) && v.is_a?(Array) && v.size == 2
          out.push(["x#{k}", v[0]], ["y#{k}", v[1]])
        elsif k == "align" && v.is_a?(Array) && v.size == 2
          out.push(["xpos", v[0]], ["xanchor", v[0]], ["ypos", v[1]], ["yanchor", v[1]])
        elsif (k == "xalign" || k == "yalign") && v.is_a?(Numeric)
          out.push(["#{k[0]}pos", v], ["#{k[0]}anchor", v])
        elsif (k == "xysize" || k == "size") && v.is_a?(Array) && v.size == 2
          out.push(["xsize", v[0]], ["ysize", v[1]])
        elsif (PROPS.include?(k) || POLAR.include?(k) || LAYOUT.key?(k)) && v.is_a?(Numeric)
          out.push([k, v])
        end
      end
      out.select { |_, v| v.is_a?(Numeric) }
    end

    # A Transform object's properties (values, not source) as instructions;
    # its function runs as a `function` statement does.
    def self.object_instrs(props, label)
      pairs = []
      out = []
      props.each do |k, v|
        next if v.nil?
        if k == "function"
          out.push([:function, v])
          next
        end
        got = object_pairs(k, v)
        got.nil? ? $stderr.puts("[RENPY-ATL] #{label}: #{k}=#{Expr.repr(v)}: not applied") : pairs.concat(got)
      end
      pairs.empty? ? out : [[:set, pairs]] + out
    end

    def self.object_pairs(k, v)
      if k == "matrixcolor"
        return v.is_a?(PyNative) && v.kind == :matrix ? [[k, v.data[:m]]] : nil
      end
      if Stage::VALUES.include?(k)
        got = Stage.value(k, v)
        return got == :bad ? nil : [[k, [:value, got]]]
      end
      if k == "shader"
        names = Shader.names(v)
        return names.nil? ? nil : [[k, names]]
      end
      if Shader.input?(k)
        f = Shader.value(k, v)
        return f.nil? ? nil : [[k, f]]
      end
      props([k, literal(v)])
    end

    # A value as ATL writes it.
    def self.literal(v)
      case v
      when nil then "None"
      when true then "True"
      when false then "False"
      when Array then "(#{v.map { |x| literal(x) }.join(', ')})"
      when String then v.inspect
      # A tiny Float would print with an exponent, which number does not read.
      when Float then v.abs < 0.0001 ? "0.0" : v.to_s
      else v.to_s
      end
    end

    # A fresh run through one instruction list: its step, time into that
    # step, an interpolation's [from, to], repeat counts and nested runs.
    def self.thread
      { pc: 0, t: 0.0, to: nil, counts: {}, clock: 0.0 }
    end

    def self.bind_value(v, env, raw = nil)
      if v.is_a?(Hash)
        h = {}
        v.each { |k, x| h[k] = bind_value(x, env, raw) }
        return h
      end
      return v unless v.is_a?(Array)
      return [:mexpr, v[1], raw || env] if v.size == 2 && v[0] == :mexpr
      return env[v[1]] if v.size == 2 && v[0] == :var
      if v.size == 2 && v[0] == :expr
        r = Expr.value(v[1], env)
        return r.is_a?(Numeric) ? r : 0
      end
      v.map { |x| bind_value(x, env, raw) }
    end

    # Warped progress for t in 0..1 (Ren'Py's warpers.py).
    def self.warp(name, t)
      case name
      when "ease" then 0.5 - Math.cos(Math::PI * t) / 2.0
      when "easein" then Math.cos((1.0 - t) * Math::PI / 2.0)
      when "easeout" then 1.0 - Math.cos(t * Math::PI / 2.0)
      else
        kind, shape = name.to_s.split("_", 2)
        return t if shape.nil? || !WARP_SHAPES.include?(shape)
        case kind
        when "easeout" then ease_shape(shape, t)
        when "easein" then 1.0 - ease_shape(shape, 1.0 - t)
        else t < 0.5 ? ease_shape(shape, t * 2.0) / 2.0 : 1.0 - ease_shape(shape, (1.0 - t) * 2.0) / 2.0
        end
      end
    end

    # The easeout_* warpers of Ren'Py's common/000atl.rpy.
    def self.ease_shape(shape, t)
      case shape
      when "quad" then t * t
      when "cubic" then t * t * t
      when "quart" then t * t * t * t
      when "quint" then t * t * t * t * t
      when "expo" then 2.0**(10.0 * (t - 1.0))
      when "circ" then 1.0 - Math.sqrt(t * t > 1.0 ? 0.0 : 1.0 - t * t)
      when "back" then t * t * (2.7015 * t - 1.7015)
      when "elastic" then -(2.0**(-10.0 * (1.0 - t))) * Math.sin((1.0 - t - 0.075) * 2.0 * Math::PI / 0.3)
      else 1.0 - bounce_in(1.0 - t)
      end
    end

    # easein_bounce: four ever lower hops onto 1.
    def self.bounce_in(t)
      s = 7.5625
      return s * t * t if t < 1.0 / 2.75
      mid, half = t < 2.0 / 2.75 ? [1.5, 0.5] : (t < 2.5 / 2.75 ? [2.25, 0.25] : [2.625, 0.125])
      d = t - mid / 2.75
      1.0 + s * (d * d - (half / 2.75) * (half / 2.75))
    end

    # label names the log lines ("eileen slide"). The state starts where
    # the built-in transform `from` puts the image, unzoomed
    # and opaque; positions and anchors are kept in pixels. event is the
    # one an `on` sees first: show, or replace for a tag already shown.
    def initialize(instrs, label, scr_w, scr_h, img_w, img_h, from = "topleft", event = "show")
      @instrs = instrs
      @label = label
      @dims = { "xpos" => scr_w, "ypos" => scr_h, "xanchor" => img_w, "yanchor" => img_h,
                "xsize" => scr_w, "ysize" => scr_h, "xaround" => scr_w, "yaround" => scr_h, "radius" => scr_w < scr_h ? scr_w : scr_h,
                "xanchoraround" => img_w, "yanchoraround" => img_h }
      b = TRANSFORMS[from]
      @state = { "xpos" => scr_w * b[0] / 2.0, "xanchor" => img_w * b[1] / 2.0,
                 "ypos" => scr_h * b[2] / 2.0, "yanchor" => img_h * b[3] / 2.0,
                 "xoffset" => 0.0, "yoffset" => 0.0, "alpha" => 1.0, "zoom" => 1.0,
                 "xzoom" => 1.0, "yzoom" => 1.0, "rotate" => 0.0,
                 "xaround" => 0.0, "yaround" => 0.0, "blur" => 0.0,
                 "xanchoraround" => img_w * 0.5, "yanchoraround" => img_h * 0.5,
                 "zpos" => 0.0, "xrotate" => 0.0, "yrotate" => 0.0, "zrotate" => 0.0 }.merge(LAYOUT)
      # Per part (vector): the angle set last, for a radius of 0, and the sign
      # of the radius (transform.py's last_angle and radius_sign).
      @last_angle = { px: 0.0, frac: 0.0 }
      @radius_sign = {}
      # The `contains` blocks a step put in the child's place.
      @contains = nil
      @contained = 0
      @img = [img_w, img_h]
      # The child's size now: the image's, or the box a Nest gives.
      @child_box = @img
      @scr = [scr_w, scr_h]
      # Rotation and crop reach the sprite only once a step names them, so
      # a plain transform leaves the sprite's own angle and src_rect alone.
      @rotates = false
      @crop = nil
      # matrixcolor: nil until a step sets one.
      @matrix = nil
      # shader: its part names, nil until a step names some; and its uniforms.
      @shader = nil
      @uniforms = {}
      # The Stage::VALUES set.
      @space = {}
      @first = @state.dup
      @flags = START_FLAGS.dup
      # The rotated image's own [degrees, rotate_pad] (base_rotate), nil: none.
      @base = nil
      # Properties a step wrote (a wrapping transform inherits the rest),
      # and the pixels of an anchor that are no fraction of the image.
      @set = {}
      @anchor_px = {}
      # The ones it has from the image's transform before it (take).
      @carried = {}
      @elapsed = 0.0
      # Seconds given but not yet played, below 0 for played ahead (fps).
      @late = 0.0
      # The displayable a [:child] step showed last, and how many it has.
      @child = nil
      @children = 0
      @taken = 0
      @top = ATL.thread
      # Events the next advance hands to the `on` statements it runs.
      @events = [event]
      # A hide or replaced handler is still playing (the image stays).
      @hide_busy = false
      @done = false
    end

    # Hands an event to the running `on` statements; true when a hide or
    # replaced handler now plays, so the image stays until it ends.
    def event(name)
      return false if @done
      @events.push(name)
      advance(0.0)
      @hide_busy
    end

    def hiding?
      @hide_busy
    end

    def done?
      @done
    end

    attr_reader :child, :children, :elapsed, :matrix
    attr_reader :shader, :uniforms

    # The bodies of the `contains` blocks a step ran since the last call.
    def take_contains
      return nil if @contained == @children || @contains.nil?
      @contained = @children
      @contains
    end

    # Whether `contains` blocks stand in the child's place now.
    def contains?
      !@contains.nil?
    end

    # The size a child that fills what it is given has in w x h.
    def room(w = @scr[0], h = @scr[1])
      [@state["xsize"] || w, @state["ysize"] || h].map { |v| [v.round, 1].max }
    end

    # The displayable a step showed since the last call, else nil.
    def take_child
      return nil if @taken == @children
      @taken = @children
      @child
    end

    # A property value in pixels (Float) or as is for alpha/zoom.
    def resolve(prop, v)
      return corner_px(prop, v) if prop.include?("corner")
      return v if v.nil?
      total = @dims[prop]
      return v.to_f if total.nil? || v.is_a?(Integer)
      v * total
    end

    # Advances dt seconds; returns self.
    def advance(dt)
      left = due(dt)
      @elapsed += left unless @done
      @hide_busy = false
      until @done
        r = run(@instrs, @top, left)
        break if r.nil?
        if r.is_a?(Array)
          # Raised past every `on`: Ren'Py drops it and plays on.
          $stderr.puts "[RENPY-ATL] #{@label}: event #{r[1]} has no handler"
          left = r[2]
          next
        end
        finish
      end
      @events = []
      self
    end

    # The seconds to play now: with `fps` time moves in whole frames of it,
    # each from half a frame before (adjust_for_fps).
    def due(dt)
      total = @late + dt
      fps = @state["fps"]
      left = total
      left = ATL.frame_time(@elapsed + total, fps) - @elapsed unless fps.nil? || fps <= 0
      left = 0.0 if left < 0
      @late = total - left
      left
    end

    # t at the nearest of fps frames a second.
    def self.frame_time(t, fps)
      step = 1.0 / fps
      (t / step + 0.5).floor * step
    end

    # Runs th through instrs for left seconds: the time left over when the
    # list ends, nil when a step waits on with it all spent, or [:event,
    # name, time left] for an event statement no `on` below took.
    # th[:clock] is the time the block has run; a `time` ahead bounds what
    # the steps before it may spend, then control jumps past it.
    def run(instrs, th, left)
      while true
        j = th[:pc]
        j += 1 while j < instrs.size && instrs[j][0] != :time
        timed = j < instrs.size
        budget = timed ? [instrs[j][1] - th[:clock], 0.0].max : left
        spend = budget < left ? budget : left
        r = run_steps(instrs, th, spend, timed ? j : instrs.size)
        if r.is_a?(Array)
          th[:clock] = r[0] == :again ? 0.0 : th[:clock] + spend - r[2]
          rest = r[r.size - 1] + left - spend
          return [:event, r[1], rest] if r[0] == :event
          left = rest
          next
        end
        unless timed
          th[:clock] += left - (r || 0.0)
          return r
        end
        th[:clock] += spend
        left -= spend
        return nil if spend < budget
        next_step(th)
        th[:pc] = j + 1
      end
    end

    # run's steps before index stop, without the `time` bookkeeping;
    # [:again, time left] when a repeat went back to the block's start.
    def run_steps(instrs, th, left, stop)
      while true
        ins = th[:pc] < stop ? instrs[th[:pc]] : nil
        return left if ins.nil?
        case ins[0]
        when :set
          # Circular placement reads what the whole step set, as a motion
          # that takes no time.
          pairs = ins[1]
          if pairs.any? { |p, _| SPIN.include?(p) }
            flags, pairs = pairs.partition { |p, _| FLAGS.include?(p) }
            start_interp([:interp, nil, 0.0, pairs, nil], th)
            step_interp(th, 1.0)
            th[:to] = nil
            pairs = flags
          end
          pairs.each do |p, v|
            if p == "crop"
              v = crop_of(v)
              @crop = v.nil? ? nil : crop_px(v)
            elsif p == "rotate" && v.nil?
              @rotates = false
              @state[p] = 0.0
            elsif p == "matrixcolor"
              @matrix = matrix_of(v)[0]
            elsif p == "shader"
              @shader = v
            elsif Stage::VALUES.include?(p)
              set_space(p, space_of(p, v))
            elsif Shader.input?(p)
              @uniforms[p] = uniform_of(p, v)
            elsif FLAGS.include?(p)
              @flags[p] = v
            else
              set_prop(p, v)
            end
          end
          th[:pc] += 1
        when :child
          @child = ins[1]
          @contains = nil
          @children += 1
          th[:pc] += 1
        when :contains
          @contains = ins[1]
          @child_box = room
          @base = nil
          @children += 1
          th[:pc] += 1
        when :function
          th[:fn] ||= [0.0, 0.0]
          wait = th[:fn][1]
          if left < wait
            th[:fn] = [th[:fn][0] + left, wait - left]
            return nil
          end
          left -= wait
          again = call_function(ins[1], th[:fn][0] + wait)
          if again.nil?
            th[:fn] = nil
            th[:pc] += 1
          else
            th[:fn] = [th[:fn][0] + wait, again < FRAME ? FRAME : again]
          end
        when :pause
          need = ins[1] - th[:t]
          if left < need
            th[:t] += left
            return nil
          end
          left -= need
          next_step(th)
        when :interp
          start_interp(ins, th) if th[:to].nil?
          need = ins[2] - th[:t]
          if left < need
            th[:t] += left
            step_interp(th, ATL.warp(ins[1], th[:t] / ins[2]))
            return nil
          end
          left -= need
          step_interp(th, 1.0)
          next_step(th)
        when :repeat
          n = (th[:counts][th[:pc]] || 0) + 1
          th[:counts][th[:pc]] = n
          # A repeat over nothing that takes time would spin within one
          # frame, so it ends its block instead.
          back = ins[2] || 0
          if ATL.timed?(instrs[back...th[:pc]]) && (ins[1].nil? || n < ins[1])
            # Inner repeats count afresh on each pass.
            (back...th[:pc]).each { |k| th[:counts].delete(k) }
            th[:pc] = back
            return [:again, left]
          else
            th[:pc] += 1
          end
        when :parallel, :choice
          if th[:subs].nil?
            bodies = ins[0] == :parallel ? ins[1] : [ATL.pick(ins[1])]
            th[:subs] = bodies.map { |b| [b, ATL.thread] }
          end
          r = run_subs(th[:subs], left)
          return r unless r.is_a?(Numeric)
          left = r
          next_step(th)
        when :on
          return run_on(ins[1], th, left)
        when :event
          th[:pc] += 1
          return [:event, ins[1], left]
        else
          th[:pc] += 1
        end
      end
    end

    # Top-left [x, y], opacity 0..255, zoom, rotate (degrees clockwise, nil
    # until set) and crop ([x, y, w, h] pixels or nil) for an RGSS::Sprite:
    # zoom scales the image from its top-left, a rotated one turns and
    # scales about its centre (PlayScene#turn).
    def sprite
      z = @state["zoom"]
      flip = mirror_y
      turned = turns? || !@base.nil? || flip
      cx, cy, _, deg = placement
      pw, ph = picture
      hw = turned ? pw / 2.0 : pw * zoom_x / 2.0
      hh = turned ? ph / 2.0 : ph * zoom_y / 2.0
      crop = crop_box
      # A source rectangle without an area would show the whole picture.
      alpha = !crop.nil? && (pw < 1 || ph < 1) ? 0 : (@state["alpha"] * 255).round
      [(cx - hw).round, (cy - hh).round,
       [[alpha, 0].max, 255].min, z,
       turned ? deg + (flip ? 180.0 : 0.0) : nil, crop]
    end

    # The image once tiled and panned: a panned axis is one image long.
    def tiled
      w, h = @child_box
      [@state["xpan"].nil? ? w * tiles("xtile") : w, @state["ypan"].nil? ? h * tiles("ytile") : h]
    end

    # What of it is shown, [x, y, w, h] in pixels: crop, else the box
    # between the corners; nil for all.
    def crop_box
      return @crop unless @crop.nil?
      x1, y1, x2, y2 = %w[xcorner1 ycorner1 xcorner2 ycorner2].map { |p| @state[p] }
      return nil if x1.nil? || y1.nil? || x2.nil? || y2.nil?
      x1, x2 = [x1, x2].minmax.map { |v| v.round }
      y1, y2 = [y1, y2].minmax.map { |v| v.round }
      [x1, y1, x2 - x1, y2 - y1]
    end

    # The size of the picture the sprite shows, before size and zoom.
    def picture
      c = crop_box
      c.nil? ? tiled : [c[2], c[3]]
    end

    # xtile, ytile, xpan and ypan as [w, h, [[x, y], ...]]: the picture's
    # size and where copies of the image go on it; nil without any.
    def layout
      px = @state["xpan"]
      py = @state["ypan"]
      nx = tiles("xtile")
      ny = tiles("ytile")
      return nil if px.nil? && py.nil? && nx == 1 && ny == 1
      w, h = tiled
      xs = starts(px, nx, @child_box[0])
      ys = starts(py, ny, @child_box[1])
      [w, h, ys.flat_map { |y| xs.map { |x| [x, y] } }]
    end

    # What xsize / ysize / maxsize and `fit` scale the image by, per axis
    # (accelerator.pyx's size_zoom_rotate).
    def size_scale
      fit = @flags["fit"]
      sx, sy, mx, my = SIZES.map { |p| @state[p] }
      return [1.0, 1.0] if fit.nil? && sx.nil? && sy.nil? && (mx.nil? || my.nil?)
      w, h = child_size
      return [1.0, 1.0] if w <= 0 || h <= 0
      scale = []
      scale.push(sx / w.to_f) unless sx.nil?
      scale.push(sy / h.to_f) unless sy.nil?
      scale = [@dims["xpos"] / w.to_f, @dims["ypos"] / h.to_f] if scale.empty? && !fit.nil?
      mul = mx.nil? || my.nil? ? nil : [mx / w.to_f, my / h.to_f].min
      unless scale.empty?
        case fit
        when "scale-up" then mul = [1.0, scale.max].max
        when "scale-down" then mul = [1.0, scale.min].min
        when "contain" then mul = scale.min
        when "cover" then mul = scale.max
        end
      end
      return [mul, mul] unless mul.nil?
      [sx.nil? ? 1.0 : sx / w.to_f, sy.nil? ? 1.0 : sy / h.to_f]
    end

    # Sprite#blend_type=: that of `blend`, else 256 and up for the share of
    # additive blending `additive` gives.
    def self.blend_type(own, additive)
      return own unless own.nil?
      share = (additive * 255).round
      share <= 0 ? 0 : 256 + (share > 255 ? 255 : share)
    end

    def blend_type
      ATL.blend_type(blend_mode, @state["additive"])
    end

    # The Sprite#blend_type= of `blend`, nil for "normal".
    def blend_mode
      BLENDS[@flags["blend"]]
    end

    def additive
      @state["additive"]
    end

    # nil leaves it to config.nearest_neighbor.
    def nearest
      @flags["nearest"]
    end

    # Whether showing the tag again removes this image while it is hiding.
    def cancels_hide?
      @flags["show_cancels_hide"]
    end

    def blur
      @state["blur"]
    end

    # The scale per axis, zoom times xzoom / yzoom and the size's, without
    # its sign.
    def zoom_x
      (@state["zoom"] * @state["xzoom"]).abs * size_scale[0]
    end

    def zoom_y
      (@state["zoom"] * @state["yzoom"]).abs * size_scale[1]
    end

    # A negative yzoom flips the image upside down: sprite turns it half
    # round, which also swaps left and right, so mirror? undoes that.
    def mirror_y
      @state["zoom"] * @state["yzoom"] < 0
    end

    # Whether the sprite is drawn mirrored left to right.
    def mirror?
      (@state["zoom"] * @state["xzoom"] < 0) != mirror_y
    end

    # [centre x, centre y, zoom, rotate degrees clockwise, alpha] of the
    # child on screen: the anchor places the box the child is drawn in
    # (extent), the child turned about its centre in the box's middle. A
    # rotated image is a child the size of its own box, and the angles add
    # up, as Ren'Py's nested Transforms do.
    def placement
      cw, ch = child_size
      bw, bh = extent(cw, ch)
      return [bw / 2.0, bh / 2.0, @state["zoom"], @base.nil? ? 0.0 : @base[0], @state["alpha"]] if camera?
      ax, ay = anchor_raw(cw, ch)
      [@state["xpos"] - ATL.in_box(ax, bw) + bw / 2.0 + @state["xoffset"],
       @state["ypos"] - ATL.in_box(ay, bh) + bh / 2.0 + @state["yoffset"],
       @state["zoom"], angle + (@base.nil? ? 0.0 : @base[0]), @state["alpha"]]
    end

    # The picture as this transform's child: a rotated image is its box.
    def child_size
      return picture if @base.nil?
      Renpy.rotate_extent(@img[0], @img[1], @base[0], @base[1])
    end

    # The box a cw x ch child is drawn in: zoomed, then the rotate_pad
    # square or, with rotate_pad False, the turned child's bounding box.
    def extent(cw, ch)
      return [cw * zoom_x, ch * zoom_y] unless turns?
      Renpy.rotate_extent(cw * zoom_x, ch * zoom_y, @state["rotate"], @flags["rotate_pad"])
    end

    # The anchor per axis as in_box reads it. With
    # transform_anchor it is a point of the child, zoomed and turned about
    # the child's centre into the box (accelerator.pyx's reverse matrix).
    def anchor_raw(cw, ch)
      raw = [anchor_of("xanchor", 0), anchor_of("yanchor", 1)]
      return raw unless @flags["transform_anchor"]
      bw, bh = extent(cw, ch)
      ax = ATL.in_box(raw[0], cw) - cw / 2.0
      ay = ATL.in_box(raw[1], ch) - ch / 2.0
      ax *= @state["zoom"] * @state["xzoom"] < 0 ? -zoom_x : zoom_x
      ay *= @state["zoom"] * @state["yzoom"] < 0 ? -zoom_y : zoom_y
      r = angle * Math::PI / 180.0
      c = Math.cos(r)
      s = Math.sin(r)
      [[:px, ax * c - ay * s + bw / 2.0], [:px, ax * s + ay * c + bh / 2.0]]
    end

    # For a transform wrapped by another (layer transforms): the placement
    # properties a step set, nil for the ones the wrapper inherits, and the
    # offsets, which add up.
    def placed(cw, ch)
      return NOWHERE.dup if camera?
      ax, ay = anchor_raw(cw, ch)
      tfa = @flags["transform_anchor"]
      { "xpos" => @set["xpos"] ? @state["xpos"] : nil, "ypos" => @set["ypos"] ? @state["ypos"] : nil,
        "xanchor" => @set["xanchor"] || tfa ? ax : nil, "yanchor" => @set["yanchor"] || tfa ? ay : nil,
        "xoffset" => @state["xoffset"], "yoffset" => @state["yoffset"] }
    end

    # The placement properties it has from before it, for the ones neither
    # it nor a transform inside it sets.
    def carried
      @carried
    end

    # What Ren'Py's take_state hands the transform shown next on the image:
    # all this one set, and at, where it (and those inside it) placed it.
    def kept(at)
      st = {}
      @state.each { |p, v| st[p] = v unless PLACE.include?(p) || v == @first[p] }
      own = {}
      PLACE.each_with_index do |p, i|
        # Its own anchor as set, not yet turned with transform_anchor.
        v = i >= 2 && @set[p] ? anchor_of(p, i - 2) : (camera? ? (@set[p] ? @state[p] : @carried[p]) : at[p])
        own[p] = v.is_a?(Array) ? [v[0].to_s] + v[1..] : v unless v.nil?
      end
      out = { "at" => own }
      out["state"] = st unless st.empty?
      flags = @flags.reject { |p, v| v == START_FLAGS[p] }
      out["flags"] = flags unless flags.empty?
      out["rotates"] = true if @rotates
      { "crop" => @crop, "matrix" => @matrix, "shader" => @shader, "uniforms" => @uniforms, "space" => @space }.each do |k, v|
        out[k] = v unless v.nil? || v == {}
      end
      out
    end

    # place: only where it is, over what it took before.
    def take(kept, place = false)
      kept["at"].each do |p, v|
        @carried[p] = v.is_a?(Array) ? [ANCHOR_KINDS[v[0]]] + v[1..] : v
        put_place(p, @carried[p])
      end
      return self if place
      (kept["state"] || {}).each { |p, v| @state[p] = v }
      (kept["flags"] || {}).each { |p, v| @flags[p] = v }
      @rotates = true if kept["rotates"]
      @crop = kept["crop"]
      @matrix = kept["matrix"]
      @shader = kept["shader"]
      @uniforms = (kept["uniforms"] || {}).dup
      @space = (kept["space"] || {}).dup
      self
    end

    # The built-in transform `name` as kept gives a transform.
    def self.kept_place(name, scr_w, scr_h)
      b = TRANSFORMS[name]
      { "at" => { "xpos" => scr_w * b[0] / 2.0, "ypos" => scr_h * b[2] / 2.0,
                  "xanchor" => ["frac", b[1] / 2.0], "yanchor" => ["frac", b[3] / 2.0] } }
    end

    # Whether kept only says where the image is.
    def self.only_place?(kept)
      kept.size == 1
    end

    # Takes what no step set of a placement (placed) from the transform
    # inside this one.
    def inherit(at)
      PLACE.each { |p| put_place(p, at[p]) unless @set[p] || at[p].nil? }
    end

    def put_place(p, v)
      return @state[p] = v unless v.is_a?(Array)
      @anchor_px[p] = v[0] == :frac ? nil : v[1]
      @state[p] = ATL.in_box(v, @img[p == "xanchor" ? 0 : 1])
    end

    def child_box(w, h)
      @child_box = [w, h]
    end

    def screen
      @scr
    end

    def signed_zoom
      [@state["zoom"] * @state["xzoom"] < 0 ? -zoom_x : zoom_x, @state["zoom"] * @state["yzoom"] < 0 ? -zoom_y : zoom_y]
    end

    def zoom
      @state["zoom"]
    end

    # As Nest#groups.
    def groups
      [[self]]
    end

    def alpha
      @state["alpha"]
    end

    # Degrees this transform turns its child by; 0 until a step sets it.
    def angle
      turns? ? @state["rotate"] : 0.0
    end

    # A camera's own `rotate` turns what it sees.
    def turns?
      @rotates && !camera?
    end

    # Whether `perspective` makes this the camera of its child, whose place
    # then moves the view and not the image.
    def camera?
      v = @space["perspective"]
      !v.nil? && v != false
    end

    # Where the corner of a cw x ch child that a crop, a flip and a turn move
    # is in the box: Ren'Py turns in 3D about it (RenderTransform's xo, yo).
    def corner(cw, ch)
      zx, zy = signed_zoom
      if turns?
        bw, bh = extent(cw, ch)
        r = angle * Math::PI / 180.0
        x = cw * zx / 2.0
        y = ch * zy / 2.0
        return [bw / 2.0 - x * Math.cos(r) + y * Math.sin(r), bh / 2.0 - x * Math.sin(r) - y * Math.cos(r)]
      end
      l, t = crop_box || [0, 0]
      [(zx < 0 ? -zx * cw : 0.0) - l * zx, (zy < 0 ? -zy * ch : 0.0) - t * zy]
    end

    # The child is an image already turned by deg in its own box (rotate_pad
    # pad), as a rotated image Transform shows it.
    def base_rotate(deg, pad = true)
      @base = [deg.to_f, pad]
    end

    # A raw anchor ([:frac, f], [:px, v] or [:both, v, f]) in pixels of a box
    # size wide.
    def self.in_box(raw, size)
      case raw[0]
      when :px then raw[1]
      when :both then raw[1] + raw[2] * size
      else raw[1] * size
      end
    end

    private

    def tiles(p)
      n = @state[p].to_i
      n < 1 ? 1 : n
    end

    # Where the images of n tiles start along an axis size long, turned by
    # pan degrees of a round trip.
    def starts(pan, n, size)
      at = (0...n).map { |i| i * size }
      return at if pan.nil?
      off = (size * (pan % 360) / 360.0).round
      out = at.map { |v| v - off } + at.map { |v| v + size - off }
      out.uniq.select { |v| v > -size && v < size }
    end

    def corner_px(prop, v)
      return v if v.nil?
      v.is_a?(Float) && @flags["crop_relative"] ? v * tiled[prop.start_with?("x") ? 0 : 1] : v.to_f
    end

    # The vector polar placement turns: of the position (:pos), or of the
    # anchor's pixels (:px) or fraction (:frac).
    def vector(part)
      return [@state["xpos"] - @state["xaround"], @state["ypos"] - @state["yaround"]] if part == :pos
      [0, 1].map { |i| anchor_part(ANCHORS[i], i, part) - anchor_part(ANCHORS[i + 2], i, part) }
    end

    def anchor_part(p, i, part)
      px = @anchor_px[p] || 0.0
      return px if part == :px
      @img[i] == 0 ? 0.0 : (@state[p] - px) / @img[i]
    end

    def polar_radius(part)
      x, y = vector(part)
      Math.sqrt(x * x + y * y) * (@radius_sign[part] || 1)
    end

    def polar_angle(part)
      x, y = vector(part)
      return @last_angle[part] if Math.sqrt(x * x + y * y) < 0.001 && !@last_angle[part].nil?
      a = Math.atan2(x, -y) * 180.0 / Math::PI
      a += 180 if (@radius_sign[part] || 1) < 0
      a % 360.0
    end

    def turn_to(part, angle)
      r = polar_radius(part)
      @last_angle[part] = angle % 360.0
      put_polar(part, angle, r)
    end

    def reach_to(part, radius)
      a = polar_angle(part)
      put_polar(part, a, radius)
      @radius_sign[part] = radius < 0 ? -1 : 1 unless radius == 0
    end

    # A radius below 0 lies the other way.
    def put_polar(part, angle, radius)
      a = angle * Math::PI / 180.0
      d = [radius * Math.sin(a), -radius * Math.cos(a)]
      2.times do |i|
        if part == :pos
          p = %w[xpos ypos][i]
          @state[p] = @state[%w[xaround yaround][i]] + d[i]
        else
          p = ANCHORS[i]
          px = part == :px ? anchor_part(ANCHORS[i + 2], i, :px) + d[i] : @anchor_px[p] || 0.0
          frac = part == :px ? anchor_part(p, i, :frac) : anchor_part(ANCHORS[i + 2], i, :frac) + d[i]
          @state[p] = px + frac * @img[i]
          @anchor_px[p] = px
        end
        @set[p] = true
      end
    end

    # One property as a step sets it. An anchor's radius is pixels or a
    # fraction, and its angle turns both.
    def set_prop(p, v)
      case p
      when "angle" then turn_to(:pos, v.to_f)
      when "radius" then reach_to(:pos, resolve(p, v))
      when "anchorangle" then %i[px frac].each { |part| turn_to(part, v.to_f) }
      when "anchorradius" then radii(p, v).each { |part, r| reach_to(part, r) }
      else
        note_set(p, v)
        @state[p] = resolve(p, v)
      end
    end

    # An angle or radius property's value for each part it sets.
    def radii(p, v)
      case p
      when "angle" then { pos: v.to_f }
      when "radius" then { pos: resolve(p, v) }
      when "anchorangle" then { px: v.to_f, frac: v.to_f }
      else { px: v.is_a?(Integer) ? v.to_f : 0.0, frac: v.is_a?(Integer) ? 0.0 : v.to_f }
      end
    end

    # The properties a `function` statement's Transform starts with:
    # positions in pixels, anchors as fractions of the image.
    def function_props
      h = {}
      (PROPS - POLAR + LAYOUT.keys).each { |p| h[p] = @state[p] }
      h["angle"] = polar_angle(:pos)
      h["radius"] = polar_radius(:pos)
      %w[xpos ypos].each { |p| h[p] = @state[p].round }
      2.times { |i| h[%w[xanchor yanchor][i]] = anchor_of(%w[xanchor yanchor][i], i)[1] }
      h
    end

    # fn(trans, st, at) of a `function` statement: what it set on trans
    # becomes the state, and the seconds until it wants calling again are
    # returned (nil: the statement is over).
    def call_function(src, st)
      store = PyRef.store || {}
      given = function_props
      t = PyLib.disp("Transform", { child: nil, props: given.dup })
      fn = src.is_a?(String) ? Expr.value(src, store) : src
      src = "of a Transform" unless src.is_a?(String)
      r = Python.call_value(fn, [t, st, @elapsed], [], store)
      pairs = ATL.function_pairs(t.data[:props], given)
      pairs.each { |p, v| set_prop(p, v) }
      Stage::VALUES.each do |p|
        v = t.data[:props][p]
        next if v == given[p]
        got = Stage.value(p, v)
        got == :bad ? $stderr.puts("[RENPY-ATL] #{@label}: function #{src}: #{p} is no value for it; not applied") : set_space(p, got)
      end
      r.is_a?(Numeric) ? r.to_f : nil
    rescue ExprError => e
      $stderr.puts "[RENPY-ATL] #{@label}: function #{src}: #{e.message}"
      nil
    end

    # A matrixcolor value: the matrix itself, or an expression over the
    # store and the transform's arguments, read when the step runs; and a
    # SplineMatrix's knots, nil for any other.
    def matrix_of(v)
      return [v, nil] unless v[0] == :mexpr
      scope = (PyRef.store || {}).dup
      (v[2] || {}).each { |k, x| scope[k] = x }
      r = Expr.value(v[1], scope)
      knots = r.is_a?(PyNative) && r.kind == :spline ? r.data[:knots] : nil
      r = r.data[:of] unless knots.nil?
      return [r.data[:m], knots] if r.is_a?(PyNative) && r.kind == :matrix
      $stderr.puts "[RENPY-ATL] #{@label}: matrixcolor #{v[1]} is no colour matrix; not applied"
      [ColorMatrix::IDENTITY, nil]
    rescue ExprError => e
      $stderr.puts "[RENPY-ATL] #{@label}: matrixcolor #{v[1]}: #{e.message}"
      [ColorMatrix::IDENTITY, nil]
    end

    # q: [from, to, a SplineMatrix's knots or nil].
    def lerp_matrix(q, k)
      return if q.nil?
      k = Stage.spline(k, q[2]) unless q[2].nil?
      @matrix = k == 1.0 ? q[1] : ColorMatrix.lerp(q[0], q[1], k)
    end

    # A shader input's value (Shader.value): written out, or an expression
    # read as matrix_of's.
    def uniform_of(name, v)
      return v unless v.is_a?(Array) && v[0] == :mexpr
      scope = (PyRef.store || {}).dup
      (v[2] || {}).each { |k, x| scope[k] = x }
      f = Shader.value(name, Expr.value(v[1], scope))
      return f unless f.nil?
      $stderr.puts "[RENPY-ATL] #{@label}: #{name} #{v[1]} is no number, tuple, colour or image; 0"
      [0.0]
    rescue ExprError => e
      $stderr.puts "[RENPY-ATL] #{@label}: #{name} #{v[1]}: #{e.message}"
      [0.0]
    end

    # pairs: input name => [from, to]; a missing component counts as 0. A
    # texture and a mesh change at once.
    def lerp_uniforms(pairs, k)
      return if pairs.nil?
      pairs.each do |name, q|
        unless q[0].is_a?(Array) && q[1].is_a?(Array) && name.start_with?("u_")
          @uniforms[name] = q[1]
          next
        end
        @uniforms[name] = (0...q[1].size).map { |i| (q[0][i] || 0.0) + (q[1][i] - (q[0][i] || 0.0)) * k }
      end
    end

    def note_set(p, v)
      @rotates = true if p == "rotate"
      @set[p] = true
      @anchor_px[p] = v.is_a?(Integer) ? v.to_f : nil if ANCHORS.include?(p)
    end

    # Ren'Py reads an Integer anchor as pixels, a Float as a fraction; a
    # motion between the two, or a turned one, has both.
    def anchor_of(p, i)
      px = @anchor_px[p]
      f = anchor_part(p, i, :frac)
      return [:frac, f] if px.nil? || px == 0
      f.abs < 0.000001 ? [:px, px] : [:both, px, f]
    end

    # A crop that is not written out, by its value now; nil: the whole image.
    def crop_of(v)
      return v unless v.is_a?(Array) && v[0] == :mexpr
      scope = (PyRef.store || {}).dup
      (v[2] || {}).each { |k, x| scope[k] = x }
      q = Expr.value(v[1], scope)
      return q if q.nil? || (q.is_a?(Array) && q.size == 4 && q.all? { |n| n.is_a?(Numeric) })
      $stderr.puts "[RENPY-ATL] #{@label}: crop #{v[1]} is no (x, y, width, height); not applied"
      nil
    end

    # A Float is a fraction of the image (crop_relative False: pixels), an
    # Integer pixels.
    def crop_px(q)
      size = @flags["crop_relative"] ? tiled : [1, 1]
      (0...4).map { |i| q[i].is_a?(Float) ? (q[i] * size[i % 2]).round : q[i] }
    end

    # A new child size: a fraction an anchor is stays the same.
    def scale_anchors(w, h)
      ANCHORS.each_with_index do |p, i|
        size = [w, h][i % 2]
        @state[p] = (@anchor_px[p] || 0.0) + anchor_part(p, i % 2, :frac) * size
        @dims[p] = size
      end
    end

    # Only the properties the step names move, so parallel bodies each
    # interpolate their own.
    def start_interp(ins, th)
      keys = ins[3].map { |p, _| p }.uniq.reject { |p| p == "crop" || p == "matrixcolor" || p == "shader" || Stage::VALUES.include?(p) || Shader.input?(p) }
      # As atl.py: a circular motion moves by angles and radii alone. A
      # property with knots follows its curve instead.
      spin = ins[6]
      curved = (ins[5] || []).map { |p, _| p }
      turns = SPIN & (keys - curved)
      th[:polar] = !spin.nil? || turns.any? { |p| p.start_with?("anchor") } || (!turns.empty? && polar_motion?)
      before = [@state.dup, @anchor_px.dup, @last_angle.dup, @radius_sign.dup]
      th[:crop] = nil
      th[:matrix] = nil
      th[:uniforms] = nil
      th[:space] = nil
      ins[3].each do |p, v|
        if p == "shader"
          @shader = v
          next
        end
        if Stage::VALUES.include?(p)
          th[:space] ||= {}
          th[:space][p] = [@space[p], space_of(p, v)]
          next
        end
        if Shader.input?(p)
          th[:uniforms] ||= {}
          th[:uniforms][p] = [@uniforms[p] || [], uniform_of(p, v)]
          next
        end
        if p == "matrixcolor"
          to, knots = matrix_of(v)
          # A SplineMatrix does not come from nothing, but starts there.
          th[:matrix] = [@matrix || (knots.nil? ? ColorMatrix::IDENTITY : to), to, knots]
          next
        end
        if p == "crop"
          # From the last crop, else the whole image.
          v = crop_of(v)
          th[:crop] = [@crop || [0, 0, *tiled], v.nil? ? [0, 0, *tiled] : crop_px(v)]
          next
        end
        set_prop(p, v)
      end
      $stderr.puts "[RENPY-ATL] #{@label}: #{ins[4]} (#{xy(before[0])} -> #{xy(@state)})" unless ins[4].nil?
      after = [@state, @anchor_px, @last_angle, @radius_sign]
      ends = SPIN.map { |p| [p, spin_ends(p, spin, turns)] }.to_h
      restore(before)
      keys |= %w[xpos ypos] unless th[:polar] || (turns & %w[angle radius]).empty?
      from = {}
      to = {}
      px = {}
      (keys - SPIN - (th[:polar] ? PLACES : [])).each do |p|
        from[p] = before[0][p]
        to[p] = after[0][p]
        px[p] = [before[1][p] || 0.0, after[1][p] || 0.0] if ANCHORS.include?(p)
      end
      th[:turns] = th[:polar] ? start_turn(ins, spin, turns, after[0], ends) : []
      start_curves(ins, th, curved)
      th[:anchor_px] = px
      th[:to] = [from, to]
    end

    def restore(kept)
      @state, @anchor_px, @last_angle, @radius_sign = kept.map(&:dup)
    end

    def polar_motion?
      v = (PyRef.store || {})["config.automatic_polar_motion"]
      v.nil? || Expr.truthy?(v)
    end

    # What property p of SPIN ends at, per part: an angle not turned a given
    # way ends as it was set, not as the position shows it.
    def spin_ends(p, spin, turns)
      parts = p.start_with?("anchor") ? %i[px frac] : [:pos]
      parts.map do |part|
        v = if p.end_with?("radius") then polar_radius(part)
            elsif spin.nil? && turns.include?(p) then @last_angle[part]
            else polar_angle(part)
            end
        [part, v]
      end.to_h
    end

    # The angles and radii a circular motion goes through, as [property,
    # part, points]; what else its step places is set at once.
    def start_turn(ins, spin, turns, target, ends)
      AROUND.each { |p| @state[p] = target[p] } unless spin.nil?
      kinds = spin.nil? ? turns : SPIN
      out = SPIN.select { |p| kinds.include?(p) }.flat_map do |p|
        ends[p].map do |part, b|
          a = p.end_with?("radius") ? polar_radius(part) : polar_angle(part)
          a, b = ATL.arc(a, b, spin, part) if p.end_with?("angle")
          [p, part, [a, b]]
        end
      end
      ins[3].each { |p, v| set_prop(p, v) if PLACES.include?(p) || turns.include?(p) }
      out
    end

    # Start and end angle: the short way round, or the way and the circles
    # spin gives. An anchor's end moves where a position's start does.
    def self.arc(a, b, spin, part)
      if spin.nil?
        a += 360 if b - a > 180
        a -= 360 if b - a < -180
        return [a, b]
      end
      way = spin[0] == "clockwise" ? 1 : -1
      if (b - a) * way < 0
        part == :pos ? a -= 360 * way : b -= 360 * way
      end
      [a - 360 * way * spin[1], b]
    end

    # The knots of the properties that have some: with the curve's ends in
    # start_interp's lists, or as points of a turn.
    def start_curves(ins, th, curved)
      th[:knots] = nil
      return if ins[5].nil? || ins[5].empty?
      th[:knots] = {}
      ins[5].each { |p, v| (th[:knots][p] ||= []).push(SPIN.include?(p) ? radii(p, v) : resolve(p, v)) }
      (SPIN & curved).each do |p|
        ends = radii(p, ins[3].select { |q, _| q == p }.last[1])
        ends.each do |part, b|
          a = p.end_with?("radius") ? polar_radius(part) : polar_angle(part)
          th[:turns].push([p, part, [a] + th[:knots][p].map { |k| k[part] } + [b]])
        end
      end
    end

    # The state k of the way through th's interpolation.
    def step_interp(th, k)
      from, to = th[:to]
      to.each do |p, v|
        a = from[p] || 0.0
        pts = th[:knots].nil? ? nil : th[:knots][p]
        @state[p] = if k == 1.0 then v
                    elsif v.nil? then from[p]
                    else pts.nil? ? a + (v - a) * k : ATL.spline([a, *pts, v], k)
                    end
      end
      th[:anchor_px].each { |p, q| @anchor_px[p] = q[0] + (q[1] - q[0]) * k }
      th[:turns].each do |p, part, pts|
        v = ATL.spline(pts, k)
        p.end_with?("radius") ? reach_to(part, v) : turn_to(part, v)
      end
      lerp_crop(th[:crop], k)
      lerp_matrix(th[:matrix], k)
      lerp_uniforms(th[:uniforms], k)
      lerp_space(th[:space], k)
    end

    # A parallel's bodies (or a choice's pick) side by side: the least time
    # left once every one ended, nil while one plays on, or an event one raised.
    def run_subs(subs, left)
      least = left
      waiting = false
      subs.each do |b, th|
        next if th[:done]
        r = run(b, th, left)
        return r if r.is_a?(Array)
        if r.nil?
          waiting = true
        else
          th[:done] = true
          least = r if r < least
        end
      end
      waiting ? nil : least
    end

    # An `on` never ends: it plays the handler of its latest event, then
    # default (after anything but hide/replaced), then waits. A hide or
    # replaced handler is not cut short by a later event.
    def run_on(handlers, th, left)
      th[:ev] = "start" unless th.key?(:ev)
      unless th[:ev] == "hide" || th[:ev] == "replaced"
        @events.each do |e|
          n = ATL.handler_for(handlers, e)
          next if n.nil?
          th[:ev] = n
          th[:sub] = nil
        end
      end
      while true
        body = th[:ev].nil? ? nil : handlers[th[:ev]]
        return nil if body.nil?
        th[:sub] ||= ATL.thread
        r = run(body, th[:sub], left)
        if r.nil?
          @hide_busy = true if th[:ev] == "hide" || th[:ev] == "replaced"
          return nil
        end
        th[:sub] = nil
        if r.is_a?(Array)
          n = ATL.handler_for(handlers, r[1])
          return r if n.nil?
          th[:ev] = n
          left = r[2]
          next
        end
        th[:ev] = %w[default hide replaced].include?(th[:ev]) ? nil : "default"
        left = r
      end
    end

    def lerp_crop(c, k)
      return if c.nil?
      @crop = (0...4).map { |i| (c[0][i] + (c[1][i] - c[0][i]) * k).round }
    end

    def next_step(th)
      th[:pc] += 1
      th[:t] = 0.0
      th[:to] = nil
      th[:subs] = nil
    end

    def finish
      @done = true
      # No label: a displayable's own player, made anew for each render.
      $stderr.puts "[RENPY-ATL] #{@label}: end at #{xy(@state)}" unless @label.nil?
    end

    def xy(st)
      zx = (st["zoom"] * st["xzoom"]).abs
      zy = (st["zoom"] * st["yzoom"]).abs
      "#{(st['xpos'] - st['xanchor'] * zx + st['xoffset']).round},#{(st['ypos'] - st['yanchor'] * zy + st['yoffset']).round}"
    end
  end

  # Several transforms on one image, the innermost first, each around what the
  # one before drew, as Ren'Py nests them. Stands in for the image's ATL
  # player; PlayScene#apply_nest draws it. A child of a `contains` is drawn
  # through its own ones and then, from the box it is laid out in, those
  # around it: the parent's player, which plays on its own.
  class Nest
    def initialize(players, around = nil)
      @players = players
      @groups = [players] + (around.nil? ? [] : around.groups)
      @all = @groups.flatten
      @base = nil
      @skewed = false
      @boxes = nil
    end

    attr_accessor :skewed
    attr_reader :players

    # The transforms it is drawn through: a list for each box it is in.
    attr_reader :groups

    def base_rotate(deg, pad = true)
      @base = [deg.to_f, pad]
    end

    # An outer transform moves from where the ones inside put the image.
    def advance(dt)
      at = nil
      box = nil
      @players.each_with_index do |pl, i|
        pl.inherit(at) unless at.nil?
        pl.child_box(*box) unless box.nil?
        pl.advance(dt)
        box = room if pl.contains?
        box = pl.extent(*pl.picture) unless box.nil?
        w, h = @boxes.nil? ? [0, 0] : @boxes[i]
        at = Nest.around(at, pl, w, h)
      end
      self
    end

    # As ATL#room: the innermost size set.
    def room
      @players.reverse.inject(@players[0].screen) { |q, pl| pl.room(*q) }
    end

    # Placement at with pl's around it: per property the outer one's when it
    # sets it; the offsets add up. pl's child is a w x h box.
    def self.around(at, pl, w, h)
      pd = pl.placed(w, h)
      unless at.nil?
        ATL::PLACE.each { |p| pd[p] = at[p] if pd[p].nil? }
        pd["xoffset"] += at["xoffset"]
        pd["yoffset"] += at["yoffset"]
      end
      ATL::PLACE.each { |p| pd[p] = pl.carried[p] if pd[p].nil? }
      pd
    end

    def event(name)
      @players.map { |pl| pl.event(name) }.any?
    end

    def hiding?
      @players.any? { |pl| pl.hiding? }
    end

    def done?
      @players.all? { |pl| pl.done? }
    end

    def cancels_hide?
      @players.all? { |pl| pl.cancels_hide? }
    end

    # What covers is a share of each one's share; a `blend` or `nearest`
    # further in wins (gl2draw's merge_properties).
    def blend_type
      ATL.blend_type(blend_mode, additive)
    end

    def blend_mode
      @all.map { |pl| pl.blend_mode }.compact.first
    end

    def additive
      1.0 - @all.inject(1.0) { |c, pl| c * (1.0 - pl.additive) }
    end

    def nearest
      @all.map { |pl| pl.nearest }.compact.first
    end

    def alpha
      @all.inject(1.0) { |a, pl| a * [[pl.alpha, 0.0].max, 1.0].min }
    end

    def children
      @players.map { |pl| pl.children }.sum
    end

    # The outermost one that shows another displayable has its way.
    def take_child
      @players.map { |pl| pl.take_child }.compact.last
    end

    def take_contains
      @players.map { |pl| pl.take_contains }.compact.last
    end

    def placed(w, h)
      @players.inject(nil) { |at, pl| Nest.around(at, pl, w, h) }
    end

    # What each hands on (ATL#kept), the outermost first.
    def kept
      at = nil
      out = []
      @players.each_with_index do |pl, i|
        at = Nest.around(at, pl, *(@boxes.nil? ? [0, 0] : @boxes[i]))
        out.unshift(pl.kept(at))
      end
      out
    end

    def self.corner(at, w, h)
      x, y = %w[xanchor yanchor].map { |p| at[p] || [:px, 0.0] }
      [(at["xpos"] || 0.0) - ATL.in_box(x, w) + at["xoffset"], (at["ypos"] || 0.0) - ATL.in_box(y, h) + at["yoffset"]]
    end

    # Whether the stage has to draw it: out of the plane, or turned and
    # stretched in ways a sprite cannot be.
    def staged?
      @skewed || deep?
    end

    def deep?
      @all.any? { |pl| pl.staged? }
    end

    # A model's own depth grows as it does.
    def zoom
      @all.inject(1.0) { |z, pl| z * pl.zoom }
    end

    # The lens of the outermost camera in it.
    def lens(store)
      @all.map { |pl| pl.lens(store) }.compact.last
    end

    # A drawing property further in wins (blend_type).
    def space(name)
      @all.map { |pl| pl.space(name) }.compact.first
    end

    # For the stage (PlayScene#sprite_stand), which finds the sprite as the
    # plain picture at the corner of the layer.
    def box
      [0, 0, *@size]
    end

    def stand(_x, _y, _w, _h, lens, eye)
      passes(@size[0], @size[1], lens, eye).last[:m]
    end

    # How a w x h image is drawn: each pass cuts :cut out of the last one's
    # picture, coloured by :fx ([matrix, blur, shader, layout]), to :w x :h
    # and puts it through :m onto a :bw x :bh box, a picture for the next;
    # the last one's :m ends on the layer.
    def passes(w, h, lens = nil, eye = nil)
      @size = [w, h]
      @boxes = []
      out = []
      m = Stage::IDENTITY
      bw = w
      bh = h
      unless @base.nil?
        bw, bh = Renpy.rotate_extent(w, h, @base[0], @base[1])
        m = Nest.about_middle(Stage.rotate(0, 0, @base[0]), w, h, bw, bh)
      end
      cur = { fx: [nil, 0.0, nil, nil], cut: nil, w: w, h: h, m: m, bw: bw, bh: bh, new: @base.nil? }
      @groups.each_with_index do |players, i|
        cur[:bw], cur[:bh] = @groups[i - 1][0].screen if i > 0
        cur = through(out, cur, players, i == 0, lens, eye)
      end
      out.push(cur)
    end

    # Pass cur through one box's transforms, placed in the box around it.
    def through(out, cur, players, own, lens, eye)
      at = nil
      players.each do |pl|
        @boxes.push([cur[:bw], cur[:bh]]) if own
        cur = wrap(out, cur, pl)
        at = Nest.around(at, pl, cur[:pw], cur[:ph])
        x, y = Nest.corner(at, cur[:bw], cur[:bh])
        next unless pl.staged?
        w, h = @all.last.screen
        eye ||= [w / 2.0, h / 2.0, Stage.lens(true, w, {})[1]]
        up = pl.stand(x, y, cur[:bw], cur[:bh], lens, eye)
        cur[:m] = Stage.mul(Stage.mul(Stage.offset(-x, -y, 0), Stage.mul(up, Stage.offset(x, y, 0))), cur[:m])
      end
      x, y = Nest.corner(at, cur[:bw], cur[:bh])
      cur[:m] = Stage.mul(Stage.offset(x, y, 0), cur[:m])
      cur
    end

    def self.about_middle(m, w, h, bw, bh)
      Stage.mul(Stage.offset(bw / 2.0, bh / 2.0, 0), Stage.mul(m, Stage.offset(-w / 2.0, -h / 2.0, 0)))
    end

    private

    # Pass cur with pl's tiling, cut, size, zoom, turn and colours around
    # it: in the same pass where that draws the same, else in one of its own
    # over cur's picture, which goes on out.
    def wrap(out, cur, pl)
      pl.child_box(cur[:bw], cur[:bh])
      shader = Shader.effect(pl.shader, pl.uniforms)
      redraw = !pl.layout.nil? || pl.blur > 0 || !shader.nil?
      cut = pl.crop_box
      if redraw || (!cut.nil? && !cuttable?(cur[:m]))
        unless cur[:new]
          out.push(cur)
          size = [[cur[:bw].round, 1].max, [cur[:bh].round, 1].max]
          cur[:bw], cur[:bh] = size
          pl.child_box(size[0], size[1])
          cur = { fx: nil, cut: nil, w: size[0], h: size[1], m: Stage::IDENTITY, bw: size[0], bh: size[1], new: true }
        end
      end
      pw, ph = pl.picture
      if cur[:new]
        cur = cur.merge(fx: [pl.matrix, pl.blur, shader, pl.layout], cut: pl.crop_box, w: pw, h: ph, new: false)
      else
        cur = cur.merge(fx: cur[:fx].dup)
        cur[:fx][0] = cur[:fx][0].nil? ? pl.matrix : ColorMatrix.mul(pl.matrix, cur[:fx][0]) unless pl.matrix.nil?
        trim(cur, cut) unless cut.nil?
      end
      bw, bh = pl.extent(pw, ph)
      zx, zy = pl.signed_zoom
      own = Stage.mul(Stage.rotate(0, 0, pl.angle), Stage.scale(zx, zy, 1))
      cur[:m] = Stage.mul(Nest.about_middle(own, pw, ph, bw, bh), cur[:m])
      cur[:pw] = pw
      cur[:ph] = ph
      cur[:bw] = bw
      cur[:bh] = bh
      cur
    end

    # Whether a cut of the box is a cut of the picture: only moved and scaled.
    def cuttable?(m)
      m[0] > 0 && m[5] > 0 && [1, 2, 4, 6, 8, 9, 11, 12, 13].all? { |i| m[i].abs < 1e-9 }
    end

    # Cuts the box of pass cur, moving its picture's own cut.
    def trim(cur, cut)
      m = cur[:m]
      l, t = [[(cut[0] - m[3]) / m[0], 0].max.round, [(cut[1] - m[7]) / m[5], 0].max.round]
      r = [(cut[0] + cut[2] - m[3]) / m[0], cur[:w]].min.round
      b = [(cut[1] + cut[3] - m[7]) / m[5], cur[:h]].min.round
      x, y = cur[:cut] || [0, 0]
      cur[:w] = [r - l, 0].max
      cur[:h] = [b - t, 0].max
      cur[:cut] = [x + l, y + t, cur[:w], cur[:h]]
      cur[:m] = Stage.mul(Stage.offset(-cut[0], -cut[1], 0), Stage.mul(m, Stage.offset(l, t, 0)))
    end
  end
end
