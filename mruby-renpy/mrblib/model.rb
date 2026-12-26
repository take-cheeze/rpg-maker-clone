# encoding: UTF-8

# Meshes: the glTF models GLTFModel shows, and the Mesh2 a Python Render takes.
# Bitmap#_mesh_blt draws both.

module Renpy
  # JSON as a glTF file has it.
  class JsonText
    ESCAPES = { "b" => "\b", "f" => "\f", "n" => "\n", "r" => "\r", "t" => "\t" }.freeze
    WORDS = { "true" => true, "false" => false, "null" => nil }.freeze

    def self.parse(text)
      new(text).document
    end

    def initialize(text)
      @text = text
      @at = 0
    end

    def document
      v = value(0)
      fail_at("more after the end") unless peek.nil?
      v
    end

    private

    def fail_at(what)
      raise ExprError, "JSON: #{what} at #{@at}"
    end

    # The next byte that is no space, not taken.
    def peek
      @at += 1 while [32, 9, 10, 13].include?(@text.getbyte(@at))
      @text.getbyte(@at)
    end

    def take?(byte)
      return false unless peek == byte
      @at += 1
      true
    end

    def value(depth)
      fail_at("nested too deep") if depth > 100
      case peek
      when 123 then object(depth)
      when 91
        @at += 1
        out = []
        return out if take?(93)
        while true
          out.push(value(depth + 1))
          return out if take?(93)
          fail_at("no comma") unless take?(44)
        end
      when 34 then string
      else word
      end
    end

    def object(depth)
      @at += 1
      out = {}
      return out if take?(125)
      while true
        fail_at("no name") unless peek == 34
        k = string
        fail_at("no colon") unless take?(58)
        out[k] = value(depth + 1)
        return out if take?(125)
        fail_at("no comma") unless take?(44)
      end
    end

    def string
      @at += 1
      out = ""
      from = @at
      while true
        b = @text.getbyte(@at)
        fail_at("no end of a string") if b.nil?
        if b == 34
          out += @text.byteslice(from, @at - from)
          @at += 1
          return out
        end
        if b == 92
          out += @text.byteslice(from, @at - from) + escape(@text.byteslice(@at + 1, 1))
          from = @at
        else
          @at += 1
        end
      end
    end

    def escape(c)
      @at += 2
      return ESCAPES[c] || c unless c == "u"
      @at += 4
      n = @text.byteslice(@at - 4, 4).to_i(16)
      if n >= 0xD800 && n < 0xDC00 && @text.byteslice(@at, 2) == "\\u"
        n = 0x10000 + (n - 0xD800) * 1024 + @text.byteslice(@at + 2, 4).to_i(16) - 0xDC00
        @at += 6
      end
      [n].pack("U")
    end

    def word
      from = @at
      while !(b = @text.getbyte(@at)).nil? && !([44, 93, 125, 32, 9, 10, 13].include?(b))
        @at += 1
      end
      s = @text.byteslice(from, @at - from)
      return WORDS[s] if WORDS.key?(s)
      fail_at("#{s.inspect} is no value") unless s.match?(/\A-?\d+(\.\d+)?([eE][-+]?\d+)?\z/)
      s.match?(/\A-?\d+\z/) ? s.to_i : s.to_f
    end
  end

  # A glTF 2.0 file: its scene's meshes, each with its node's transform. A
  # numbers' list stays in the file's bytes, as [bytes, offset, stride,
  # component type, components, count] (Bitmap#_mesh_blt).
  class Gltf
    PARTS = { "SCALAR" => 1, "VEC2" => 2, "VEC3" => 3, "VEC4" => 4 }.freeze
    # Triangles, a strip and a fan by glTF's numbers.
    FORMS = { 4 => 0, 5 => 1, 6 => 2 }.freeze
    # What a file may require without being drawn wrong.
    KNOWN = %w[KHR_materials_unlit KHR_mesh_quantization].freeze

    # [{ matrix:, form:, position:, uv:, normal:, index:, color:, image:,
    #    both: }, ...]: image as image_bytes takes it, both without culling.
    attr_reader :meshes
    # [[least x, y, z], [greatest x, y, z]] over all of them.
    attr_reader :box

    # bytes: the .glb or .gltf; the block reads a file beside it.
    def initialize(bytes, &beside)
      @beside = beside
      @bin = nil
      @doc = JsonText.parse(json_of(bytes))
      raise ExprError, "not a glTF file" unless @doc.is_a?(Hash) && @doc["asset"].is_a?(Hash)
      raise ExprError, "glTF #{@doc['asset']['version']}, not 2.0" unless @doc["asset"]["version"].to_s.start_with?("2")
      missing = list("extensionsRequired") - KNOWN
      raise ExprError, "it needs #{missing.join(', ')}" unless missing.empty?
      @buffers = {}
      @meshes = []
      @box = nil
      @notes = []
      @seen = {}
      scene = list("scenes")[@doc["scene"] || 0]
      raise ExprError, "it has no scene" if scene.nil?
      (scene["nodes"] || []).each { |n| add_node(n, Stage::IDENTITY) }
      raise ExprError, "it has no triangles" if @meshes.empty?
    end

    # What was left out, for the log.
    attr_reader :notes

    # The file of an image: its bytes.
    def image_bytes(i)
      img = list("images")[i]
      raise ExprError, "no image #{i}" if img.nil?
      return uri_bytes(img["uri"]) unless img["uri"].nil?
      v = view(img["bufferView"])
      v[0].byteslice(v[1], v[2])
    end

    private

    def list(name)
      @doc[name] || []
    end

    def u32(s, at)
      raise ExprError, "it is cut short" if s.bytesize < at + 4
      s.getbyte(at) + s.getbyte(at + 1) * 256 + s.getbyte(at + 2) * 65_536 + s.getbyte(at + 3) * 16_777_216
    end

    # The JSON of either kind of file; a .glb's other chunk is @bin.
    def json_of(bytes)
      return bytes unless bytes.byteslice(0, 4) == "glTF"
      text = nil
      at = 12
      while at + 8 <= bytes.bytesize
        size = u32(bytes, at)
        kind = bytes.byteslice(at + 4, 4)
        text = bytes.byteslice(at + 8, size) if kind == "JSON"
        @bin = bytes.byteslice(at + 8, size) if kind == "BIN\0" && @bin.nil?
        at += 8 + size
      end
      raise ExprError, "it has no JSON" if text.nil?
      text
    end

    def uri_bytes(uri)
      return @beside.call(unescaped(uri)) unless uri.start_with?("data:")
      comma = uri.index(",")
      raise ExprError, "a data: URI that is not base64" if comma.nil? || !uri[0...comma].end_with?(";base64")
      uri[(comma + 1)..].unpack1("m")
    end

    def unescaped(uri)
      return uri unless uri.include?("%")
      out = ""
      uri.split("%").each_with_index { |s, i| out += i == 0 ? s : [s[0, 2]].map { |h| h.to_i(16).chr }.join + s[2..].to_s }
      out
    end

    def buffer(i)
      return @buffers[i] if @buffers.key?(i)
      b = list("buffers")[i]
      raise ExprError, "no buffer #{i}" if b.nil?
      @buffers[i] = b["uri"].nil? ? @bin : uri_bytes(b["uri"])
      raise ExprError, "buffer #{i} is not in the file" if @buffers[i].nil?
      @buffers[i]
    end

    # [bytes, offset, length, stride].
    def view(i)
      v = i.nil? ? nil : list("bufferViews")[i]
      raise ExprError, "no buffer view #{i}" if v.nil?
      [buffer(v["buffer"]), v["byteOffset"] || 0, v["byteLength"], v["byteStride"] || 0]
    end

    def numbers(i)
      return nil if i.nil?
      a = list("accessors")[i]
      raise ExprError, "no accessor #{i}" if a.nil?
      raise ExprError, "sparse accessors are not read" unless a["sparse"].nil?
      v = view(a["bufferView"])
      [v[0], v[1] + (a["byteOffset"] || 0), v[3], a["componentType"], PARTS[a["type"]] || 0, a["count"]]
    end

    def add_node(i, above)
      node = list("nodes")[i]
      raise ExprError, "node #{i} is missing or its own child" if node.nil? || @seen.key?(i)
      @seen[i] = true
      m = Stage.mul(above, own_matrix(node))
      note("skins: drawn in the pose of its nodes") unless node["skin"].nil?
      add_mesh(list("meshes")[node["mesh"]], m) unless node["mesh"].nil?
      (node["children"] || []).each { |c| add_node(c, m) }
    end

    def own_matrix(node)
      # Column by column in the file.
      return Shader.transposed(node["matrix"]) unless node["matrix"].nil?
      x, y, z, w = (node["rotation"] || [0.0, 0.0, 0.0, 1.0]).map(&:to_f)
      turn = [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w), 0.0,
              2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w), 0.0,
              2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y), 0.0, 0.0, 0.0, 0.0, 1.0]
      Stage.mul(Stage.offset(*(node["translation"] || [0, 0, 0])),
                Stage.mul(turn, Stage.scale(*(node["scale"] || [1, 1, 1]))))
    end

    def note(what)
      @notes.push(what) unless @notes.include?(what)
    end

    def add_mesh(mesh, m)
      raise ExprError, "a mesh is missing" if mesh.nil?
      mesh["primitives"].each do |q|
        form = FORMS[q["mode"] || 4]
        if form.nil?
          note("lines and points are not drawn")
          next
        end
        at = q["attributes"]
        note("morph targets are not applied") unless q["targets"].nil?
        pos = numbers(at["POSITION"])
        next if pos.nil?
        one = { matrix: m, form: form, position: pos, uv: numbers(at["TEXCOORD_0"]), normal: numbers(at["NORMAL"]),
                index: numbers(q["indices"]), color: [1.0, 1.0, 1.0, 1.0], image: nil, both: false }
        material(one, list("materials")[q["material"]]) unless q["material"].nil?
        @meshes.push(one)
        a = list("accessors")[at["POSITION"]]
        raise ExprError, "positions without their min and max" if a["min"].nil? || a["max"].nil?
        Model.corners([a["min"], a["max"]]).each { |c| widen(Model.moved(m, c)) }
      end
    end

    def widen(p)
      @box = [p[0, 3], p[0, 3]] if @box.nil?
      @box = [(0...3).map { |i| [@box[0][i], p[i]].min }, (0...3).map { |i| [@box[1][i], p[i]].max }]
    end

    def material(one, mat)
      raise ExprError, "a material is missing" if mat.nil?
      one[:both] = mat["doubleSided"] == true
      note("alphaMode MASK: clear parts hide what is behind them") if mat["alphaMode"] == "MASK"
      pbr = mat["pbrMetallicRoughness"] || {}
      one[:color] = pbr["baseColorFactor"].map(&:to_f) unless pbr["baseColorFactor"].nil?
      t = pbr["baseColorTexture"]
      return if t.nil?
      note("texture transforms are not applied") unless (t["extensions"] || {})["KHR_texture_transform"].nil?
      one[:image] = (list("textures")[t["index"]] || {})["source"]
      note("a texture has no PNG or JPEG image") if one[:image].nil?
    end
  end

  # What GLTFModel and Mesh2 come to.
  module Model
    MESH_CALLS = %w[rectangle texture_rectangle texture_grid_mesh].map { |m| "renpy.gl2.gl2mesh2.Mesh2.#{m}" }.freeze
    CALLS = (["GLTFModel"] + MESH_CALLS).freeze
    # file => Gltf, or :bad once reported.
    FILES = {}
    # [file, image] => bitmap or nil.
    IMAGES = {}

    # The matrix's [x * w, y * w, z, w] for the point.
    def self.moved(m, p)
      [0, 4, 8, 12].map { |r| m[r] * p[0] + m[r + 1] * p[1] + m[r + 2] * p[2] + m[r + 3] }
    end

    # The eight corners of a box.
    def self.corners(box)
      (0...8).map { |i| [box[i % 2][0], box[i / 2 % 2][1], box[i / 4][2]] }
    end

    def self.call(name, args, kw)
      return mesh(name, args) unless name == "GLTFModel"
      names = %w[filename shader tangents zoom report]
      given = kw.dup
      args.each_with_index { |a, i| given[names[i]] = a }
      file = given["filename"]
      raise ExprError, "TypeError: GLTFModel() needs a file name" unless file.is_a?(String)
      shaders = Shader.names(given["shader"])
      if shaders.nil? || shaders.empty?
        raise ExprError, "At least one shader must be specified for GLTFModel. Consider 'renpy.texture' to start with."
      end
      base = nil
      given.each do |k, v|
        next if names.include?(k)
        raise ExprError, "Unknown keyword argument '#{k}' for GLTFModel. Uniforms must start with 'u_'." unless k.start_with?("u_")
        base = PyLib.to_displayable(v) if k == "u_tex_diffuse"
      end
      zoom = given.key?("zoom") ? Expr.num(given["zoom"]).to_f : 1.0
      v = PyLib.disp("GLTFModel", { file: file, shaders: shaders, zoom: zoom, base: base })
      report(v.data) if Expr.truthy?(given["report"])
      v
    end

    # Mesh2's three ways to make a mesh from Python; it has none to place
    # single points.
    def self.mesh(name, args)
      n = name.end_with?("texture_grid_mesh") ? 2 : 0
      Expr.want_args(name, args, n + (name.end_with?(".rectangle") ? 4 : 8), n + (name.end_with?(".rectangle") ? 4 : 8))
      raise ExprError, "TypeError: #{name}() takes numbers" unless Stage.numbers?(args, args.size)
      PyNative.new(:mesh, { grid: n == 0 ? nil : args[0, 2], at: args[n, 4], tex: args[n + 4, 4] || [0, 0, 1, 1] })
    end

    # The file read, nil (logged once) when it cannot be.
    def self.gltf(d)
      file = d[:file]
      FILES[file] = read(file) || :bad unless FILES.key?(file)
      FILES[file] == :bad ? nil : FILES[file]
    end

    def self.read(file)
      dir = file.include?("/") ? file[0..file.rindex("/")] : ""
      g = Gltf.new(PyLib.game_bytes(file)) { |uri| PyLib.game_bytes(dir + uri) }
      $stderr.puts "[RENPY-MODEL] #{file}: #{g.meshes.size} meshes#{g.notes.map { |n| "; #{n}" }.join}"
      g
    # The last two: a file whose parts are not what glTF says they are.
    rescue Renpy::Error, ExprError, NoMethodError, TypeError => e
      $stderr.puts "[RENPY-MODEL] #{file}: #{e.message}; not drawn"
      nil
    end

    # The model's box where Ren'Py stands it: y down, and zoomed.
    def self.box(d)
      g = gltf(d)
      return nil if g.nil?
      z = d[:zoom]
      a, b = g.box
      [[a[0] * z, -b[1] * z, a[2] * z], [b[0] * z, -a[1] * z, b[2] * z]]
    end

    def self.report(d)
      b = box(d)
      return if b.nil?
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: bounding box after zoom " +
                   %w[X Y Z].each_with_index.map { |n, i| "#{n} #{b[0][i].round(3)} to #{b[1][i].round(3)}" }.join(", ")
    end

    def self.image(d, i)
      key = [d[:file], i]
      return IMAGES[key] if IMAGES.key?(key)
      IMAGES[key] = decoded(d, i)
    end

    def self.decoded(d, i)
      b = RGSS::Bitmap.new(1, 1)._init_memory(gltf(d).image_bytes(i), false)
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: image #{i} is no picture read here; white" if b.nil?
      b
    rescue Renpy::Error, ExprError => e
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: image #{i}: #{e.message}; white"
      nil
    end

    # Whether the texture is all the model's shaders show. A game's own
    # shader is not run on a mesh; a light from the viewer stands in.
    def self.plain?(d)
      d[:shaders] == ["renpy.texture"]
    end

    # d as _mesh_blt's meshes. m: from where the model stands to [x * w,
    # y * w, z, w]; view: the same before the projection.
    def self.meshes(d, m, view, base)
      g = gltf(d)
      return [] if g.nil?
      unless plain?(d) || d[:noted]
        d[:noted] = true
        $stderr.puts "[RENPY-MODEL] #{d[:file]}: shader #{d[:shaders].join(', ')} is not run; its texture and colour in a plain light"
      end
      own = Stage.scale(d[:zoom], -d[:zoom], d[:zoom])
      g.meshes.map do |q|
        all = Stage.mul(own, q[:matrix])
        tex = q[:image].nil? ? base : image(d, q[:image])
        [tex, plain?(d) ? [1.0, 1.0, 1.0, 1.0] : q[:color], plain?(d) ? nil : cofactors(Stage.mul(view, all)), true,
         q[:both] ? 0 : -1, Stage.mul(m, all), q[:form], q[:position], q[:uv], q[:normal], q[:index]]
      end
    end

    # What turns normals as m turns its surfaces, but for their length.
    def self.cofactors(m)
      (0...9).map do |i|
        r = [0, 1, 2].reject { |x| x == i / 3 }
        c = [0, 1, 2].reject { |x| x == i % 3 }
        v = m[r[0] * 4 + c[0]] * m[r[1] * 4 + c[1]] - m[r[0] * 4 + c[1]] * m[r[1] * 4 + c[0]]
        i.odd? ? -v : v
      end
    end

    # A Mesh2 showing tex, as _mesh_blt's meshes.
    def self.flat(mesh, tex, m)
      l, b, r, t = mesh[:at]
      tl, tb, tr, tt = mesh[:tex]
      list = lambda { |a, n| [a.map(&:to_f).pack("e*"), 0, 0, 5126, n, 4] }
      [[tex, [1.0, 1.0, 1.0, 1.0], nil, false, 0, m, 2, list.call([l, b, 0, r, b, 0, r, t, 0, l, t, 0], 3),
        list.call([tl, tb, tr, tb, tr, tt, tl, tt], 2), nil, nil]]
    end
  end
