# The right-click menu and the screens it leads to: the save and load slots,
# the pages already read, and the picture with its text window taken away.
class NScripter
  class Menu
    ROW_ON = "#ffffff"
    ROW_OFF = "#a0a0a0"
    ROW_EMPTY = "#606060"
    NO_SAVE = "－－－－"

    def initialize(screen, interp, width, height)
      @screen = screen
      @interp = interp
      @w = width
      @h = height
      @sprite = RGSS::Sprite.new(screen.viewport)
      @sprite.z = TEXT_Z + 100
      @sprite.bitmap = RGSS::Bitmap.new(width, height)
      @sprite.visible = false
      @mode = nil
      @standalone = false
      @rows = []
      @index = 0
      @page = 0
      @heading = []
    end

    def open?
      !@mode.nil?
    end

    # mode: "rmenu", "save", "load", "lookback" or "windowerase". A standalone
    # screen (`systemcall`) closes on cancel instead of going back to the menu.
    def open(mode, standalone)
      @standalone = standalone
      enter(mode)
    end

    # A yes / no box: ends with [:answer, true] or [:answer, false].
    def ask(text, title, labels)
      @standalone = true
      @mode = "ask"
      @index = 0
      @heading = title.empty? ? [] : [title]
      @heading += text.split("\n")
      @rows = [[labels[0], true]]
      @rows << [labels[1], false] if labels.size > 1
      @sprite.visible = true
      draw
    end

    # One frame of input. Returns nil while the menu goes on, or what it ended
    # with: [:close], [:save, slot], [:load, slot], [:reset], [:skip],
    # [:autoplay],
    # [:end], [:answer, yes].
    def update(clicked, confirm, cancel, up, down, x, y)
      case @mode
      when "lookback"
        if up
          show_page(@page - 1) if @page > 0
        elsif down || clicked || confirm
          return back if @page >= @screen.history_size - 1
          show_page(@page + 1)
        elsif cancel
          return back
        end
      when "windowerase"
        return back if clicked || confirm || cancel
      else
        return back if cancel
        hover = row_at(x, y)
        index = @index
        if up
          index = (index - 1) % @rows.size
        elsif down
          index = (index + 1) % @rows.size
        elsif !hover.nil?
          index = hover
        end
        if index != @index
          @index = index
          draw
        end
        return pick if confirm || (clicked && !hover.nil?)
      end
      nil
    end

    private

    def enter(mode)
      @mode = mode
      @index = 0
      case mode
      when "lookback"
        @sprite.visible = false
        return back if @screen.history_size == 0
        show_page(@screen.history_size - 1)
      when "windowerase"
        @sprite.visible = false
        @screen.show_text(false)
      else
        @rows = mode == "rmenu" ? @interp.rmenu : slot_rows
        @sprite.visible = true
        draw
      end
      nil
    end

    def slot_rows
      rows = []
      (1..@interp.save_slots).each do |slot|
        title = @interp.slot_title(slot)
        rows << ["#{@interp.save_names[2]}#{slot}　#{title || NO_SAVE}", title.nil? ? nil : slot]
      end
      rows
    end

    def show_page(page)
      @page = page
      @screen.show_page(page)
    end

    # Cancel: back to the menu a screen came from, or out.
    def back
      @screen.show_current
      return enter("rmenu") if @mode != "rmenu" && !@standalone
      asked = @mode == "ask"
      close
      asked ? [:answer, false] : [:close]
    end

    def close
      @mode = nil
      @sprite.visible = false
    end

    def pick
      row = @rows[@index]
      case @mode
      when "ask"
        close
        [:answer, row[1]]
      when "save"
        close
        [:save, @index + 1]
      when "load"
        return nil if row[1].nil?
        close
        [:load, row[1]]
      else
        pick_menu(row[1])
      end
    end

    def pick_menu(kind)
      case kind
      when "save"
        enter(kind)
      when "load"
        enter(kind)
      when "lookback"
        enter(kind)
      when "windowerase"
        enter(kind)
      when "reset"
        close
        [:reset]
      when "skip"
        close
        [:skip]
      when "automode"
        close
        [:autoplay]
      when "end"
        close
        [:end]
      else
        $stderr.puts "[NSCR] rmenu: #{kind}: unsupported entry"
        nil
      end
    end

    def row_height
      @interp.font_height + 10
    end

    def top
      (@h - @rows.size * row_height) / 2
    end

    def row_at(x, y)
      return nil if x.nil? || y.nil? || x < @w / 4 || x >= @w * 3 / 4
      i = (y - top) / row_height
      y >= top && i < @rows.size ? i : nil
    end

    def draw
      b = @sprite.bitmap
      b.clear
      b.fill_rect(0, 0, @w, @h, RGSS::Color.new(0, 0, 0, 200))
      font = b.font
      font.size = @interp.font_height
      if @mode == "ask"
        font.color = Screen.color(ROW_ON)
        @heading.each_with_index do |line, i|
          b.draw_text(0, top - row_height * (@heading.size + 1 - i), @w, row_height, line, 1)
        end
      elsif @mode != "rmenu"
        font.color = Screen.color(ROW_ON)
        b.draw_text(0, top - row_height * 2, @w, row_height, @interp.save_names[@mode == "save" ? 0 : 1], 1)
      end
      @rows.each_with_index do |row, i|
        colour = i == @index ? ROW_ON : ROW_OFF
        colour = ROW_EMPTY if @mode == "load" && row[1].nil? && i != @index
        font.color = Screen.color(colour)
        b.draw_text(0, top + i * row_height, @w, row_height, row[0], 1)
      end
    end
  end

  # The box of a `textfield` or `input` (wait, see NScr::Interpreter#run).
  # Enter ends it.
  class Field
    BLINK = 30

    attr_reader :text

    def initialize(viewport, wait, width, height)
      _kind, @text, @title, rect, font, @limit = wait
      # as a Windows font has it, the width is a half-width character's
      @fw, @fh = font.nil? ? [12, 24] : font
      @fh = 1 if @fh < 1
      # `input` has no place of its own
      rect = [width / 4, height / 2 - @fh, width * 3 / 4, height / 2 + 4] if rect.nil?
      @w = [rect[2] - rect[0], 4].max
      @h = [rect[3] - rect[1], 4].max
      @top = @title.nil? ? 0 : @fh + 8
      @sprite = RGSS::Sprite.new(viewport)
      @sprite.z = TEXT_Z + 100
      @sprite.x = rect[0]
      @sprite.y = rect[1] - @top
      @sprite.bitmap = RGSS::Bitmap.new(@w, @h + @top)
      @frames = 0
      draw
    end

    # One frame, with what was typed in it; true once Enter ended the text.
    def update(typed)
      NScr.utf8_chars(typed).each do |c|
        return true if c == "\n"
        chars = NScr.utf8_chars(@text)
        if c == "\b"
          @text = chars[0, chars.size - 1].join unless chars.empty?
        elsif @limit <= 0 || chars.size < @limit
          @text += c
        end
      end
      @frames = typed.empty? ? @frames + 1 : 0
      draw if @frames % BLINK == 0
      false
    end

    def dispose
      @sprite.bitmap.dispose
      @sprite.dispose
    end

    private

    def draw
      out = @sprite.bitmap
      out.fill_rect(0, 0, @w, @h + @top, RGSS::Color.new(0, 0, 0, 255))
      out.fill_rect(1, @top + 1, @w - 2, @h - 2, RGSS::Color.new(255, 255, 255, 255))
      out.font.size = @fh
      out.font.bold = false
      unless @title.nil?
        out.font.color = RGSS::Color.new(255, 255, 255, 255)
        out.draw_text(4, 0, @w - 4, @top, @title)
      end
      # the end of a text longer than the box stays in sight
      chars = NScr.utf8_chars(@text)
      room = [(@w - 6) / [@fw, 1].max, 1].max
      from = chars.size
      used = 0
      while from > 0 && used + NScr.cell_width(chars[from - 1]) <= room
        from -= 1
        used += NScr.cell_width(chars[from])
      end
      out.font.color = RGSS::Color.new(0, 0, 0, 255)
      x = 2
      y = @top + (@h - @fh) / 2
      while from < chars.size
        out.draw_text(x, y, @fw * 2, @fh, chars[from])
        x += NScr.cell_width(chars[from]) * @fw
        from += 1
      end
      out.fill_rect(x, @top + 3, 1, @h - 6, out.font.color) if (@frames / BLINK).even?
    end
  end
end
