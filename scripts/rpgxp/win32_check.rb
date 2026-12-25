# frozen_string_literal: true

# The engine's stand-ins for Windows' functions (mruby-rpgxp/mrblib/gdi32.rb, win32_system.rb), asked what
# tools/rgss-dll-host/win32_reference.c asks Windows: the answers must be those of win32_reference.txt. Then what
# released scripts do with them: follow a bitmap's memory, take a screenshot, and save through GDI+.
#
# Usage: ruby scripts/rpgxp/win32_check.rb

Encoding.default_external = 'UTF-8'
require 'tmpdir'
require 'stringio'

module RGSS
  Color = Struct.new(:red, :green, :blue, :alpha)
  Rect = Struct.new(:x, :y, :width, :height)

  # Pixels in Ruby, for the native class.
  class Bitmap
    attr_reader :width, :height, :pixels

    def initialize(width, height)
      @width = width
      @height = height
      @pixels = Array.new(width * height) { [0, 0, 0, 0] }
    end

    def dispose = @disposed = true
    def disposed? = @disposed ? true : false
    def draw_text(*) = nil
    def text_size(*) = nil
    def [](x, y) = @pixels[y * @width + x]

    def []=(x, y, pixel)
      @pixels[y * @width + x] = pixel if x.between?(0, @width - 1) && y.between?(0, @height - 1)
    end

    def fill_rect(x, y, width, height, color)
      height.times { |j| width.times { |i| self[x + i, y + j] = color.to_a } }
    end

    def blt(x, y, source, rect) = stretch_blt(Rect.new(x, y, rect.width, rect.height), source, rect)

    def stretch_blt(to, source, from, _opacity = 255)
      to.height.times do |j|
        to.width.times do |i|
          self[to.x + i, to.y + j] = source[from.x + i * from.width / to.width, from.y + j * from.height / to.height]
        end
      end
    end
  end

  module Graphics
    class << self
      attr_accessor :shot

      def width = 4
      def height = 2
      def snap_to_bitmap = raise('a script may have replaced it with one that asks GDI')
    end
  end

  PACK = Array.instance_method(:pack)
  UNPACK = String.instance_method(:unpack)
  STUBS = []

  class << self
    attr_accessor :window_title
    attr_reader :windows

    def builtin_pack(items, format) = PACK.bind_call(items, format)
    def builtin_unpack(bytes, format) = UNPACK.bind_call(bytes, format)
    def warn_stub(name) = STUBS << name
    def _snap = Graphics.shot.call

    def _window(*args)
      (@windows ||= []) << args
      args[0] == 2 ? [1920, 1080] : args[1, 2]
    end

    def bitmap_copy(to, x, y, width, height, from, sx, sy, operation, _spans)
      height.times do |j|
        width.times do |i|
          next unless (x + i).between?(0, to.width - 1) && (sx + i).between?(0, from.width - 1) && (y + j).between?(0, to.height - 1)

          pixel = from[sx + i, sy + j]
          pixel = pixel.zip(to[x + i, y + j]).map { |a, b| a ^ b } if operation == 0x660046
          to[x + i, y + j] = [*pixel[0, 3], 255]
        end
      end
      [0xCC0020, 0x660046].include?(operation)
    end

    def rows(bitmap, bits, down)
      ys = (0...bitmap.height).to_a
      ys.reverse! unless down
      stride = (bitmap.width * bits / 8 + 3) / 4 * 4
      ys.map { |y| (0...stride).map { |i| i < bitmap.width * bits / 8 ? [i * 8 / bits, y, [2, 1, 0, 3][i % (bits / 8)]] : nil } }.flatten(1)
    end

    def bitmap_bits(bitmap, bits, down, offset, size)
      rows(bitmap, bits, down)[offset, size].map { |x, y, channel| x ? bitmap[x, y][channel] : 0 }.pack('C*')
    end

    def bitmap_set_bits(bitmap, bits, down, offset, bytes, opaque)
      rows(bitmap, bits, down)[offset, bytes.bytesize].zip(bytes.bytes).each do |(x, y, channel), byte|
        next unless x

        bitmap[x, y] = bitmap[x, y].dup.tap { |pixel| pixel[channel] = byte }
        bitmap[x, y][3] = 255 if opaque || bits == 24
      end
    end

    def bitmap_bmp(bitmap) = "BMP #{bitmap.pixels.inspect}"
    def bitmap_image(bitmap, jpeg) = "#{jpeg ? 'JPEG' : 'PNG'} #{bitmap.pixels.inspect}"
  end
