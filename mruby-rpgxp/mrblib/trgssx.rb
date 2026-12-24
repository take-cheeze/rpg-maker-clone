# frozen_string_literal: true

# TRGSSX.dll (KGC's bitmap extension, which many Japanese RPG Maker XP games draw all their text with), for a game run
# without a host for its DLLs (docs/rgss-dll.md): their text would not appear at all. With a host, the real DLL answers.
# The font comes from the bitmap itself, where the script takes its arguments from.
class Win32API
  module Trgssx
    FRAME = 0x20
    SHADOW = 0x10
    AROUND = [[0, -1], [-1, 0], [1, 0], [0, 1]].freeze
    BELOW = [[1, 1]].freeze
    INVALID_PARAMETER = 1
    FAILED = 258
    NEAREST = 5
    SMOOTH = [2, 4].freeze
    HALF_TURN = 3.141592653589793
    @seen = []
    @interpolation = 0
    @smoothing = 0

    class << self
      # The quality GDI+ is asked for: IM_* and SM_* in the script.
      attr_reader :interpolation, :smoothing

      def interpolation=(mode)
        @interpolation = mode if mode.between?(-1, 7)
      end

      def smoothing=(mode)
        @smoothing = mode if mode.between?(-1, 5)
      end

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

      # BlendBlt, RopBlt, and ClipBlt with a region's rows.
      def copy(info, x, y, width, height, source, sx, sy, operation, rows = nil)
        target = bitmap(info)
        from = bitmap(source)
        return -1 unless target && from
        return INVALID_PARAMETER if width <= 0 || height <= 0

        RGSS.bitmap_copy(target, x, y, width, height, from, sx, sy, operation, rows) ? 0 : FAILED
      end

      def clip(info, x, y, width, height, source, sx, sy, region)
        rows = region == 0 ? nil : Region.rows(region)
        copy(info, x, y, width, height, source, sx, sy, 0, rows)
      end

      def skew(info, x, y, source, sx, sy, width, height, slope, opacity)
        target = bitmap(info)
        from = bitmap(source)
        return -1 unless target && from

        RGSS.bitmap_skew(target, x, y, from, sx, sy, width, height, slope, opacity, interpolation == NEAREST)
        0
      end

      def outline(info, points, color, width, spoke = false)
        target = bitmap(info)
        return -1 unless target

        RGSS.bitmap_draw_polygon(target, points, color, width, spoke, SMOOTH.include?(smoothing))
        0
      end

      def fill(info, points, inner, outer, mode, circle = nil)
        target = bitmap(info)
        return -1 unless target

        RGSS.bitmap_fill_polygon(target, points, inner, outer, mode == 1, SMOOTH.include?(smoothing), circle)
        0
      end

      # `count` corners clockwise from the top. The DLL works its angles out in single precision, and which corner a
      # pixel's rounding moves depends on it.
      def corners(x, y, radius, count)
        return [] if count <= 0

        (0...count).flat_map do |i|
          angle = single(2 * HALF_TURN / count * i - HALF_TURN / 2)
          [x + (single(Math.cos(angle)) * radius).to_i, y + (single(Math.sin(angle)) * radius).to_i]
        end
      end

      def save(name, info)
        target = bitmap(info)
        target ? write_bmp(name, target) : -1
      end

      # TCap.dll's CaptureA: the screen as it was last drawn.
      def capture(name)
        shot = RGSS::Graphics.send(:snap_to_bitmap)
        return -1 unless shot

        result = write_bmp(name, shot)
        shot.dispose
        result
      end

      # Point structures of two longs, which are 32 bits wide to Windows, as the engine's natives read them.
      def points(packed, count)
        packed.byteslice(0, count * [0, 0].pack('l!2').bytesize).unpack('l!*').pack('l*')
      end

      private

      def write_bmp(name, bitmap)
        at = Windows.text(name).dup.force_encoding('UTF-8').tr('\\', '/')
        File.open(at, 'wb') { |io| io.write(RGSS.bitmap_bmp(bitmap)) }
        0
      rescue SystemCallError, IOError
        -1
      end

      def single(value) = [value].pack('e').unpack('e')[0]

      def color(argb)
        Color.new((argb >> 16) & 255, (argb >> 8) & 255, argb & 255, (argb >> 24) & 255)
      end
    end
  end

  fallback('TRGSSX', 'DrawTextFastA') { |*args| Trgssx.draw_text(*args) }
  fallback('TRGSSX', 'DrawTextNAA') { |*args| Trgssx.draw_text(*args) }
  fallback('TRGSSX', 'GetTextSizeA') { |*args| Trgssx.text_size(*args) }
  fallback('TRGSSX', 'StretchBltR') { |*args| Trgssx.stretch(*args) }
  fallback('TRGSSX', 'BlendBlt') { |*args| args[8].between?(0, 4) ? Trgssx.copy(*args) : Trgssx::FAILED }
  fallback('TRGSSX', 'RopBlt') { |*args| args[8] > 4 ? Trgssx.copy(*args) : Trgssx::FAILED }
  fallback('TRGSSX', 'ClipBlt') { |*args| Trgssx.clip(*args) }
  fallback('TRGSSX', 'SkewBltR') { |*args| Trgssx.skew(*args) }
  fallback('TRGSSX', 'DrawPolygon') do |info, points, count, color, width|
    Trgssx.outline(info, Trgssx.points(points, count), color, width)
  end
  fallback('TRGSSX', 'FillPolygon') do |info, points, count, inner, outer, mode|
    Trgssx.fill(info, Trgssx.points(points, count), inner, outer, mode)
  end
  fallback('TRGSSX', 'DrawRegularPolygon') do |info, x, y, radius, count, color, width|
    Trgssx.outline(info, Trgssx.corners(x, y, radius, count).pack('l*'), color, width)
  end
  fallback('TRGSSX', 'FillRegularPolygon') do |info, x, y, radius, count, inner, outer, mode|
    Trgssx.fill(info, Trgssx.corners(x, y, radius, count).pack('l*'), inner, outer, mode, [x, y, radius].pack('l3'))
  end
  fallback('TRGSSX', 'DrawSpoke') do |info, x, y, radius, count, color, width|
    Trgssx.outline(info, ([x, y] + Trgssx.corners(x, y, radius, count)).pack('l*'), color, width, true)
  end
  fallback('TRGSSX', 'SaveToBitmapA') { |name, info| Trgssx.save(name, info) }
  fallback('TRGSSX', 'GetInterpolationMode') { Trgssx.interpolation }
  fallback('TRGSSX', 'SetInterpolationMode') { |mode| Trgssx.interpolation = mode }
  fallback('TRGSSX', 'GetSmoothingMode') { Trgssx.smoothing }
  fallback('TRGSSX', 'SetSmoothingMode') { |mode| Trgssx.smoothing = mode }
  fallback('TRGSSX', 'DllGetVersion') { 42 }

  # KGC's screenshot DLL. The window it is told to capture can only be the game's.
  fallback('TCap', 'CaptureA') { |_window, name, _client, _code_page| Trgssx.capture(name) }
  fallback('TCap', 'DllGetVersion') { 100 }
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
