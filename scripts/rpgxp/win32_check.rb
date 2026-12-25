# frozen_string_literal: true

# The engine's stand-ins for Windows' functions (mruby-rpgxp/mrblib/gdi32.rb, win32_system.rb, win32_user.rb), asked what
# tools/rgss-dll-host/win32_reference.c asks Windows: the answers must be those of win32_reference.txt. Then what
# released scripts do with them: follow a bitmap's memory, take a screenshot, save through GDI+, and use Zlib and DL.
#
# Usage: ruby scripts/rpgxp/win32_check.rb

Encoding.default_external = 'UTF-8'
require 'tmpdir'
require 'stringio'
require 'zlib'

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
      attr_accessor :shot, :frame_count

      def width = 4
      def height = 2
      def snap_to_bitmap = raise('a script may have replaced it with one that asks GDI')
    end
  end

  class RGSSError < StandardError; end

  # What the player does.
  module Input
    class << self
      attr_writer :scroll_y, :text
    end
  end

  PACK = Array.instance_method(:pack)
  UNPACK = String.instance_method(:unpack)
  STUBS = []

  class << self
    attr_accessor :window_title, :box
    attr_reader :windows

    def builtin_pack(items, format) = PACK.bind_call(items, format)
    def builtin_unpack(bytes, format) = UNPACK.bind_call(bytes, format)
    def warn_stub(name) = STUBS << name
    def builtin_encode(text, _to, _from, _options) = text
    def _snap = Graphics.shot.call
    def _message_box(*args) = box.call(*args)
    def _checksum(bytes, sum, crc) = [Zlib.public_send(crc ? :crc32 : :adler32, bytes, sum.unpack1('N'))].pack('N')
    def _deflate(bytes, level) = Zlib::Deflate.deflate(bytes, level)

    # The decoder of the engine does not look at the checksum.
    def zlib_inflate(bytes)
      stream = Zlib::Inflate.new(-Zlib::MAX_WBITS)
      text = stream.inflate(bytes.byteslice(2..))
      stream.finished? ? text : raise(RGSSError, 'zlib inflate failed')
    rescue Zlib::Error => e
      raise RGSSError, e.message
    end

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
%w[trgssx user32 gdi32_region gdi32 win32_system win32_user rs_input dl].each { |name| load File.join(mrblib, "#{name}.rb") }

# Ruby has these two of its own.
module EngineSide
  FOLDER = File.expand_path('../../mruby-rpgxp/mrblib', __dir__)
  module_eval File.read(File.join(FOLDER, 'zlib.rb')).sub(/^end unless .*/, 'end')
end
eval(File.read(File.join(mrblib, 'encoding.rb'))[/^module RGSS$.*?^end$/m], TOPLEVEL_BINDING)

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
      ['{557cf406-1a04-11d3-9a73-0000f81ef32e}', '{557cf406}'].each do |text|
        id = buffer(16, "\0")
        out.puts "class: #{api('ole32', 'CLSIDFromString', "#{text}\0".encode('UTF-16LE').b, id)} #{hex(id)}"
      end
    end

    def registry(out)
      key = buffer(4)
      size = [0].pack('L')
      out.puts "registry: #{api('advapi32', 'RegOpenKeyExA', 0x8000_0002, 'SOFTWARE\\No such key', 0, 0x20019, key)} " \
               "#{api('advapi32', 'RegQueryValueExA', 0, 'No such value', 0, 0, 0, size)} #{api('advapi32', 'RegCloseKey', 0)}"
    end

    def run
      out = StringIO.new
      Dir.mktmpdir { |dir| Dir.chdir(dir) { %i[keys sections searches drawing uuids registry].each { |part| send(part, out) } } }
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

# --- the player and the computer -------------------------------------------------------------------------------------

asked = []
RGSS.box = ->(*args) { asked << args; 6 }
check 'a question is asked', user('MessageBoxW', 1, "続ける?\0".encode('UTF-16LE').b, "Game\0".encode('UTF-16LE').b, 0x44), 6
check 'as the script put it', asked, [['続ける?', 'Game', 0x44]]
RGSS.box = ->(*) {}
log = $stderr
$stderr = StringIO.new
check 'without a screen only OK is assumed', [0x10, 4].map { |type| user('MessageBoxA', 0, 'It broke', 'Error', type) }, [1, 0]
check 'and the text is logged', $stderr.string.lines.uniq, ["[RGSS] MessageBox: Error: It broke\n"]
$stderr = log

