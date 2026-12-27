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

    # [{ matrix:, form:, position:, uv:, normal:, tangent:, index:, color:,
    #    image:, both:, look:, images: }, ...]: image as image_bytes takes it,
    # both without culling, look and images what a shader reads (Gltf#look).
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
                tangent: numbers(at["TANGENT"]), index: numbers(q["indices"]), color: [1.0, 1.0, 1.0, 1.0], image: nil,
                both: false, look: look({}), images: {} }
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
      one[:look] = look(mat)
      one[:images] = images(mat)
      one[:color] = pbr["baseColorFactor"].map(&:to_f) unless pbr["baseColorFactor"].nil?
      t = pbr["baseColorTexture"]
      return if t.nil?
      note("texture transforms are not applied") unless (t["extensions"] || {})["KHR_texture_transform"].nil?
      one[:image] = (list("textures")[t["index"]] || {})["source"]
      note("a texture has no PNG or JPEG image") if one[:image].nil?
    end

    # The numbers of a material as the uniforms Ren'Py's importer makes of
    # them.
    def look(mat)
      pbr = mat["pbrMetallicRoughness"] || {}
      base = floats(pbr, "baseColorFactor", [1.0, 1.0, 1.0, 1.0])
      rough = floats(pbr, "roughnessFactor", [1.0])
      out = { "u_color_diffuse" => base, "u_color_base" => base,
              "u_color_emissive" => floats(mat, "emissiveFactor", [0.0, 0.0, 0.0]) + [1.0],
              "u_material_metallicfactor" => floats(pbr, "metallicFactor", [1.0]), "u_material_roughnessfactor" => rough,
              "u_material_shininess" => [(1.0 - rough[0]) * (1.0 - rough[0]) * 1000.0], "u_material_opacity" => [base[3]],
              "u_material_gltf_alphacutoff" => floats(mat, "alphaCutoff", [0.5]), "u_material_shadingm" => [0.0] }
      (mat["extensions"] || {}).each { |name, x| extended(out, name, x) }
      out
    end

    def extended(out, name, x)
      case name
      when "KHR_materials_specular"
        out["u_color_specular"] = floats(x, "specularColorFactor", [1.0, 1.0, 1.0]) + [1.0]
        out["u_material_specularfactor"] = floats(x, "specularFactor", [1.0])
      when "KHR_materials_pbrSpecularGlossiness"
        shine = floats(x, "glossinessFactor", [1.0])
        out["u_color_diffuse"] = floats(x, "diffuseFactor", [1.0, 1.0, 1.0, 1.0])
        out["u_color_specular"] = floats(x, "specularFactor", [1.0, 1.0, 1.0]) + [1.0]
        out["u_material_glossinessfactor"] = shine
        out["u_material_shininess"] = [shine[0] * 1000.0]
      when "KHR_materials_ior" then out["u_material_refracti"] = floats(x, "ior", [1.5])
      when "KHR_materials_emissive_strength"
        out["u_material_emissiveintensity"] = floats(x, "emissiveStrength", [1.0])
      when "KHR_materials_sheen"
        out["u_color_sheen_factor"] = floats(x, "sheenColorFactor", [0.0, 0.0, 0.0]) + [1.0]
        out["u_material_sheen_roughnessfactor"] = floats(x, "sheenRoughnessFactor", [0.0])
      when "KHR_materials_clearcoat"
        out["u_material_clearcoat_factor"] = floats(x, "clearcoatFactor", [0.0])
        out["u_material_clearcoat_roughnessfactor"] = floats(x, "clearcoatRoughnessFactor", [0.0])
      when "KHR_materials_transmission"
        out["u_material_transmission_factor"] = floats(x, "transmissionFactor", [0.0])
      end
    end

    def floats(of, name, other)
      v = of[name]
      return other if v.nil?
      v.is_a?(Array) ? v.map(&:to_f) : [v.to_f]
    end

    # sampler => image, for a material's textures.
    def images(mat)
      pbr = mat["pbrMetallicRoughness"] || {}
      ext = mat["extensions"] || {}
      gloss = ext["KHR_materials_pbrSpecularGlossiness"] || {}
      out = {}
      { "u_tex_diffuse" => gloss["diffuseTexture"] || pbr["baseColorTexture"], "u_tex_base_color" => pbr["baseColorTexture"],
        "u_tex_metalness" => pbr["metallicRoughnessTexture"], "u_tex_diffuse_roughness" => pbr["metallicRoughnessTexture"],
        "u_tex_normals" => mat["normalTexture"], "u_tex_lightmap" => mat["occlusionTexture"],
        "u_tex_emissive" => mat["emissiveTexture"],
        "u_tex_specular" => gloss["specularGlossinessTexture"] || (ext["KHR_materials_specular"] || {})["specularTexture"],
        "u_tex_clearcoat" => (ext["KHR_materials_clearcoat"] || {})["clearcoatTexture"],
        "u_tex_transmission" => (ext["KHR_materials_transmission"] || {})["transmissionTexture"],
        "u_tex_sheen" => (ext["KHR_materials_sheen"] || {})["sheenColorTexture"] }.each do |name, t|
        next if t.nil?
        i = (list("textures")[t["index"]] || {})["source"]
        out[name] = i unless i.nil?
      end
      out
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
      uniforms = {}
      given.each do |k, v|
        next if names.include?(k)
        raise ExprError, "Unknown keyword argument '#{k}' for GLTFModel. Uniforms must start with 'u_'." unless k.start_with?("u_")
        if k.start_with?("u_tex_")
          uniforms[k] = PyLib.to_displayable(v)
          base = uniforms[k] if k == "u_tex_diffuse"
          next
        end
        uniforms[k] = Shader.value(k, v)
        raise ExprError, "TypeError: GLTFModel #{k}: not a uniform's value" if uniforms[k].nil?
      end
      zoom = given.key?("zoom") ? Expr.num(given["zoom"]).to_f : 1.0
      v = PyLib.disp("GLTFModel", { file: file, shaders: shaders, zoom: zoom, base: base, uniforms: uniforms })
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

    # Whether the texture is all these shaders show.
    def self.plain?(shaders)
      shaders == ["renpy.texture"]
    end

    # d as _mesh_blt's meshes, shaded by a light from the viewer unless
    # plain. m: from where the model stands to [x * w, y * w, z, w]; view:
    # the same before the projection.
    def self.meshes(d, m, view, base, plain)
      g = gltf(d)
      return [] if g.nil?
      own = upright(d)
      g.meshes.map do |q|
        all = Stage.mul(own, q[:matrix])
        tex = q[:image].nil? ? base : image(d, q[:image])
        [tex, plain ? [1.0, 1.0, 1.0, 1.0] : q[:color], plain ? nil : cofactors(Stage.mul(view, all)), true,
         q[:both] ? 0 : -1, Stage.mul(m, all), q[:form], q[:position], q[:uv], q[:normal], q[:index]]
      end
    end

    # A file's space to Ren'Py's, whose y goes down.
    def self.upright(d)
      Stage.scale(d[:zoom], -d[:zoom], d[:zoom])
    end

    # Where nothing stands around the model: { model:, view:, proj:, lens: },
    # which multiplied give [x * w, y * w, z, w] on the screen.
    def self.place(model, view = Stage::IDENTITY, proj = Stage::IDENTITY, lens = nil)
      { model: model, view: view, proj: proj, lens: lens }
    end

    # [x * w, y * w, z, w] on the screen to GL's clip space, for a w x h
    # picture whose top left corner is the screen's (x, y). Multiplied by
    # the distance of the unscaled plane, as Ren'Py's projection is.
    def self.clip(w, h, x, y, lens)
      m = [2.0 / w, 0.0, 0.0, -2.0 * x / w - 1.0, 0.0, -2.0 / h, 0.0, 2.0 * y / h + 1.0]
      return m + [0.0, 0.0, -1.0 / 16_384.0, 0.0, 0.0, 0.0, 0.0, 1.0] if lens.nil?
      a, b = depths(lens)
      p = lens[1].to_f
      (m + [0.0, 0.0, -b / p, a - b, 0.0, 0.0, 0.0, 1.0]).map { |v| v * p }
    end

    # GL's depth is a - b / w, w the distance over the unscaled plane's.
    def self.depths(lens)
      near, far = Stage.range(lens)
      [(far + near) / (far - near), 2.0 * far * near / (far - near)]
    end

    # [scale, add] from GL's 0 to 1 to the depth _depth_cut compares, z / w.
    def self.depth_line(lens)
      return [-32_768.0, 16_384.0] if lens.nil?
      a, b = depths(lens)
      p = lens[1].to_f
      [-2.0 * p / b, p * (a + 1.0) / b - p]
    end

    # The programs' names: Ren'Py puts nothing but the geometry before what
    # is asked for, and sorts the parts by name.
    def self.program(shaders)
      ["-renpy.texture"] + shaders.sort
    end

    # Whether a model under these shaders is drawn anew every frame.
    def self.moving?(names, uniforms)
      Shader.clocked?(program(names)) || uniforms.any? { |_, v| PyLib.live?(v) }
    end

    # As moving?, for a model with no shader around it.
    def self.ticking?(d)
      !plain?(d[:shaders]) && moving?(d[:shaders], d[:uniforms])
    end

    # Uniforms a program declares and nobody gives; Ren'Py stops there.
    def self.missing(sh, text, samplers)
      given = text.split("\n").map { |l| l.split(" ")[0] } + samplers
      (sh[0] + sh[1]).scan(/\buniform\s+\w+\s+(\w+)/).map { |m| m[0] }.uniq - given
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

