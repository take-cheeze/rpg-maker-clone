# Ponscripter (a `.utf` or pscript.dat script): text is laid out in pixels with
# the font's own widths, and `~...~` blocks choose the font and size.
module NScr
  class Interpreter
    LBRACE = 0x7b
    RBRACE = 0x7d

    # Font slots count in bits: italic, bold, display face.
    SLOT_ITALIC = 1
    SLOT_BOLD = 2
    SLOT_DISPLAY = 4

    # Answers width(ch, face) in pixels; without one a half-width letter is
    # taken to be half the size wide.
    attr_writer :measure

    def reset_style
      @slot = 0
      @size = nil # nil: the window's
      @indent = 0
      @dy = 0
    end

    # [font file, size, italic, bold]; the last two are drawn by hand only
    # when the slot has no file.
    def face
      [@fonts[@slot] || "face#{@slot}.ttf", @size || @fh,
       @slot & SLOT_ITALIC != 0, @slot & SLOT_BOLD != 0]
    end

    def advance(ch)
      return NScr.cell_width(ch) unless @ponscripter
      w = @measure.nil? ? NScr.cell_width(ch) * (@size || @fh) / 2 : @measure.width(ch, face)
      w + @sx
    end

    # Where a row ends, in the units @tx counts: pixels here, else half cells.
    def right_edge
      @ponscripter ? @cols * (@fw + @sx) : @cols * 2
    end

    # A `~...~` block at @pos; `~~` is a tilde.
    def style_tags
      @pos += 1
      if peek == TILDE
        @pending << next_char
        return
      end
      from = @pos
      @pos += 1 while @pos < @len && @src.getbyte(@pos) != TILDE
      apply_tags(@src.byteslice(from, @pos - from))
      @pos += 1
    end

    def apply_tags(tags)
      chars = NScr.utf8_chars(tags)
      i = 0
      n = chars.size
      while i < n
        tag = chars[i]
        i += 1
        sign = ""
        if (tag == "x" || tag == "y") && (chars[i] == "+" || chars[i] == "-")
          sign = chars[i]
          i += 1
        end
        digits = ""
        while i < n && chars[i] >= "0" && chars[i] <= "9"
          digits += chars[i]
          i += 1
        end
        apply_tag(tag, sign, digits.to_i)
      end
    end

    def apply_tag(tag, sign, value)
      base = @fh
      case tag
      when "c" then @slot = value & 7
      when "d" then @slot = 0
      when "r" then @slot &= ~SLOT_ITALIC
      when "i" then @slot ^= SLOT_ITALIC
      when "t" then @slot &= ~SLOT_BOLD
      when "b" then @slot ^= SLOT_BOLD
      when "f" then @slot &= ~SLOT_DISPLAY
      when "s" then @slot ^= SLOT_DISPLAY
      when "=" then @size = value == 0 ? nil : value
      when "%" then @size = base * value / 100
      when "+" then @size = (@size || base) + value
      when "-" then @size = (@size || base) - value
      when "n" then @indent = @tx
      when "u" then @indent = 0
      when "x" then @tx = sign == "+" ? @tx + value : sign == "-" ? @tx - value : value
      when "y" then move_down(sign, value)
      end
    end

    # y positions are pixels below the window's top: the row, and what is left.
    def move_down(sign, value)
      height = @fh + @sy
      y = @ty * height + @dy
      y = sign == "+" ? y + value : sign == "-" ? y - value : value
      @ty = y / height
      @dy = y % height
    end

    # The pixels `line` takes, following its tags without keeping them.
    def line_width(line)
      slot = @slot
      size = @size
      width = 0
      inside = false
      tags = ""
      NScr.utf8_chars(line).each do |ch|
        if ch == "~"
          apply_sizes(tags) if inside
          inside = !inside
          tags = ""
        elsif inside
          tags += ch
        elsif !(ch == "^" || ch == "\\" || ch == "@" || ch == "/")
          width += advance(ch)
        end
      end
      @slot = slot
      @size = size
      width
    end

    # Only what changes a width: the tags that move the cursor are left out.
    def apply_sizes(tags)
      tx = @tx
      ty = @ty
      dy = @dy
      indent = @indent
      apply_tags(tags)
      @tx = tx
      @ty = ty
      @dy = dy
      @indent = indent
    end

    # `{$var}` or `{%var}` in a text line.
    def braced_variable?
      @src.getbyte(@pos) == LBRACE && (@src.getbyte(@pos + 1) == DOLLAR || @src.getbyte(@pos + 1) == PERCENT)
    end

    def braced_variable
      string = @src.getbyte(@pos + 1) == DOLLAR
      @pos += 2
      no = var_no
      expect(RBRACE, "`}`")
      @pending.concat(NScr.utf8_chars(string ? str(no) : num(no).to_s))
    end
  end
end
