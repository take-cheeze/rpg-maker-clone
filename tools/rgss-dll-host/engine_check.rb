#!/usr/bin/env ruby
# frozen_string_literal: true

# The engine's Win32API (mruby-rpgxp/mrblib/rgss_library.rb) against a running host, under CRuby: what a game's
# scripts do to load Ruby extensions. Usage: engine_check.rb DIR HOST... (run in DIR with `--serve` and the fixtures).
# RUBY18=1 checks the Ruby 1.8 build of the extension and an RGSS1 DLL name.
require 'open3'

dir = ARGV.shift
module RGSS
  def self.warn_stub(name) = warn("stub #{name}")

  def self.start(dir, command)
    @in, @out, = Open3.popen2(*command, '--serve', 'fixture.dll', EXTENSION, 'rgss_fixture.dll', chdir: dir)
  end

  def self.dll_host_request(text)
    @in.write(text)
    @in.flush
    reply = +''
    while (line = @out.gets)
      line = line.chomp.delete("\r")
      return reply if line == "\x01."

      if line.start_with?("\x01") then reply << line[1..] << "\n"
      elsif !line.empty? then warn "host: #{line}"
      end
    end
    nil
  end
end
EXTENSION = ENV['RUBY18'] ? 'ext_fixture18.so' : 'ext_fixture.so'
RGSS.start(dir, ARGV)
# Win32API as rgss_library.rb defines it, then the host's side of it.
mrblib = File.expand_path('../../mruby-rpgxp/mrblib', __dir__)
library = File.read(File.join(mrblib, 'rgss_library.rb'))
eval("#{library[library.index('class Win32API')...library.index('end unless Object.const_defined?(:Win32API)')]}end",
     TOPLEVEL_BINDING, 'rgss_library.rb')
# The engine's Bitmap, as far as lending one to a DLL goes.
module RGSS
  class Bitmap
    attr_reader :width, :height
    attr_accessor :rgba

    def initialize(width, height, rgba)
      @width = width
      @height = height
      @rgba = rgba
    end

    def disposed? = false
    def draw_text(*) = nil
    def text_size(*) = nil
  end

  PACK = Array.instance_method(:pack)
  UNPACK = String.instance_method(:unpack)
  def self.builtin_pack(items, format) = PACK.bind_call(items, format)
  def self.builtin_unpack(bytes, format) = UNPACK.bind_call(bytes, format)
  def self.bitmap_rgba(bitmap) = bitmap.rgba

  def self.bitmap_set_rgba(bitmap, rgba)
    bitmap.rgba = rgba
  end
end
load File.join(mrblib, 'win32api_host.rb')
load File.join(mrblib, 'trgssx.rb') # Bitmap#object_id
load File.join(mrblib, 'user32.rb') # Array#pack('p')
%w[gdi32_region gdi32 win32_system win32_user rs_input dl].each { |name| load File.join(mrblib, "#{name}.rb") }

$failed = 0
def check(what, got, want)
  return if got == want

  $failed += 1
  warn "FAIL #{what}: got #{got.inspect}, want #{want.inspect}"
end

# A plain DLL function.
buffer = +"hello\0"
check 'a buffer call', [Win32API.new('System/Fixture.dll', 'Upcase', 'pl', 'l').call(buffer, 5), buffer], [5, "HELLO\0"]

# A string's address inside another string, and what the DLL writes behind it.
name = +"\0" * 12
record = [name.bytesize, name].pack('Lp')
check 'a buffer by a packed address', [Win32API.new('fixture', 'FillName', 'p', 'l').call(record), name], [7, "name 12\0\0\0\0\0"]
name[0, 4] = 'NAME'
check 'a string read by address', record[4, 4].unpack('p'), ['NAME 12']
copy = +"\0" * 4
Win32API.new('kernel32', 'RtlMoveMemory', 'pll', 'v').call(copy, record[4, 4].unpack('V')[0] + 1, 3)
check 'RtlMoveMemory sees what the script wrote', copy, "AME\0"
counted = Win32API.new('fixture', 'Count', '', 'l').call
check "a DLL's own string by address", [counted].pack('V').unpack('p'), ['count 1']