module Renpy
  class ATL
    # [shader names, uniforms] for a model inside.
    def shading
      [@shader || [], @uniforms.dup]
    end
  end

  class Nest
    # The inner transforms' uniforms count over the outer ones'.
    def shading
      @all.reverse.map { |pl| pl.shading }.inject { |a, b| [a[0] + b[0], a[1].merge(b[1])] }
    end
  end
end

class RenpyVN
  class Painter
    # d drawn on b, whose top left corner is the screen's (x, y). given:
    # [shaders, uniforms] of the transform around it. keep: b keeps how near
    # it is at each pixel.
    def model_onto(b, d, place, given, x, y, keep = false)
      draw_model(b, d, place, given, x, y, keep)
      drop_temps
    end

    # A model's own u_tex_diffuse, nil without one.
    def model_base(d)
      model_texture(d[:base])
    end

    private

    # Not dropping the scratch bitmaps, which a paint around this one uses.
    def draw_model(b, d, place, given, x, y, keep = false)
      names = given[0] + d[:shaders]
      plain = Renpy::Model.plain?(names)
      return if !plain && shade_model(b, d, names, given[1], place, x, y, keep)
      stage = Renpy::Stage
      near, far = stage.range(place[:lens])
      view = stage.mul(place[:view], place[:model])
      m = stage.mul(stage.offset(-x, -y, 0), stage.mul(place[:proj], view))
      list = Renpy::Model.meshes(d, m, view, model_base(d), plain)
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: a mesh reaches past the file's end" unless b._mesh_blt(list, near, far, keep) || list.empty?
    end

    # The same through the shaders named; false when they do not run here.
    def shade_model(b, d, names, uniforms, place, x, y, keep)
      return false if d[:unshaded] == names
      stage = Renpy::Stage
      g = Renpy::Model.gltf(d)
      return true if g.nil?
      proj = stage.mul(Renpy::Model.clip(b.width, b.height, x, y, place[:lens]), place[:proj])
      own = stage.mul(place[:model], Renpy::Model.upright(d))
      drawn = {}
      list = g.meshes.map do |q|
        sh = Renpy::Shader.effect(Renpy::Model.program(names), uniforms.merge(d[:uniforms]).merge(q[:look]))
        break nil if sh.nil?
        maps = model_maps(d, q, sh, drawn)
        text = model_uniforms(b, sh, maps, stage.mul(own, q[:matrix]), place[:view], proj)
        note_missing(d, sh, text, maps)
        [sh[0], sh[1], text, maps.to_a.flatten(1), q[:both] ? 0 : -1, q[:form], q[:position], q[:uv], q[:normal],
         q[:tangent], q[:index]]
      end
      return true if !list.nil? && b._shade_meshes(list, *Renpy::Model.depth_line(place[:lens]), keep)
      d[:unshaded] = names
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: shader #{names.join(', ')} did not run (no GL here, or it does not build); " \
                   "its texture and colour in a plain light"
      false
    end

    # sampler => bitmap for one mesh: the program's samplers alone. drawn:
    # the displayables already drawn for this model.
    def model_maps(d, q, sh, drawn)
      maps = {}
      sh[4].each { |name, v| maps[name] = drawn[name] ||= model_texture(v) if sampled?(sh, name) }
      q[:images].each { |name, i| maps[name] = Renpy::Model.image(d, i) || white if sampled?(sh, name) }
      if sampled?(sh, "tex0")
        i = q[:images]["u_tex_diffuse"]
        maps["tex0"] = i.nil? ? model_base(d) : Renpy::Model.image(d, i)
        maps["tex0"] ||= white
      end
      maps["u_tex_diffuse"] ||= white if sampled?(sh, "u_tex_diffuse")
      maps.reject { |_, v| v.nil? }
    end

    def sampled?(sh, name)
      sh[0].include?(name) || sh[1].include?(name)
    end

    def white
      return @white unless @white.nil?
      @white = RGSS::Bitmap.new(1, 1)
      @white.fill_rect(0, 0, 1, 1, RGSS::Color.new(255, 255, 255, 255))
      @white
    end

    def model_uniforms(b, sh, maps, model, view, proj)
      sizes = { "tex0" => [b.width, b.height] }
      maps.each { |name, t| sizes[name] = [t.width, t.height] }
      gl = Renpy::Shader
      both = Renpy::Stage.mul(proj, view)
      mats = { "u_transform" => Renpy::Stage.mul(both, model), "u_projectionview" => both, "u_projection" => proj,
               "u_view" => view, "u_model" => model }
      mats.each { |k, m| mats[k] = gl.transposed(m) }
      gl.standard(sh, sizes, mats, [b.width, b.height])
    end

    def note_missing(d, sh, text, maps)
      return if d[:checked] == sh[1]
      d[:checked] = sh[1]
      out = Renpy::Model.missing(sh, text, maps.keys)
      return if out.empty?
      $stderr.puts "[RENPY-MODEL] #{d[:file]}: nothing gives #{out.join(', ')}, where Ren'Py stops; 0 or another texture is read"
    end

    # A displayable as the texture of a model's sampler: drawn once, unless
    # it moves.
    def model_texture(v)
      return nil if v.nil?
      return texture(v) if v.is_a?(String) || (v.is_a?(Renpy::PyNative) && v.kind == :render) || Renpy::PyLib.live?(v)
      return @bases[v] if (@bases ||= {}).key?(v)
      r = Renpy::PyLib.safe_render(v, 64, 64, 0.0, Renpy::PyRef.store || {})
      return @bases[v] = nil if r.nil?
      b = RGSS::Bitmap.new([r.data[:w].round, 1].max, [r.data[:h].round, 1].max)
      # Not paint: that drops the scratch bitmaps of a paint around this one.
      put(b, r, 0, 0, 1.0, 1.0, 255, nil)
      @bases[v] = b
    end

    # A Render with a mesh of its own: a model, or the first Render put
    # into it over a Mesh2. Without a stage around it, it lies flat.
    def put_mesh(dst, d, x, y, zx, zy, alpha, clip)
      m = [zx.to_f, 0.0, 0.0, x.to_f, 0.0, zy.to_f, 0.0, y.to_f, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
      out = temp(dst.width, dst.height)
      if !d[:model].nil?
        # A GLTFModel shown by itself is the stage's, over an empty picture.
        return if dst.width < 2 && dst.height < 2
        draw_model(out, d[:model], Renpy::Model.place(m), [[], {}], 0, 0)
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
      given = pl.nil? ? [[], {}] : pl.shading
      look = sp[:look]
      given = [given[0] + look[:shading][0], look[:shading][1].merge(given[1])] unless look.nil?
      matrix = look.nil? ? nil : look[:matrix]
      names = given[0] + d[:shaders]
      moving = !Renpy::Model.plain?(names) && Renpy::Model.moving?(names, given[1].merge(d[:uniforms]))
      key = [m, [l, t, r, b], cuts_key(cuts), given, moving ? Renpy::Shader.time : nil, matrix]
      if rec[1] != key || !rec[3].equal?(d)
        out = warped_bitmap(rec, r - l, b - t)
        out.clear
        place = Renpy::Model.place(stage.mul(sp[:world], own), sp[:eyes], sp[:proj], sp[:lens])
        painter.model_onto(out, d, place, given, l, t, !solid.nil?)
        light_drawn(out, [matrix, 0.0, nil, nil]) unless matrix.nil?
        cut_depth(out, l, t, [out, l, t], cuts)
        rec[1] = key
        rec[3] = d
      end
      solid[:picture] = [rec[2], l, t] unless solid.nil?
      show_warped(spr, rec, l, t)
    end
  end
end