end

mrblib = File.expand_path('../../mruby-rpgxp/mrblib', __dir__)
source = File.read(File.join(mrblib, 'rgss_library.rb'))
eval(source[/^class Win32API$.*?^end unless Object.const_defined\?\(:Win32API\)$/m], TOPLEVEL_BINDING)
%w[trgssx user32 gdi32_region gdi32 win32_system].each { |name| load File.join(mrblib, "#{name}.rb") }

def api(dll, name, *args) = Win32API.new(dll, name, args.map { |arg| arg.is_a?(String) ? 'p' : 'l' }, 'l').call(*args)
def user(...) = api('user32', ...)
def kernel(...) = api('kernel32', ...)
def gdi(...) = api('gdi32', ...)
def hex(bytes) = bytes.unpack1('H*')
def buffer(size, fill = '~') = (fill * size).b

$failed = 0
def check(what, got, want)
  return if got == want

  $failed += 1
  warn "FAIL #{what}: got #{got.inspect}, want #{want.inspect}"
end

# win32_reference.c, call by call.
module Reference
  MASKS = ['found\\*', 'found\\*.*', 'found\\*.txt', 'found/?.txt', 'found\\SUB.D', 'found', 'found\\', 'found\\zz*', 'nodir\\*',
           'found\\*.', 'found\\no?xt'].freeze
  HELD = [[0, 0, 0], [0x80, 0, 0], [0, 0, 1], [0, 0x80, 0], [0x80, 0x80, 0]].freeze
  PIXELS = [0x112233, 0x445566, 0x778899, 0xAABBCC, 0xDDEEFF, 0x010203].pack('V*')
  COPY = 0xCC0020

  class << self
    def keys(out)
      [8, 9, 13, 27, 32, *0x21..0x28, *0x30..0x39, *0x41..0x5A, *0x60..0x7B, *0xBA..0xC0, *0xDB..0xE2].each do |key|
        out.print format('key %02x: %x %x', key, scan = user('MapVirtualKey', key, 0), user('MapVirtualKeyA', key, 2))
        HELD.each do |shift, control, capital|
          state = buffer(256, "\0")
          { 0x10 => shift, 0x11 => control, 0x14 => capital }.each { |held, value| state.setbyte(held, value) }
          wide = buffer(8, "\0")
          narrow = buffer(2, "\0")
          out.print format(' %d:%x', user('ToUnicode', key, scan, state, wide, 4, 0), wide.unpack1('v'))
          out.print format(' %d:%x', user('ToAscii', key, scan, state, narrow, 0), narrow.unpack1('v'))
        end
        out.puts
      end
      out.puts format('layout: %x', user('GetKeyboardLayout', 0))
    end

    def sections(out)
      file = '.\\reference.ini'
      File.binwrite('reference.ini', "[A]\r\nx = 1 \r\n;c=2\r\nplain\r\n\r\ny=\"q\"\r\n[B b]\r\n[C]\r\nz=3\r\n")
      names = -> { got = buffer(32); out.puts "section: #{kernel('GetPrivateProfileSectionNamesA', got, 32, file)} #{hex(got)}" }
      section = lambda do |name, size|
        got = buffer(32)
        out.puts "section: #{kernel('GetPrivateProfileSection', name, got, size, file)} #{hex(got)}"
      end
      names.call
      [['a', 32], ['A', 6], ['B b', 32], ['none', 32]].each { |args| section.call(*args) }
      written = [['A', "k=1\0l = 2\0\0"], ['New', "n=5\0\0"], ['C', 0]].map { |name, text| kernel('WritePrivateProfileSection', name, text, file) }
      out.puts "write: #{written.join(' ')}"
      names.call
      section.call('A', 32)
      wide = ->(text) { "#{text}\0".encode('UTF-16LE').b }
      [['k', 'd', 16], ['q', 'def', 3]].each do |key, default, size|
        got = buffer(32)
        length = kernel('GetPrivateProfileStringW', wide.call('A'), wide.call(key), wide.call(default), got, size, wide.call(file))
        out.puts "wide: #{length} #{hex(got)}"
      end
    end

    def searches(out)
      Dir.mkdir('found')
      Dir.mkdir('found/Sub.d')
      { 'b.txt' => 'hello', 'A.TXT' => '', 'noext' => '' }.each { |name, text| File.write("found/#{name}", text) }
      MASKS.each do |mask|
        data = buffer(320)
        out.print "find #{mask}:"
        search = kernel('FindFirstFileA', mask, data)
        if search == -1
          out.puts " none #{kernel('GetLastError')}"
          next
        end
        loop do
          out.print format(' %s,%x,%d', data.byteslice(44, 260).unpack1('Z*'), data.unpack1('V'), data.unpack('V11')[8])
          break if kernel('FindNextFileA', search, data) == 0
        end
        out.print " end #{kernel('GetLastError')}"
        out.puts " #{kernel('FindClose', search)}"
      end
    end

    def get(out, bitmap, start, lines, width, height, bits)
      depth = bits / 8
      stride = (width * depth + 3) / 4 * 4
      got = buffer(128)
      count = gdi('GetDIBits', 0, bitmap, start, lines, got, [40, width, height, 1, bits].pack('Vl2v2') + "\0" * 24, 0)
      pixels = (0...count).flat_map { |y| (0...width).map { |x| hex(got.byteslice(y * stride + x * depth, 3).reverse) } }
      out.puts "bits: #{[count, *pixels].join(' ')}"
    end

    def drawing(out)
      info = [40, 3, 2, 1, 32].pack('Vl2v2') + "\0" * 24
      window = user('GetDC', 0)
      from, to = Array.new(2) { gdi('CreateCompatibleDC', window) }
      small = gdi('CreateCompatibleBitmap', window, 3, 2)
      large = gdi('CreateCompatibleBitmap', window, 6, 4)
      out.puts "set: #{gdi('SetDIBits', window, small, 0, 2, PIXELS, info, 0)}"
      [[0, 2, 3, 2, 32], [1, 1, 3, 2, 32], [0, 2, 3, -2, 32], [0, 1, 3, -2, 32], [0, 2, 3, 2, 24]].each { |args| get(out, small, *args) }
      selected = [gdi('SelectObject', from, small) == 0 ? 0 : 1, gdi('SelectObject', from, small) == small ? 1 : 0]
      gdi('SelectObject', to, large)
      out.puts "select: #{[*selected, gdi('SelectObject', to, 0x1230)].join(' ')}"
      all = [0, 0, 6, 4]
      show = -> { get(out, large, 0, 4, 6, -4, 32) }
      gdi('BitBlt', to, *all, 0, 0, 0, 0x42)
      out.puts "blt: #{gdi('BitBlt', to, 1, 1, 3, 2, from, 0, 0, COPY)} #{gdi('BitBlt', to, 4, 0, 3, 2, from, 1, 0, COPY)}"
      show.call
      out.puts "invert: #{gdi('BitBlt', to, 0, 1, 3, 2, from, 0, 0, 0x660046)}"
      show.call
      gdi('BitBlt', to, *all, 0, 0, 0, 0xFF0062)
      out.puts "stretch: #{gdi('StretchBlt', to, *all, from, 0, 0, 3, 2, COPY)}"
      show.call
      gdi('BitBlt', to, *all, 0, 0, 0, 0x42)
      drawn = [[1, 0, 3, 2, 0, 0, 3, 2], [0, 3, 2, 1, 1, 0, 2, 1]].map { |box| gdi('StretchDIBits', to, *box, PIXELS, info, 0, COPY) }
      out.puts "draw: #{drawn.join(' ')}"
      show.call
      info = [40].pack('V') + "\0" * 40
      out.puts "header: #{gdi('GetDIBits', window, large, 0, 0, nil, info, 0)} #{hex(info.byteslice(0, 24))}"
      out.puts "delete: #{gdi('DeleteDC', to)} #{gdi('DeleteObject', large)} #{gdi('DeleteObject', 0x1230)}"
    end

    def uuids(out)
      %w[557cf406-1a04-11d3-9a73-0000f81ef32e 557cf406].each do |text|
        id = buffer(16, "\0")
        out.puts "uuid: #{api('rpcrt4', 'UuidFromStringA', text, id)} #{hex(id)}"
      end
    end

    def run
      out = StringIO.new
      Dir.mktmpdir { |dir| Dir.chdir(dir) { %i[keys sections searches drawing uuids].each { |part| send(part, out) } } }
      out.string.lines(chomp: true)
    end
  end
