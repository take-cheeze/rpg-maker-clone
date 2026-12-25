# frozen_string_literal: true

# What scripts read and save pictures with (docs/rgss-dll.md): the memory behind a Bitmap, the device contexts and
# bitmaps of gdi32.dll, and the part of gdiplus.dll that writes image files. The window is the game's picture.
class Win32API
  # The memory RGSS keeps a Bitmap in, for a game without a host for its DLLs. A script starts at object_id * 2 and
  # follows pointers at +16, +8 and +16 to the pixels, as tools/rgss-dll-host/protocol.hpp lays them out.
  module Memory
    OBJECTS = 0x3000_0000
    PIXELS = 0x4000_0000
    PIXELS_END = 0x7000_0000
    BLOCK = 128
    HOLDER = 32
    INFO = 48
    HEADER = 80
    # Bitmaps are kept from being collected while a script may still use their address: the last few.
    KEPT = 16

    # Pixels at an address; `down` has the top row first, `opaque` holds no alpha.
    class Area
      attr_reader :address, :size, :bitmap, :down, :opaque

      def initialize(address, bitmap, down, opaque)
        @address = address
        @size = bitmap.width * bitmap.height * 4
        @bitmap = bitmap
        @down = down
        @opaque = opaque
      end

      def cover?(address) = address >= @address && address < @address + @size
    end

    @last = 0
    @held = {}
    @areas = []
    @next = PIXELS

    class << self
      def next_number = @last += 1

      # What stands for `object_id` to a script that goes on to the memory: half an address.
      def id_of(bitmap)
        number = bitmap._memory_number
        @held.delete(number)
        @held.delete(@held.keys.first) if @held.size >= KEPT
        @held[number] = bitmap
        (OBJECTS + number * BLOCK) >> 1
      end

      # Room for a bitmap's pixels at an address of their own.
      def add(bitmap, down, opaque)
        size = (bitmap.width * bitmap.height * 4 + 15) & ~15
        @next = PIXELS if @next + size > PIXELS_END
        @areas.shift if @areas.size >= KEPT
        @areas << Area.new(@next, bitmap, down, opaque)
        @next += size
        @areas.last
      end

      def remove(bitmap) = @areas.delete_if { |area| area.bitmap.equal?(bitmap) }

      # nil where no bitmap is.
      def read(address, size)
        if address >= OBJECTS && address < PIXELS
          number, at = (address - OBJECTS).divmod(BLOCK)
          bitmap = @held[number]
          return bitmap && !bitmap.disposed? ? block(bitmap, OBJECTS + number * BLOCK).byteslice(at, size) : nil
        end
        area = area_at(address)
        area && RGSS.bitmap_bits(area.bitmap, 32, area.down, address - area.address, size)
      end

      # Whether there was a bitmap to write to.
      def write(address, bytes)
        area = area_at(address)
        return false unless area

        RGSS.bitmap_set_bits(area.bitmap, 32, area.down, address - area.address, bytes, area.opaque)
        true
      end

      private

      def area_at(address)
        area = @areas.find { |a| a.cover?(address) }
        area && !area.bitmap.disposed? ? area : nil
      end

      def block(bitmap, base)
        area = @areas.find { |a| a.bitmap.equal?(bitmap) } || add(bitmap, false, false)
        stride = bitmap.width * 4
        words = Array.new(BLOCK / 4, 0)
        words[16 / 4] = base + HOLDER
        words[(HOLDER + 8) / 4] = base + INFO
        words[(INFO + 8) / 4] = base + HEADER
        words[(INFO + 12) / 4] = area.address + stride * (bitmap.height - 1)
        words[(INFO + 16) / 4] = area.address
        header = [40, bitmap.width, bitmap.height, 1 | (32 << 16), 0, area.size]
        header.each_with_index { |word, i| words[HEADER / 4 + i] = word }
        words.pack('V*')
      end
    end
  end

  # Device contexts and bitmaps. A bitmap of GDI has no alpha: its fourth byte reads as 255 here.
  module Gdi
    # A device context: the window's, or one with a bitmap of its own to draw on.
    class Context
      attr_reader :screen
      attr_accessor :selected

      def initialize(screen)
        @screen = screen
        @selected = STOCK
      end
    end

    # A device-independent bitmap's BITMAPINFOHEADER. `rows` counts from the bottom whichever way they are stored.
    class Header
      attr_reader :width, :height, :bits, :down

      def initialize(info)
        _size, @width, height, _planes, @bits, = info.unpack('Vl2v2')
        @down = height < 0
        @height = height.abs
      end

      def known? = [24, 32].include?(@bits)
      def stride = (@width * @bits / 8 + 3) / 4 * 4

      # Where `lines` rows from row `start` up begin, in a bitmap of `height` rows stored this way.
      def offset(height, start, lines) = (@down ? height - start - lines : start) * stride
    end

    # What a context holds before a bitmap is put into it.
    STOCK = 0x0100_0000
    SRCCOPY = 0x00CC_0020
    CAPTUREBLT = 0x4000_0000
    BLACKNESS = 0x0000_0042
    WHITENESS = 0x00FF_0062
    BITFIELDS = 3
    @objects = {}
    @last = STOCK

    class << self
      def context(screen) = add(Context.new(screen))

      def bitmap(width, height)
        return 0 if width <= 0 || height <= 0

        bitmap = RGSS::Bitmap.new(width, height)
        bitmap.fill_rect(0, 0, width, height, RGSS::Color.new(0, 0, 0, 255))
        add(bitmap)
      end

      # The bitmap that was in the context before.
      def select(context, handle)
        context = context_of(context)
        return 0 unless context && !context.screen && (handle == STOCK || bitmap_of(handle))

        old = context.selected
        context.selected = handle
        old
      end

      # 1 if the handle was one of these.
      def delete(handle)
        object = @objects.delete(handle)
        object.dispose if object.is_a?(RGSS::Bitmap)
        object ? 1 : 0
      end

      def context_of(handle)
        object = @objects[handle]
        object.is_a?(Context) ? object : nil
      end

      def bitmap_of(handle)
        object = @objects[handle]
        object.is_a?(RGSS::Bitmap) ? object : nil
      end

      # BitBlt and StretchBlt. What a script draws on the window itself would last until the next frame: it is left out.
      def copy(target, box, source, from, operation)
        target = context_of(target)
        return 0 unless target
        return 1 if target.screen

        target = bitmap_of(target.selected)
        operation &= ~CAPTUREBLT
        return fill(target, box, operation) if [BLACKNESS, WHITENESS].include?(operation)

        with_picture(source) { |picture| draw(target, box, picture, from, operation) } || 0
      end

      # GetDIBits. Without a buffer it only fills the header in.
      def read(handle, start, lines, buffer, info)
        bitmap = bitmap_of(handle)
        return 0 unless bitmap
        return describe(bitmap, info) if buffer.nil? || buffer == 0

        header = Header.new(info)
        lines = [lines, bitmap.height - start].min
        return 0 unless usable?(header, bitmap, 'GetDIBits') && lines > 0

        at = header.offset(bitmap.height, start, lines)
        store(buffer, RGSS.bitmap_bits(bitmap, header.bits, header.down, at, lines * header.stride))
        lines
      end

      # SetDIBits.
      def write(handle, start, lines, bytes, info)
        bitmap = bitmap_of(handle)
        header = Header.new(info)
        return 0 unless bitmap && usable?(header, bitmap, 'SetDIBits')

        lines = [lines, bitmap.height - start].min
        bytes = load(bytes, lines * header.stride)
        return 0 unless bytes && lines > 0

        RGSS.bitmap_set_bits(bitmap, header.bits, header.down, header.offset(bitmap.height, start, lines), bytes, true)
        lines
      end

      # StretchDIBits. A source rectangle counts its rows from the bottom.
      def draw_bits(context, box, from, bytes, info, operation)
        context = context_of(context)
        return 0 unless context
        header = Header.new(info)
        return header.height if context.screen

        bytes = load(bytes, header.height * header.stride)
        target = bitmap_of(context.selected)
        return 0 unless target && bytes && header.known?

        picture = RGSS::Bitmap.new(header.width, header.height)
        RGSS.bitmap_set_bits(picture, header.bits, header.down, 0, bytes, true)
        left, bottom, width, height = from
        drawn = draw(target, box, picture, [left, header.height - bottom - height, width, height], operation)
        picture.dispose
        drawn == 0 ? 0 : header.height
      end

      def copy_of(bitmap)
        copy = RGSS::Bitmap.new(bitmap.width, bitmap.height)
        copy.blt(0, 0, bitmap, RGSS::Rect.new(0, 0, bitmap.width, bitmap.height))
        copy
      end

      # A String's bytes, or those at an address.
      def load(bytes, size) = bytes.is_a?(String) ? bytes : Pointers.read(bytes, size)

      def store(buffer, bytes)
        buffer.is_a?(String) ? Windows.put(buffer, bytes) : Pointers.write(buffer, bytes)
      end

      private

      def add(object)
        @last += 4
        @objects[@last] = object
        @last
      end

      # Yields what a context shows.
      def with_picture(handle)
        context = context_of(handle)
        return nil unless context
        return bitmap_of(context.selected) && yield(bitmap_of(context.selected)) unless context.screen

        picture = RGSS._snap
        return nil unless picture

        result = yield picture
        picture.dispose
        result
      end

      def fill(target, box, operation)
        return 0 unless target

        level = operation == WHITENESS ? 255 : 0
        target.fill_rect(*box, RGSS::Color.new(level, level, level, 255))
        1
      end

      def draw(target, box, picture, from, operation)
        x, y, width, height = box
        return 0 unless target
        return 1 if width == 0 || height == 0

        if [width, height] != from[2, 2]
          return refuse('StretchBlt that mirrors or mixes') if operation != SRCCOPY || (box[2, 2] + from[2, 2]).min <= 0

          target.stretch_blt(RGSS::Rect.new(*box), picture, RGSS::Rect.new(*from), 255)
          return 1
        end
        return refuse('BitBlt that mirrors') if width < 0 || height < 0

        # rows would be read after they were drawn over
        copied = picture.equal?(target) ? copy_of(picture) : picture
        drawn = RGSS.bitmap_copy(target, x, y, width, height, copied, from[0], from[1], operation, nil)
        copied.dispose unless copied.equal?(picture)
        drawn ? 1 : refuse(format('BitBlt with operation %08x', operation))
      end

      def usable?(header, bitmap, name)
        usable = header.known? && header.width == bitmap.width
        refuse("#{name} of #{header.bits} bits, #{header.width} wide") unless usable
        usable
      end

      def refuse(what)
        RGSS.warn_stub("Win32API gdi32 #{what}")
        0
      end

      def describe(bitmap, info)
        size = bitmap.width * bitmap.height * 4
        Windows.put(info, [40, bitmap.width, bitmap.height, 1, 32, BITFIELDS, size].pack('Vl2v2V2'))
        bitmap.height
      end
    end
  end

  # Images of gdiplus.dll, as far as scripts use them to write files. Statuses are GDI+'s own.
  module GdiPlus
    OK = 0
    INVALID_PARAMETER = 2
    NOT_IMPLEMENTED = 6
    FAILED = 7
    ARGB = 0x0026_200A
    RGB32 = 0x0002_2009
    # The first four bytes tell the image encoders' class ids apart.
    ENCODERS = { 0x557C_F400 => :bmp, 0x557C_F401 => :jpeg, 0x557C_F406 => :png }.freeze
    BAD_UUID = 1705
    @images = {}
    @last = 0x0200_0000

    class << self
      def start(token)
        Windows.put(token, [1].pack('V'))
        OK
      end

      # From pixels at `scan`, whose rows are `stride` apart (backwards if negative), or empty.
      def from_scan(width, height, stride, format, scan, out)
        return INVALID_PARAMETER if width <= 0 || height <= 0
        return refuse("a bitmap in format #{format}") unless [ARGB, RGB32].include?(format)

        bitmap = RGSS::Bitmap.new(width, height)
        scan = nil if scan == 0
        rows = scan ? height : 0
        rows.times do |y|
          bytes = scan.is_a?(String) ? scan.byteslice(y * stride, width * 4) : Pointers.read(scan + y * stride, width * 4)
          RGSS.bitmap_set_bits(bitmap, 32, true, y * width * 4, bytes, format == RGB32) if bytes
        end
        add(bitmap, out)
      end

      def from_handle(handle, out)
        bitmap = Gdi.bitmap_of(handle)
        bitmap ? add(Gdi.copy_of(bitmap), out) : INVALID_PARAMETER
      end

      # The image's own pixels are the ones lent: there is nothing to copy back when they are unlocked.
      def lock(image, rect, format, data)
        bitmap = @images[image]
        return INVALID_PARAMETER unless bitmap
        return refuse("pixels in format #{format}") unless [ARGB, RGB32].include?(format)

        x, y, width, height = rect.is_a?(String) ? rect.unpack('l4') : [0, 0, bitmap.width, bitmap.height]
        stride = bitmap.width * 4
        Memory.remove(bitmap)
        address = Memory.add(bitmap, true, false).address + y * stride + x * 4
        Windows.put(data, [width, height, stride, format, address, 0].pack('l6'))
        OK
      end

      def save(image, name, encoder)
        bitmap = @images[image]
        return INVALID_PARAMETER unless bitmap && encoder.is_a?(String)

        kind = ENCODERS[encoder.unpack('V')[0]]
        return refuse('an image file that is not PNG, JPEG or BMP') unless kind

        Images.save(Windows.from_utf16(name), bitmap, kind) ? OK : FAILED
      end

      def dispose(image)
        bitmap = @images.delete(image)
        return INVALID_PARAMETER unless bitmap

        Memory.remove(bitmap)
        bitmap.dispose
        OK
      end

      # rpcrt4.dll's: the sixteen bytes of a UUID as text.
      def uuid(text, out)
        digits = Windows.text(text).to_s
        return BAD_UUID unless digits.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)

        parts = digits.split('-')
        numbers = parts[0, 3].map { |part| part.to_i(16) }
        Windows.put(out, numbers.pack('Vv2') + [parts[3] + parts[4]].pack('H*'))
        OK
      end

      private

      def add(bitmap, out)
        @last += 16
        @images[@last] = bitmap
        Windows.put(out, [@last].pack('V'))
        OK
      end

      def refuse(what)
        RGSS.warn_stub("Win32API gdiplus #{what}")
        NOT_IMPLEMENTED
      end
    end
  end

  # Image files of bitmaps and of the game's picture.
  module Images
    class << self
      # False if the file could not be written, or not in this build.
      def save(name, bitmap, kind)
        bytes = kind == :bmp ? RGSS.bitmap_bmp(bitmap) : RGSS.bitmap_image(bitmap, kind == :jpeg)
        return false unless bytes

        at = name.dup.force_encoding('UTF-8').tr('\\', '/')
        File.open(at, 'wb') { |io| io.write(bytes) }
        true
      rescue SystemCallError, IOError
        false
      end

      # The game's picture, or the part of it in `box`.
      def capture(name, kind, box = nil)
        shot = RGSS._snap
        return false unless shot

        if box && box != [0, 0, shot.width, shot.height]
          part = RGSS::Bitmap.new(box[2], box[3])
          part.blt(0, 0, shot, RGSS::Rect.new(*box))
          shot.dispose
          shot = part
        end
        saved = save(name, shot, kind)
        shot.dispose
        saved
      end
    end
  end

  %w[GetDC GetWindowDC].each { |name| fallback('user32', name) { |*| Gdi.context(true) } }
  fallback('user32', 'ReleaseDC') { |_window, context| Gdi.delete(context) }
  fallback('gdi32', 'CreateCompatibleDC') { |*| Gdi.context(false) }
  fallback('gdi32', 'CreateCompatibleBitmap') { |_context, width, height| Gdi.bitmap(width, height) }
  fallback('gdi32', 'SelectObject') { |context, handle| Gdi.select(context, handle) }
  fallback('gdi32', 'DeleteDC') { |context| Gdi.delete(context) }
  # What a script gets from SelectObject and deletes may be the bitmap a new context comes with.
  fallback('gdi32', 'DeleteObject') { |handle| handle == Gdi::STOCK ? 1 : [Region.delete(handle), Gdi.delete(handle)].max }
  fallback('gdi32', 'BitBlt') do |context, x, y, width, height, source, sx, sy, operation|
    Gdi.copy(context, [x, y, width, height], source, [sx, sy, width, height], operation)
  end
  fallback('gdi32', 'StretchBlt') do |context, x, y, width, height, source, sx, sy, swidth, sheight, operation|
    Gdi.copy(context, [x, y, width, height], source, [sx, sy, swidth, sheight], operation)
  end
  fallback('gdi32', 'GetDIBits') { |_context, bitmap, start, lines, buffer, info, *| Gdi.read(bitmap, start, lines, buffer, info) }
  fallback('gdi32', 'SetDIBits') { |_context, bitmap, start, lines, bytes, info, *| Gdi.write(bitmap, start, lines, bytes, info) }
  fallback('gdi32', 'StretchDIBits') do |context, x, y, width, height, sx, sy, swidth, sheight, bytes, info, _usage, operation|
    Gdi.draw_bits(context, [x, y, width, height], [sx, sy, swidth, sheight], bytes, info, operation)
  end

  fallback('gdiplus', 'GdiplusStartup') { |token, *| GdiPlus.start(token) }
  fallback('gdiplus', 'GdiplusShutdown') { |*| 0 }
  fallback('gdiplus', 'GdipCreateBitmapFromScan0') { |*args| GdiPlus.from_scan(*args) }
  fallback('gdiplus', 'GdipCreateBitmapFromHBITMAP') { |handle, _palette, out| GdiPlus.from_handle(handle, out) }
  fallback('gdiplus', 'GdipBitmapLockBits') { |image, rect, _mode, format, data| GdiPlus.lock(image, rect, format, data) }
  fallback('gdiplus', 'GdipBitmapUnlockBits') { |*| GdiPlus::OK }
  # Every image here is ARGB inside already.
  fallback('gdiplus', 'GdipBitmapConvertFormat') do |_image, format, *|
    [GdiPlus::ARGB, GdiPlus::RGB32].include?(format) ? GdiPlus::OK : GdiPlus::NOT_IMPLEMENTED
  end
  fallback('gdiplus', 'GdipSaveImageToFile') { |image, name, encoder, *| GdiPlus.save(image, name, encoder) }
  fallback('gdiplus', 'GdipDisposeImage') { |image| GdiPlus.dispose(image) }
  %w[UuidFromString UuidFromStringA].each { |name| fallback('rpcrt4', name) { |text, out| GdiPlus.uuid(text, out) } }

  # Two screenshot DLLs of RPG Maker XP: Andreas21's, and the one of Pokemon Essentials. Scripts use neither's result.
  fallback('screenshot', 'Screenshot') do |x, y, width, height, name, _window, type|
    kind = %i[bmp jpeg png][type]
    kind && Images.capture(Windows.text(name), kind, [x, y, width, height]) ? 1 : 0
  end
  fallback('rubyscreen', 'TakeScreenshot') { |name| Images.capture(Windows.text(name), :png) ? 1 : 0 }
  fallback('rubyscreen', 'SwapRgb') do |pixels, size|
    swapped = pixels.byteslice(0, size).unpack('V*').map do |word|
      (word & 0xFF00_FF00) | ((word & 0xFF) << 16) | ((word >> 16) & 0xFF)
    end
    Windows.put(pixels, swapped.pack('V*'))
    0
  end
end

class RGSS::Bitmap
  # Some scripts start from `__id__ * 2` instead of `object_id * 2`: both lead to the same memory.
  def __id__ = Win32API::Memory.id_of(self)

  # A copy made with `dup` gets a number of its own.
  def _memory_number
    @_memory = [self, Win32API::Memory.next_number] unless @_memory && @_memory[0].equal?(self)
    @_memory[1]
  end
end
