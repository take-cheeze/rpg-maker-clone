# frozen_string_literal: true

# The text and stretching functions of TRGSSX.dll (KGC's bitmap extension, which many Japanese RPG Maker XP games draw all
# their text with), for a game run without a host for its DLLs (docs/rgss-dll.md): their text would not appear at all.
# With a host, the real DLL answers. The font comes from the bitmap itself, where the script takes its arguments from.
class Win32API
  module Trgssx
    FRAME = 0x20
    SHADOW = 0x10
    AROUND = [[0, -1], [-1, 0], [1, 0], [0, 1]].freeze
    BELOW = [[1, 1]].freeze
    @seen = []

    class << self
      # The script hands the DLL `[object_id, width, height].pack('l!3')`, made just before the call: the bitmaps whose
      # object_id was read last are enough to find it by.
      def seen(bitmap, id)
        @seen.shift if @seen.size >= 8
        @seen << [id, bitmap]
        id
      end

      def bitmap(info) = find(info.unpack('l!3')[0])

      def find(id)
        found = @seen.reverse.find { |entry| entry[0] == id || [entry[0]].pack('l!').unpack('l!')[0] == id }
        found && !found[1].disposed? ? found[1] : nil
      end

      def draw_text(info, x, y, width, height, text, _name, _size, colors, align, flags)
        target = bitmap(info)
        return -1 unless target

        main, _gradation, edge, = colors.unpack('l!4')
        font = target.font
        own = font.color
        around = flags & FRAME != 0 ? AROUND : flags & SHADOW != 0 ? BELOW : nil
        if around
          font.color = color(edge)
          around.each { |dx, dy| target._draw_text(x + dx, y + dy, width, height, text, align) }
        end
        font.color = color(main)
        target._draw_text(x, y, width, height, text, align)
        font.color = own
        0
      end

      def text_size(info, text, _name, _size, _flags, size)
        target = bitmap(info)
        return -1 unless target

        rect = target._text_size(text)
        size.replace([rect.width, rect.height].pack('l!2'))
        0
      end

      def stretch(info, x, y, width, height, source, sx, sy, swidth, sheight, opacity)
        target = bitmap(info)
        from = bitmap(source)
        return -1 unless target && from

        target.stretch_blt(Rect.new(x, y, width, height), from, Rect.new(sx, sy, swidth, sheight), opacity)
        0
      end

      private

      def color(argb)
        Color.new((argb >> 16) & 255, (argb >> 8) & 255, argb & 255, (argb >> 24) & 255)
      end
    end
  end

  fallback('TRGSSX', 'DrawTextFastA') { |*args| Trgssx.draw_text(*args) }
  fallback('TRGSSX', 'DrawTextNAA') { |*args| Trgssx.draw_text(*args) }
  fallback('TRGSSX', 'GetTextSizeA') { |*args| Trgssx.text_size(*args) }
  fallback('TRGSSX', 'StretchBltR') { |*args| Trgssx.stretch(*args) }
end

class RGSS::Bitmap
  # The script replaces these two with calls of the DLL.
  alias_method :_draw_text, :draw_text
  alias_method :_text_size, :text_size

  # A DLL that draws on a bitmap is handed its `object_id` (Win32API::Bitmaps, in the builds that can start a host).
  def object_id
    hosted = Win32API.const_defined?(:Bitmaps) ? Win32API::Bitmaps.object_id_of(self) : nil
    hosted || Win32API::Trgssx.seen(self, __id__)
  end
end