def registry(root, path, name)
  key = buffer(4)
  opened = api('advapi32', 'RegOpenKeyExA', root, path, 0, 0x20019, key)
  return opened unless opened == 0

  key = key.unpack1('l')
  type = [0].pack('L')
  size = [0].pack('L')
  answer = api('advapi32', 'RegQueryValueExA', key, name, 0, type, 0, size)
  data = "\0".b * size.unpack1('L')
  answer = api('advapi32', 'RegQueryValueExA', key, name, 0, type, data, size) if answer == 0
  api('advapi32', 'RegCloseKey', key)
  answer == 0 ? [type.unpack1('L'), data] : answer
end
languages = ENV.to_h.slice('LC_ALL', 'LC_MESSAGES', 'LANG')
{ 'ja_JP.UTF-8' => [0x411, 'ja-JP'], 'de_AT' => [0x407, 'de-DE'], 'C.UTF-8' => [0x409, 'en-US'] }.each do |setting, (number, name)|
  ENV['LC_ALL'] = setting
  Win32API::Windows::Language.remove_instance_variable(:@current) if Win32API::Windows::Language.instance_variable_defined?(:@current)
  text = "\0".b * 170
  check "the language of #{setting}",
        [kernel('GetUserDefaultLangID'), kernel('GetUserDefaultLocaleName', text, 85), text.delete("\0")], [number, 6, name]
end
ENV.update({ 'LC_ALL' => nil }.merge(languages))
rtp = 'SOFTWARE\\Enterbrain\\RGSS3\\RTP'
check 'no RTP, no key', registry(0x8000_0002, rtp, 'RPGVXAce'), 2
RTP_DIR = '/opt/rtp'
check 'the RTP', registry(-0x7FFF_FFFE, rtp, 'RPGVXAce'), [1, "/opt/rtp\0"]
check 'the language', registry(0x8000_0001, 'Control Panel\\International', 'Locale'), [1, "00000409\0"]
check 'the sound is on', registry(0x8000_0001, 'SOFTWARE\\Enterbrain\\RGSS', 'PlayMusic'), [4, [1].pack('L')]
check 'nothing else is known', [registry(0x8000_0002, 'SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion', 'RegisteredOwner'),
                               registry(0x8000_0001, 'SOFTWARE\\Enterbrain\\RGSS', 'Other')], [2, 2]

# --- RS-InputCore.dll -------------------------------------------------------------------------------------------------

def rs(name, *args) = api('RS-InputCore.dll', name, *args)
held = []
Win32API::Windows.define_singleton_method(:key) { |vkey, _| held.include?(vkey) ? 0x8001 : 0 }
frame = lambda do |scroll: 0, text: ''|
  RGSS::Graphics.frame_count = RGSS::Graphics.frame_count.to_i + 1
  RGSS::Input.scroll_y = scroll
  RGSS::Input.text = text
end
frame.call(scroll: 3)
wheel = [rs('RSGetWheelDelta'), rs('RSResetWheelDelta'), rs('RSGetWheelDelta')]
frame.call(scroll: -1)
wheel << rs('RSGetWheelDelta')
frame.call
check 'the wheel turns once', wheel << rs('RSGetWheelDelta'), [1, 0, 0, -1, -1]
held << 0x41
keys = [rs('is_key_down', 0x41), rs('was_key_pressed', 0x41), rs('is_any_key_down')]
rs('clear')
keys += [rs('is_key_down', 0x41), rs('was_key_pressed', 0x41)]
held.clear
rs('is_key_down', 0x41)
held << 0x41
check 'a cleared key is pressed again', keys << rs('is_key_down', 0x41), [1, 1, 1, 0, 0, 1]
held.replace([0x42])
frame.call
rs('RSGetWheelDelta')
held.clear
check 'a key let go was pressed', [rs('is_key_down', 0x42), rs('was_key_pressed', 0x42)], [0, 1]
held.replace([1])
check 'the mouse', %w[l m r].map { |name| rs("get_mouse_#{name}button") }, [1, 0, 0]
typed = ['日', "本\n", '語'].map do |text|
  frame.call(text: text.dup)
  2.times { rs('is_key_down', 0) }
  $input_char
end
check 'Enter ends the text', typed, %w[日 日本 語]
rs('clear_text', 1)
check 'the text is cleared', $input_char, ''

# --- Zlib, DL and encodings -------------------------------------------------------------------------------------------