# Callbacks: another DLL function by its address, and machine code in a string (mov eax,[esp+4]; add eax,[esp+8]; ret 16).
handle = Win32API.new('kernel32', 'LoadLibrary', 'p', 'l').call("fixture.dll\0")
twice = Win32API.new('kernel32', 'GetProcAddress', 'lp', 'l').call(handle, "Twice\0")
check 'a callback', Win32API.new('fixture', 'Apply', 'll', 'l').call(twice, 20), 41
code = [0x8B, 0x44, 0x24, 0x04, 0x03, 0x44, 0x24, 0x08, 0xC2, 0x10, 0x00].pack('C*')
check 'machine code in a string', Win32API.new('user32', 'CallWindowProc', 'pllll', 'l').call(code, 30, 12, 0, 0), 42

# A DLL that draws on a Bitmap it finds through object_id: 2x2, the top-left pixel is red.
bitmap = RGSS::Bitmap.new(2, 2, [255, 0, 0, 255, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].pack('C*'))
check 'a Bitmap by object_id', Win32API.new('fixture', 'InvertCorner', 'l', 'l').call(bitmap.object_id), 2
check 'what the DLL drew', bitmap.rgba.unpack('C*'), [0, 255, 255, 255, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]

# LoadSo: its script calls Init_LoadSo in msvcrt-ruby191.dll, then load_so.
Win32API.new('msvcrt-ruby191', 'Init_LoadSo', 'ii', 'i').call(method(:method).object_id * 2, Object.object_id * 2)
check 'load_so', load_so("./Data/ext/#{EXTENSION}", 'Init_ext_fixture'), true
check 'a constant', ExtFixture::VERSION, '1.0'
check 'a String read in place', ExtFixture.reverse('abc'), 'cba'
text = +'shout'
ExtFixture.upcase!(text)
check 'a String written in place', text, 'SHOUT'
list = [1, 2.5, 4]
check 'an Array and Floats', [ExtFixture.sum(list), list], [7.5, [1, 2.5, 4, 3]]
check 'rb_funcall into the engine', ExtFixture.join(:a, 12), 'a-12'
check 'a call back to an object', ExtFixture.name_of(String), 'String'
check 'rb_protect', ExtFixture.name_of(nil).include?('name'), true
check 'a C block (rb_iterate)', ExtFixture.scaled([1, 2, 3]), 60
counter = Counter.new(10, 2)
check 'a data object', [counter.add(5), counter.total, counter.class], [20, 20, Counter]
check 'rb_scan_args defaults', Counter.new.add(3), 3
seen = []
Counter.new(3).each { |i| seen << i }
check 'rb_yield', seen, [1, 2, 3]
begin
  Counter.new(2).each
  check 'rb_raise', :returned, :raised
rescue ArgumentError => e
  check 'rb_raise', e.message, 'no block for 2 steps'
end
begin
  counter.add
  check 'an argument count', :returned, :raised
rescue ArgumentError => e
  check 'an argument count', e.message.include?('0 for 1'), true
end
begin
  load_so('./missing.so', 'Init_missing')
  check 'a missing extension', :returned, :raised
rescue LoadError
  nil
end
class SubCounter < Counter; end
check 'a subclass', [SubCounter.new(1).add(1), SubCounter.new.class], [2, SubCounter]

# A DLL that reaches into RGSS301.dll: the script hands it the module handle and object addresses.
Point = Struct.new(:name) do
  attr_accessor :last

  def initialize(x) = @x = x
end
handle = Win32API.new('kernel32', 'GetModuleHandle', 'p', 'l').call(ENV['RUBY18'] ? "RGSS102E\0" : "RGSS301\0")
Win32API.new('rgss_fixture', 'Initialize', 'l', 'v').call(handle)
points = [Point.new(3), Point.new(4), Point.new(5)]
check 'objects by address', Win32API.new('rgss_fixture', 'SumX', 'll', 'l').call(points.size, points.object_id << 1), 12
check 'an instance variable set', points.map(&:last), [nil, nil, true]
address = Win32API.new('rgss_fixture', 'Hello', '', 'l').call
check 'a result by address', ObjectSpace._id2ref(address >> 1), 'hello from the DLL'

abort "engine_check: #{$failed} failure(s)" unless $failed.zero?
puts 'engine_check: PASS'
