class NScripter
  class Screen
    # NSLua's direct drawing (NSD..). Its pictures are NSDraw's buffers: 0 to 15
    # the textures, then the screen drawn on, what NSDPresent has shown of it,
    # and the picture NSDOffMode(true) draws on. The screen starts as a copy of
    # what the window shows, and is gone once NScripter itself draws.
    TEXTURES = 16
    DIRECT = 16
    SHOWN = 17
    OFF = 18
    COPY = 0
    BLEND = 1
    ADD = 2
    MAX_TEXTURE = 4096
    # the author's sample DLL, whose text is drawn here
    FONT_DLL = "deffont.dll"

    def direct(op)
      case op[0]
      when :clear
        fill_direct([0, 0, @w, @h, 0, 0, 0])
      when :fill
        fill_direct(op[1])
      when :load
        load_texture(op[1], op[2])
      when :call
        load_texture(op[1], op[2])
        paint_texture(op[1], op[3], op[4], op[5])
      when :delete
        NSDraw._drop(texture_no(op[1]))
        @texture_files.delete(op[1])
      when :size
        return NSDraw._size(texture_no(op[1]))
      when :blt
        target = direct_target
        no_texture(op[1]) unless NSDraw._blit(target, texture_no(op[1]), op[2], op[3], op[4])
      when :turn
        target = direct_target
        no_texture(op[1]) unless NSDraw._turn(target, texture_no(op[1]), op[2], op[3], op[4])
      when :present
        present(op[1])
      when :off
        @direct_off = op[1]
      when :transition
        direct_transition(op[1], op[2], op[3])
      when :to_bg
        start_direct
        clear_standing("a")
        RGSS.bitmap_set_rgba(@bg.bitmap, NSDraw._rgba(DIRECT))
      when :spec
        return texture_spec(op[1])
      end
      nil
    end

    # Puts what was presented on the window; at the end of a frame, however
    # often it was. Over a picture that is held it goes onto that one.
    def flush_direct
      return unless @direct_dirty
      @direct_dirty = false
      if @holding
        RGSS.bitmap_set_rgba(@overlay.bitmap, NSDraw._rgba(SHOWN))
      else
        show_direct
      end
    end

    # NScripter draws, or Lua has returned.
    def end_direct
      return unless @direct_open
      @direct_open = false
      @direct_dirty = false
      @direct.visible = false
    end

    def direct_open?
      @direct_open
    end

    # The bitmap of a `nsd:number` spec.
    def texture_image(file)
      no = file[4, file.size - 4].to_i
      size = NSDraw._size(texture_no(no))
      raise NScr::Error, "no NSD texture #{no}" if size.nil?
      out = RGSS::Bitmap.new(size[0], size[1])
      RGSS.bitmap_set_rgba(out, NSDraw._rgba(no))
      out
    end

    private

    def init_direct
      @direct = RGSS::Sprite.new(@viewport)
      @direct.z = TEXT_Z + 2
      @direct.visible = false
      @direct_open = false
      @direct_dirty = false
      @direct_off = false
      # texture number => its picture's file, if it is one unchanged
      @texture_files = {}
      @direct_said = {}
    end

    def say_direct(message)
      return if @direct_said.key?(message)
      @direct_said[message] = true
      $stderr.puts "[NSCR] #{message}"
    end

    def texture_no(no)
      raise NScr::Error, "texture #{no}: 0 to #{TEXTURES - 1}" if no < 0 || no >= TEXTURES
      no
    end

    def no_texture(no)
      say_direct("NSD: nothing is loaded in texture #{no}")
    end

    def black
      [0, 0, 0, 255].pack("C4") * (@w * @h)
    end

    def start_direct
      return if @direct_open
      snap = RGSS::Graphics.snap_to_bitmap
      if snap.nil?
        say_direct("NSD: the screen cannot be read here; it starts black")
        picture = black
      else
        picture = RGSS.bitmap_rgba(snap)
        snap.dispose
      end
      NSDraw._put(DIRECT, @w, @h, picture)
      NSDraw._put(SHOWN, @w, @h, picture)
      @direct_open = true
    end

    def direct_target
      if @direct_off
        NSDraw._put(OFF, @w, @h, black) if NSDraw._size(OFF).nil?
        return OFF
      end
      start_direct
      DIRECT
    end

    def fill_direct(rect)
      NSDraw._fill(direct_target, rect)
    end

    def present(rect)
      if @direct_off
        say_direct("NSDPresent does nothing after NSDOffMode(true)")
        return
      end
      start_direct
      rect = [0, 0, @w, @h] if rect.nil?
      left, top, right, bottom = rect
      NSDraw._blit(SHOWN, DIRECT, [left, top, right - left, bottom - top, left, top], COPY, 255)
      @direct_dirty = true
    end

    def show_direct
      @direct.bitmap = RGSS::Bitmap.new(@w, @h) if @direct.bitmap.nil?
      RGSS.bitmap_set_rgba(@direct.bitmap, NSDraw._rgba(SHOWN))
      @direct.visible = true
    end

    # From the screen as it is to the picture drawn off it, which is the
    # screen drawn on from then on.
    def direct_transition(number, ms, mask)
      hold_screen
      NSDraw._put(OFF, @w, @h, black) if NSDraw._size(OFF).nil?
      picture = NSDraw._rgba(OFF)
      NSDraw._put(DIRECT, @w, @h, picture)
      NSDraw._put(SHOWN, @w, @h, picture)
      @direct_open = true
      @direct_dirty = false
      show_direct
      run_effect(number, ms, mask)
    end

    # A picture file, or `*width,height[,r,g,b,a]`, transparent without a
    # colour.
    def load_texture(no, spec)
      texture_no(no)
      NSDraw._drop(no)
      @texture_files.delete(no)
      if spec.start_with?("*")
        v = spec[1, spec.size - 1].split(",").map { |part| part.to_i }
        w = v[0] || 0
        h = v[1] || 0
        raise NScr::Error, "a texture of #{w}x#{h}" if w < 1 || h < 1 || w > MAX_TEXTURE || h > MAX_TEXTURE
        colour = v.size < 5 ? [0, 0, 0, 0] : [v[2], v[3], v[4], v[5] || 255]
        NSDraw._put(no, w, h, colour.pack("C4") * (w * h))
        return
      end
      image = load_image(spec, "copy", "NSDLoad #{no}")
      return if image.nil?
      NSDraw._put(no, image.width, image.height, RGSS.bitmap_rgba(image))
      image.dispose
      @texture_files[no] = spec
    end

    def texture_spec(no)
      return @texture_files[no] if @texture_files.key?(no)
      NSDraw._size(texture_no(no)).nil? ? nil : "nsd:#{no}"
    end

    # NSDCall: void function(B G R A bytes, width, height, parameter).
    def paint_texture(no, dll, function, param)
      size = NSDraw._size(no)
      return if size.nil?
      @texture_files.delete(no)
      name = dll.tr("\\", "/").split("/").last || ""
      if name.downcase == FONT_DLL && function == "Font"
        draw_font(no, size, param || "")
        return
      end
      drawn = @plugins.paint(dll, function, size[0], size[1], NSDraw._swap(NSDraw._rgba(no)), param)
      if drawn.nil?
        say_direct("NSDCall: #{dll} is not run (docs/nscr-dll.md)")
      elsif !NSDraw._put(no, size[0], size[1], NSDraw._swap(drawn))
        say_direct("NSDCall: #{dll} gave a picture of another size")
      end
    end

    # A character stretched to its cell, as Windows does for a font's width.
    def draw_cell(image, x, y, width, height, ch)
      natural = NScr.cell_width(ch) * height / 2
      return image.draw_text(x, y, width + height, height, ch) if natural == width || natural < 1
      cell = RGSS::Bitmap.new(natural, height)
      cell.font.size = height
      cell.font.color = image.font.color
      cell.draw_text(0, 0, natural + height, height, ch)
      image.stretch_blt(RGSS::Rect.new(x, y, width, height), cell, RGSS::Rect.new(0, 0, natural, height))
      cell.dispose
    end

    # `width,height,text`: half-width cells of that size, `%#rrggbb` a colour,
    # `%%` a percent sign, wrapped at the texture's edge.
    def draw_font(no, size, param)
      first = param.index(",")
      second = first.nil? ? nil : param.index(",", first + 1)
      raise NScr::Error, "#{FONT_DLL}: width,height,text expected" if second.nil?
      fw = param[0, first].to_i
      fh = param[first + 1, second - first - 1].to_i
      raise NScr::Error, "#{FONT_DLL}: characters of #{fw}x#{fh}" if fw < 1 || fh < 1
      image = texture_image("nsd:#{no}")
      image.font.size = fh
      image.font.color = Screen.color("#ffffff")
      chars = NScr.utf8_chars(param[second + 1, param.size - second - 1])
      x = 0
      y = 0
      i = 0
      while i < chars.size
        ch = chars[i]
        i += 1
        if ch == "\n"
          x = 0
          y += fh
          next
        end
        if ch == "%"
          ch = chars[i]
          i += 1
          if ch == "#"
            image.font.color = Screen.color("#" + (chars[i, 6] || []).join)
            i += 6
            next
          end
          raise NScr::Error, "#{FONT_DLL}: %#{ch} is not a command" unless ch == "%"
        end
        width = NScr.cell_width(ch) * fw
        if x + width > size[0]
          x = 0
          y += fh
        end
        break if y >= size[1]
        draw_cell(image, x, y, width, fh, ch)
        x += width
      end
      NSDraw._put(no, size[0], size[1], RGSS.bitmap_rgba(image))
      image.dispose
    end
  end
end