end

want = File.readlines(File.expand_path('../../tools/rgss-dll-host/win32_reference.txt', __dir__), chomp: true)
got = Reference.run
check 'the number of answers', got.size, want.size
want.zip(got) { |line, answer| check(line[/\A[^:]*/], answer, line) }
check 'no call of the reference is a stub', RGSS::STUBS, []

# --- what released scripts do -----------------------------------------------------------------------------------------

# Zeus81's Bitmap Export and CACAO's SaveBitmap: from the id to the last row.
def last_row(id)
  word = [0].pack('L')
  [id * 2 + 16, 8, 16].each_with_index do |at, i|
    kernel('RtlMoveMemory', word, (i == 0 ? 0 : word.unpack('L')[0]) + at, 4)
  end
  word.unpack('L')[0]
end
bitmap = RGSS::Bitmap.new(3, 2)
bitmap.fill_rect(0, 0, 3, 2, RGSS::Color.new(1, 2, 3, 4))
bitmap[0, 1] = [10, 20, 30, 40]
address = last_row(bitmap.object_id)
check 'object_id and __id__ lead to the same pixels', last_row(bitmap.__id__), address
data = buffer(24, "\0")
kernel('RtlMoveMemory', data, address, 24)
check 'a bitmap is read from its last row up, blue first', data.unpack('C8'), [30, 20, 10, 40, 3, 2, 1, 4]
kernel('RtlMoveMemory', address + 12, [7, 8, 9, 255].pack('C4'), 4)
check 'and written', [bitmap[0, 0], bitmap[1, 0]], [[9, 8, 7, 255], [1, 2, 3, 4]]
other = RGSS::Bitmap.new(1, 1)
check 'another bitmap has other memory', last_row(other.object_id) >= address + 24, true
bitmap.dispose
check 'a disposed one has none', kernel('RtlMoveMemory', data, address, 24) + data.getbyte(0), 30