end

class RenpyVN
  class Painter
    # A model's own u_tex_diffuse as a bitmap, nil without one.
    def model_base(d)
      return nil if d[:base].nil?
      return @bases[d[:base]] if (@bases ||= {}).key?(d[:base])
      r = Renpy::PyLib.safe_render(d[:base], 64, 64, 0.0, Renpy::PyRef.store || {})
      return @bases[d[:base]] = nil if r.nil?
      b = RGSS::Bitmap.new([r.data[:w].round, 1].max, [r.data[:h].round, 1].max)
      # Not paint: that drops the scratch bitmaps of a paint around this one.
      put(b, r, 0, 0, 1.0, 1.0, 255, nil)
      @bases[d[:base]] = b
    end

    # d drawn on b, whose top left corner is the screen's (x, y). keep: b
    # keeps how near it is at each pixel.
    def model_onto(b, d, m, view, x, y, near, far, keep = false)
      list = Renpy::Model.meshes(d, Renpy::Stage.mul([1.0, 0.0, 0.0, -x.to_f, 0.0, 1.0, 0.0, -y.to_f, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0], m),
                                 view, model_base(d))
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: a mesh reaches past the file's end" unless b._mesh_blt(list, near, far, keep) || list.empty?
    end

    private

    # A Render with a mesh of its own: a model, or the first Render put
    # into it over a Mesh2. Without a stage around it, it lies flat.
    def put_mesh(dst, d, x, y, zx, zy, alpha, clip)
      m = [zx.to_f, 0.0, 0.0, x.to_f, 0.0, zy.to_f, 0.0, y.to_f, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
      out = temp(dst.width, dst.height)
      if !d[:model].nil?
        model_onto(out, d[:model], m, m, 0, 0, 0.001, 1000.0)
      else
        return if d[:blits].empty?
        first = d[:blits][0][0]
        tex = temp(first.data[:w].round, first.data[:h].round)
        put(tex, first, 0, 0, 1.0, 1.0, 255, nil)
        out._mesh_blt(Renpy::Model.flat(d[:mesh], tex, m), 0.001, 1000.0)
      end
      put_bitmap(dst, out, 0, 0, 1.0, 1.0, alpha, clip)
    end
  end

  class PlayScene
    private

    # The sprite now shows spec: kept when it is a model (stage_model).
    def note_model(spr, spec)
      @models ||= []
      @models.reject! { |q| q[0].equal?(spr) || q[0].disposed? }
      v = spec[1]
      return unless spec[0] == :python && v.is_a?(Renpy::PyNative) && v.kind == :disp && v.data[:type] == "GLTFModel"
      @models.push([spr, v.data])
    end

    def model_of(spr)
      return nil if @models.nil?
      q = @models.find { |x| x[0].equal?(spr) }
      q.nil? ? nil : q[1]
    end

    # Draws a model where the stage puts its sprite, on a bitmap of the part
    # of the screen it covers.
    def stage_model(spr, d, sp)
      stage = Renpy::Stage
      ox, oy = sprite_pivot(spr)
      q = sprite_plane(spr, ox, oy, 0)
      pl = sprite_player(spr)
      own = [q[0], q[1], 0.0, q[2], q[3], q[4], 0.0, q[5], 0.0, 0.0, pl.nil? ? 1.0 : pl.zoom, 0.0, 0.0, 0.0, 0.0, 1.0]
      stand = sprite_stand(spr, sp)
      own = stage.mul(stand, own) unless stand.nil?
      m = stage.mul(sp[:m], own)
      save_sprite(spr, ox, oy)
      fade_sprite(spr, sp[:alpha])
      near, far = stage.range(sp[:lens])
      box = Renpy::Model.box(d)
      pts = box.nil? ? [] : Renpy::Model.corners(box).map { |c| Renpy::Model.moved(m, c) }
      l, t, r, b = stage.covered(pts.map { |p| [p[0], p[1], p[3]] }, near, RGSS::Graphics.width, RGSS::Graphics.height)
      if pts.empty? || r <= l || b <= t || pts.all? { |p| p[3] < near }
        spr.visible = false
        return
      end
      rec = warped(spr)
      cuts = []
      unless sp[:solids].nil?
        span = pts.map { |p| p[2] / [p[3], near].max }.minmax
        solid = { outline: [[l, t], [r, t], [r, b], [l, b]], box: [l, t, r, b], span: span, m: m }
        cuts = depth_cuts(sp[:solids], solid)
        sp[:solids].push(solid)
      end
      key = [m, [l, t, r, b], cuts_key(cuts)]
      if rec[1] != key || !rec[3].equal?(d)
        out = warped_bitmap(rec, r - l, b - t)
        out.clear
        painter.model_onto(out, d, m, stage.mul(sp[:view], own), l, t, near, far, !solid.nil?)
        cut_depth(out, l, t, [out, l, t], cuts)
        rec[1] = key
        rec[3] = d
      end
      solid[:picture] = [rec[2], l, t] unless solid.nil?
      show_warped(spr, rec, l, t)
    end
  end
end