zlib = EngineSide::Zlib
text = '花' * 500
packed = zlib::Deflate.deflate(text, 9)
check 'Zlib packs', [Zlib::Inflate.inflate(packed).force_encoding('UTF-8') == text, packed.bytesize < 100], [true, true]
check 'and unpacks', zlib::Inflate.inflate(Zlib::Deflate.deflate(text)).force_encoding('UTF-8') == text, true
check 'the sums', [zlib.crc32('IHDR'), zlib.crc32('DR', zlib.crc32('IH')), zlib.adler32('IHDR'), zlib.crc32],
      [Zlib.crc32('IHDR'), Zlib.crc32('IHDR'), Zlib.adler32('IHDR'), 0]
stream = zlib::Deflate.new(9)
stream << 'one '
first = stream.deflate('two ')
rest = stream.deflate('three', zlib::FINISH) + stream.finish
stream.close
check 'a stream in pieces', first + Zlib::Inflate.inflate(rest), 'one two three'
check 'a closed stream', (stream.finish rescue $!.class), zlib::Error
stream = zlib::Inflate.new
half = rest.bytesize / 2
check 'unpacked in pieces', [stream.inflate(rest[0, half]), stream.inflate(rest[half..]), stream.finish], ['', 'one two three', '']
check 'cut short', (zlib::Inflate.inflate(rest[0, half]) rescue $!.class), zlib::BufError
check 'not zlib', (zlib::Inflate.inflate('Hello') rescue $!.class), zlib::DataError

point = DL::CPtr.malloc(8)
check 'a function by its address', DL::CFunc.new(DL.dlopen('user32')['ClientToScreen'], DL::TYPE_INT, 'ClientToScreen', :stdcall)
                                       .call([1, point.to_i]).class, Integer
point[0, 8] = [70_000, -2].pack('l2')
check 'fills what a pointer leads to', [point[0, 4].unpack1('l'), (point + 4)[0], point.to_str.bytesize], [70_000, -2, 8]
# cremno's screenshots: GDI+ reads the bitmap from its top row down, with a negative stride.
shot = RGSS::Bitmap.new(2, 2)
4.times { |i| shot.pixels[i] = [i, 1, 2, 3] }
top = (DL::CPtr.new(shot.object_id * 2 + 16).ptr + 8).ptr + 12
image = [0].pack('L')
scan = DL::CFunc.new(DL.dlopen('gdiplus')['GdipCreateBitmapFromScan0'], DL::TYPE_INT)
scan.call([2, 2, DL::CPtr[-8].to_i, 0x26200A, top.ptr.to_i, DL::CPtr[image].to_i])
check 'a bitmap read upwards', Win32API::GdiPlus.instance_variable_get(:@images)[image.unpack1('L')].pixels, shot.pixels
name = 'Game'.dup
pointer = DL::CPtr[name]
check 'a pointer to a string', [pointer.to_s, pointer.to_s(2), DL::CPtr[[pointer.to_i].pack('L')].ptr == pointer], ['Game', 'Ga', true]
kept = DL.malloc(4)
300.times { |i| Win32API::Pointers.address(+"text #{i}") }
check 'malloc lasts until free', [DL::CPtr.new(kept)[0, 4], DL.free(kept), (DL::CPtr.new(kept)[0, 4] rescue $!.class)], ["\0" * 4, nil, DL::DLError]
state = buffer(256)
api('user32', 'GetKeyboardState', DL::CPtr[state].to_i)
check 'an address stands for its string', state.getbyte(1) & 0x80, 0x80
check 'an unknown function', (DL::CFunc.new(5, DL::TYPE_VOID) rescue $!.class), DL::DLError

# The engine's code page, by Ruby's.
module LCF
  def self.utf8_to_cp932(text) = text.encode('Windows-31J')
  def self.cp932_to_utf8(bytes) = bytes.dup.force_encoding('Windows-31J').encode('UTF-8')
end
coder = RGSS::Transcoder
{ 'Shift_JIS' => 'Windows-31J', Encoding::UTF_16LE => 'UTF-16LE', 'UTF-16be' => 'UTF-16BE' }.each do |to, real|
  text = 'A花😀'.dup
  text = 'A花'.dup if real == 'Windows-31J'
  made = coder.convert(text, to, nil, {})
  check "to #{real} and back", [hex(made), coder.convert(made, 'UTF-8', nil, {}), coder.convert(made.dup, 'UTF-8', to, {})],
        [hex(text.encode(real)), text, text]
end

abort "win32_check: #{$failed} failed" if $failed > 0
puts "win32_check: PASS (#{want.size} answers of Windows)"