# Zeus81's Graphics.snap_to_bitmap for XP: the window's pixels, by way of GDI, into a Bitmap.
RGSS::Graphics.shot = lambda do
  RGSS::Bitmap.new(4, 2).tap { |shot| 8.times { |i| shot[i % 4, i / 4] = [i, 100, 200, 255] } }
end
snap = RGSS::Bitmap.new(4, 2)
window = user('GetDC', user('FindWindow', 'RGSS Player', nil))
memory = gdi('CreateCompatibleDC', window)
picture = gdi('CreateCompatibleBitmap', window, 4, 2)
before = gdi('SelectObject', memory, picture)
gdi('BitBlt', memory, 0, 0, 4, 2, window, 0, 0, 0xCC0020)
gdi('GetDIBits', memory, picture, 0, 2, last_row(snap.__id__), [40, 4, 2, 1, 32, 0, 0, 0, 0, 0, 0].pack('LllSSLLllLL'), 0)
check 'the screen arrives in the Bitmap', snap.pixels, (0..7).map { |i| [i, 100, 200, 255] }

Dir.mktmpdir do |dir|
  Dir.chdir(dir) do
    wide = ->(text) { "#{text}\0".encode('UTF-16LE').b }
    plus = ->(name, *args) { api('gdiplus', name, *args) }
    encoder = lambda do |text|
      uuid = [0].pack('i') # CACAO's has room for four bytes only
      api('rpcrt4', 'UuidFromString', text, uuid)
      uuid
    end
    png = '557cf406-1a04-11d3-9a73-0000f81ef32e'
    # CACAO's Graphics.save_screen.
    image = [0].pack('i')
    token = [0].pack('i')
    check 'GDI+ starts', plus.call('GdiplusStartup', token, [1, 0, 0, 0].pack('i4'), 0), 0
    plus.call('GdipCreateBitmapFromHBITMAP', picture, 0, image)
    plus.call('GdipBitmapConvertFormat', image.unpack1('i'), 0x26200A, 0, 0, 0, 0)
    check 'the screen is saved', plus.call('GdipSaveImageToFile', image.unpack1('i'), wide.call('画面.png'), encoder.call(png), 0), 0
    check 'under its name', File.read('画面.png'), "PNG #{snap.pixels.inspect}"
    check 'a GIF is refused', plus.call('GdipSaveImageToFile', image.unpack1('i'), wide.call('a.gif'), encoder.call(png.sub('6', '2')), 0), 6
    check 'an image is freed once', Array.new(2) { plus.call('GdipDisposeImage', image.unpack1('i')) }, [0, 2]
    # CACAO's Bitmap#save: pixels into a locked image, whose address stays good after it is unlocked.
    plus.call('GdipCreateBitmapFromScan0', 2, 2, 0, 0x26200A, 0, image)
    locked = [0, 0, 0, 0, 0, 0].pack('i6')
    plus.call('GdipBitmapLockBits', image.unpack1('i'), [0, 0, 2, 2].pack('i4'), 3, 0x26200A, locked)
    plus.call('GdipBitmapUnlockBits', image.unpack1('i'), locked)
    check 'the lock tells the layout', locked.unpack('i4'), [2, 2, 8, 0x26200A]
    kernel('RtlMoveMemory', locked.unpack('i6')[4], (1..16).to_a.pack('C*'), 16)
    plus.call('GdipSaveImageToFile', image.unpack1('i'), wide.call('b.jpg'), encoder.call(png.sub('6', '1')), 0)
    check 'top row first', File.read('b.jpg'), 'JPEG [[3, 2, 1, 4], [7, 6, 5, 8], [11, 10, 9, 12], [15, 14, 13, 16]]'

    api('screenshot', 'Screenshot', 1, 0, 2, 2, 'shot.jpg', 1, 1)
    check 'screenshot.dll saves a part', File.read('shot.jpg'), "JPEG #{[1, 2, 5, 6].map { |i| [i, 100, 200, 255] }.inspect}"
    check 'rubyscreen.dll saves all', [api('rubyscreen', 'TakeScreenshot', '.\\all.bmp'), File.read('all.bmp')], [1, "PNG #{snap.pixels.inspect}"]
  end
