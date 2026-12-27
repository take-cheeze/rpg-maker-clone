# The colours, shader, blur and blending of a `camera` or `show layer`
# transform. All but the blur are each picture's own, as Ren'Py hands them down
# to what it draws; the blur is the layer's, which is first put on one picture.
module Renpy
  LAYERS = %w[bottom master transient screens overlay top].freeze

  # Every layer from the back: config.layers between config.bottom_layers and
  # config.top_layers.
  def self.all_layers(store)
    (store["config.bottom_layers"] || LAYERS[0, 1]) + (store["config.layers"] || LAYERS[1..4]) + (store["config.top_layers"] || LAYERS[5..])
  end

  # renpy.add_layer(layer, above=None, below=None, menu_clear=True).
  def self.add_layer(store, layer, above, below)
    layers = store["config.layers"] ||= LAYERS[1..4]
    return if layers.include?(layer)
    at = layers.index(above || below)
    raise ExprError, "renpy.add_layer(#{layer.inspect}): needs above= or below= a layer there is" if at.nil?
    layers.insert(above.nil? ? at : at + 1, layer)
  end
end

class RenpyVN
  class PlayScene
    # Over the say window and the drawn screens, under a menu's.
    OVER_Z = 250
    LAYER_STEP = 100_000

    private

    # Images are kept by their tag, those of another layer than master by
    # "tag onlayer layer". desc: the statement's, for its own onlayer.
    def layer_key(tag, desc = "")
      return tag if tag.nil?
      layer = layer_named(desc) || layer_for(tag)
      return tag if layer == "master"
      return "#{tag} onlayer #{layer}" if Renpy.all_layers(@store).include?(layer)
      $stderr.puts "[RENPY] no layer #{layer.inspect}; #{tag} goes on master"
      tag
    end

    def layer_named(desc)
      words = desc.split
      cut = words.index("onlayer")
      cut.nil? ? nil : words[cut + 1]
    end

    def layer_for(tag)
      own = @store["config.tag_layer"]
      (own.is_a?(Hash) ? own[tag] : nil) || @store["config.default_tag_layer"] || "master"
    end

    def key_layer(key)
      i = key.index(" onlayer ")
      i.nil? ? "master" : key[(i + 9)..]
    end

    def key_tag(key)
      key.split(" onlayer ")[0]
    end

    def keys_on(layer)
      @shown.keys.select { |k| key_layer(k) == layer }
    end

    # The z a layer's images start from, and the viewport they are in: those
    # past the screens go over the windows too.
    def layer_base(layer)
      all = Renpy.all_layers(@store)
      ((all.index(layer) || 0) - (all.index("master") || 0)) * LAYER_STEP
    end

    def layer_sprite(key)
      all = Renpy.all_layers(@store)
      layer = key_layer(key)
      return RGSS::Sprite.new(@viewport) if layer == "master" || (all.index(layer) || 0) <= (all.index("screens") || all.size)
      if @over_viewport.nil?
        @over_viewport = RGSS::Viewport.new(0, 0, RGSS::Graphics.width, RGSS::Graphics.height)
        @over_viewport.z = OVER_Z
      end
      RGSS::Sprite.new(@over_viewport)
    end

    # `scene onlayer` empties one layer.
    def clear_layer(layer)
      return clear_shown if layer == "master" && @shown.keys.all? { |k| key_layer(k) == layer }
      keys_on(layer).each { |k| drop_shown(k) }
      @hiding.keys.each { |k| drop_hiding(k) if key_layer(@hiding[k][2]) == layer } unless @hiding.nil?
    end

    # What is on the overlay and transient layers goes as an interaction ends;
    # a restored state is still at its own.
    def clear_brief_layers
      if @interacted && @shown.keys.any? { |k| key_layer(k) != "master" }
        ((@store["config.overlay_layers"] || ["overlay"]) + (@store["config.transient_layers"] || ["transient"])).each { |l| clear_layer(l) }
      end
      @interacted = true
    end

    # The layers with anything of their own to draw or under a transform.
    def layers_drawn
      (LAYERS_DRAWN + (@layer_tf || {}).keys + @shown.keys.map { |k| key_layer(k) }).uniq
    end

    def layer_players(layer)
      tf = (@layer_tf || {})[layer] || {}
      %w[show_layer camera].flat_map { |k| tf[k].nil? ? [] : tf[k][0] }
    end

    # What the layer's transforms do besides moving it: { tint: what recolour
    # takes but the blur, or nil, matrix:, shading: [names, uniforms], blur:,
    # blend: }; nil for nothing.
    def layer_look(layer)
      players = layer_players(layer)
      return nil if players.empty?
      matrix = nil
      names = []
      uniforms = {}
      players.each do |pl|
        matrix = matrix.nil? ? pl.matrix : Renpy::ColorMatrix.mul(pl.matrix, matrix) unless pl.matrix.nil?
        own = pl.shading
        names += own[0]
        uniforms = own[1].merge(uniforms)
      end
      blur = players.map(&:blur).max
      mode = players.map(&:blend_mode).compact.first
      blend = Renpy::ATL.blend_type(mode, 1.0 - players.inject(1.0) { |c, pl| c * (1.0 - pl.additive) })
      return nil if matrix.nil? && names.empty? && uniforms.empty? && blur <= 0 && blend == 0
      shader = Renpy::Shader.effect(names, uniforms)
      { tint: matrix.nil? && shader.nil? ? nil : [matrix, 0.0, shader, nil], matrix: matrix, shading: [names, uniforms], blur: blur, blend: blend }
    end

    # Each sprite's picture through the layer's colours and shader, and its
    # blending. What the stage draws anew (models, objects in 3D) takes them
    # there. live: pictures that are drawn on again in place.
    def light_sprites(sprites, look, live)
      sprites.each do |spr|
        next if spr.bitmap.nil? || spr.visible == false
        save_sprite(spr, *sprite_pivot(spr))
        spr.blend_type = look[:blend] if look[:blend] != 0 && sprite_num(spr.blend_type, 0) == 0
        next if look[:tint].nil? || (!live && (!model_of(spr).nil? || !space_of(spr).nil?))
        box = spr.src_rect
        keep = [box.x, box.y, box.width, box.height]
        spr.bitmap = lit_picture(spr, look[:tint], live)
        spr.src_rect = RGSS::Rect.new(*keep)
      end
    end

    # [sprite, its picture, the look, the copy, whether drawn this frame]
    def lit_picture(spr, tint, live)
      src = spr.bitmap
      own = (@tinted || []).find { |q| q[0].equal?(spr) }
      rec = lit_record(spr)
      if rec.nil?
        rec = [spr, nil, nil, nil, false]
        (@lit ||= []).push(rec)
        $stderr.puts "[RENPY-LAYER] a picture drawn through its layer's colours or shader"
      end
      state = [tint, own.nil? ? nil : own[2]]
      rec[4] = live || !src.equal?(rec[1]) || state != rec[2] || (!tint[2].nil? && tint[2][3]) || redrawn_in_place?(spr, src, own)
      if rec[4]
        copy = rec[3]
        if copy.nil? || copy.width != src.width || copy.height != src.height
          copy&.dispose
          copy = RGSS::Bitmap.new(src.width, src.height)
        end
        recolour(copy, src, tint)
        rec[1] = src
        rec[2] = state
        rec[3] = copy
      end
      rec[3]
    end

    def lit_record(spr)
      (@lit || []).find { |r| r[0].equal?(spr) }
    end

    # What a 3D thing was drawn as, through the layer's colours.
    def light_drawn(out, tint)
      from = RGSS::Bitmap.new(out.width, out.height)
      from.blt(0, 0, out, RGSS::Rect.new(0, 0, out.width, out.height))
      recolour(out, from, tint)
      from.dispose
    end

    # The layer on one picture, blurred: a sprite in place of its own ones,
    # which hide until unplace_layers. Returns [sprite, whether it changed].
    def blur_sprites(layer, sprites, blur, live)
      seen = sprites.each_with_index.select { |s, _| !s.bitmap.nil? && s.visible != false }
      seen = seen.sort_by { |s, i| [sprite_num(s.z, 0), i] }.map(&:first)
      @blurred ||= {}
      rec = @blurred[layer]
      if rec.nil?
        rec = @blurred[layer] = { spr: RGSS::Sprite.new, state: nil }
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        rec[:spr].bitmap = RGSS::Bitmap.new(w, h)
        $stderr.puts "[RENPY-LAYER] #{layer}: drawn blurred"
      end
      state = [blur, seen.map { |s| sprite_state(s) }]
      changed = live || rec[:state] != state || seen.any? { |s| drawn_anew?(s) }
      if changed
        rec[:state] = state
        blur_onto(rec[:spr].bitmap, seen, blur)
      end
      spr = rec[:spr]
      spr.z = seen.empty? ? 0 : sprite_num(seen[0].z, 0)
      sprites.each do |s|
        save_sprite(s, *sprite_pivot(s))
        s.visible = false
      end
      spr.visible = true
      [spr, changed]
    end

    def blur_onto(out, sprites, blur)
      all = RGSS::Bitmap.new(out.width, out.height)
      sprites.each { |s| stamp_sprite(all, s) }
      out._blur_blt(all, blur)
      all.dispose
    end

    def sprite_state(spr)
      box = spr.src_rect
      warp = (@warped || []).find { |q| q[0].equal?(spr) }
      lit = lit_record(spr)
      tint = (@tinted || []).find { |q| q[0].equal?(spr) }
      [spr.bitmap.object_id, spr.x, spr.y, spr.ox, spr.oy, spr.zoom_x, spr.zoom_y, spr.angle, spr.mirror ? true : false, spr.opacity,
       sprite_num(spr.blend_type, 0), box.x, box.y, box.width, box.height, warp.nil? ? nil : warp[1], lit.nil? ? nil : lit[2], tint.nil? ? nil : tint[2]]
    end

    def drawn_anew?(spr)
      lit = lit_record(spr)
      (!lit.nil? && lit[4]) || redrawn_in_place?(spr, spr.bitmap, (@tinted || []).find { |q| q[0].equal?(spr) })
    end

    # A sprite drawn on a bitmap of the screen's size.
    def stamp_sprite(out, spr)
      box = spr.src_rect
      w = box.width
      h = box.height
      ox, oy = sprite_pivot(spr)
      map = Renpy::Stage.plane(Renpy::Stage::IDENTITY, sprite_plane(spr, ox, oy, w))
      l, t, r, b = Renpy::Stage.reach(map, w, h, 0.5, out.width, out.height)
      inv = r <= l || b <= t || w < 1 || h < 1 ? nil : Renpy::Stage.inverse(map)
      return if inv.nil?
      part = RGSS::Bitmap.new(r - l, b - t)
      part._warp_blt(spr.bitmap, box.x, box.y, w, h, *Renpy::Stage.from(inv, l, t), 0.5, 2.0, nearest?(sprite_player(spr)))
      op = sprite_num(spr.opacity, 255)
      blend = sprite_num(spr.blend_type, 0)
      blend == 0 ? out.blt(l, t, part, RGSS::Rect.new(0, 0, r - l, b - t), op) : out._blend_blt(l, t, part, op, blend)
      part.dispose
    end

    # Forgets the copies for sprites that are gone, or all when no layer has
    # a look; lit and blurred: the ones used this frame.
    def drop_lit(lit, blurred)
      (@lit || []).reject! do |r|
        gone = r[0].disposed? || lit.none? { |s| s.equal?(r[0]) }
        r[3]&.dispose if gone
        gone
      end
      (@blurred || {}).reject! do |layer, r|
        next false if blurred.include?(layer)
        r[:spr].bitmap.dispose
        r[:spr].dispose
        true
      end
    end
  end
end