end
check 'the bitmap a context came with may be deleted', gdi('DeleteObject', gdi('SelectObject', memory, before)) + gdi('DeleteObject', before), 2
check 'contexts are freed', [gdi('DeleteDC', memory), user('ReleaseDC', 1, window)], [1, 1]
pixels = [1, 2, 3, 4, 5, 6, 7, 8].pack('C*')
api('rubyscreen', 'SwapRgb', pixels, 8)
check 'SwapRgb', pixels.bytes, [3, 2, 1, 4, 7, 6, 5, 8]

# --- the window -------------------------------------------------------------------------------------------------------

check 'the screen', [0, 1, 4, 7].map { |i| user('GetSystemMetrics', i) }, [1920, 1080, 0, 0]
area = buffer(16)
check 'the work area', [user('SystemParametersInfo', 0x30, 0, area, 0), area.unpack('l4')], [1, [0, 0, 1920, 1080]]
RGSS.windows.clear
user('SetWindowPos', 1, 0, 10, 20, 1088, 832, 0)
user('SetWindowPos', 1, -1, 0, 0, 0, 0, 3)
[[0xA4, 0], [13, 0], [13, 2], [0xA4, 2], [13, 0]].each { |key, flags| user('keybd_event', key, 0, flags, 0) }
check 'scripts size the window, and press Alt+Enter', RGSS.windows, [[0, 1088, 832], [1, 0, 0]]
check 'another key pressed for the player is a stub', RGSS::STUBS.pop, 'Win32API user32.keybd_event of key 13'
user('SetWindowText', 1, 'My game')
title = buffer(8)
check 'the title', [user('GetWindowTextLengthW', 1), user('GetWindowTextA', 1, title, 5), title], [7, 4, "My g\0~~~"]

abort "win32_check: #{$failed} failed" if $failed > 0
puts "win32_check: PASS (#{want.size} answers of Windows)"
