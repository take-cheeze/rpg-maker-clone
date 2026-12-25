# frozen_string_literal: true

# What the player does, under names of their own: scripts replace `Input.press?` and define `Input.mouse_x` with methods
# that ask Windows.
module RGSS::Input
  class << self
    def _held?(key) = @pressed[SYMBOL_KEYS[key]]
    def _hit?(key) = @triggered[SYMBOL_KEYS[key]]
    def _typed = @text
    def _turned = @scroll_y
  end
end

# The Windows functions that many games' scripts call for the keyboard, the mouse, INI files, text conversion and time,
# answered by the engine (docs/rgss-dll.md). The window's top left is the screen's: ScreenToClient changes nothing.
class Win32API
  module Windows
    HWND = 0x10001
    DESKTOP = 0x10010
    HELD = 1
    HIT = 2
    TOGGLED = 4
    SHIFT_JIS = [0, 1, 3, 932].freeze
    UTF8 = 65_001
    # The RGSS button that stands for a virtual key where no keyboard has sent one: touch, a pad, a terminal.
    BUTTONS = {
      0x0D => :C, 0x1B => :B, 0x10 => :SHIFT, 0x11 => :CTRL, 0x12 => :ALT, 0x21 => :L, 0x22 => :R, 0x23 => :END,
      0x24 => :HOME, 0x25 => :LEFT, 0x26 => :UP, 0x27 => :RIGHT, 0x28 => :DOWN, 0x2E => :DELETE,
      0x30 => :N0, 0x31 => :N1, 0x32 => :N2, 0x33 => :N3, 0x34 => :N4, 0x35 => :N5, 0x36 => :N6, 0x37 => :N7,
      0x38 => :N8, 0x39 => :N9, 0x74 => :F5, 0x75 => :F6, 0x76 => :F7, 0x77 => :F8, 0x78 => :F9, 0x7B => :F12
    }.freeze
    @cursor = 0

    class << self
      def key(vkey, take)
        bits = RGSS._vkey(vkey, take)
        return bits if bits

        button = BUTTONS[vkey]
        return 0 unless button

        (RGSS::Input._held?(button) ? HELD : 0) | (RGSS::Input._hit?(button) ? HIT : 0)
      end

      # Windows' own values: a SHORT whose top bit is "held".
      def async_key_state(vkey)
        bits = key(vkey, true)
        (bits & HELD == 0 ? 0 : -32_768) | (bits & HIT == 0 ? 0 : 1)
      end

      def key_state(vkey)
        bits = key(vkey, false)
        (bits & HELD == 0 ? 0 : -128) | (bits & TOGGLED == 0 ? 0 : 1)
      end

      def keyboard_state(buffer)
        put(buffer, (0..255).map { |vkey| key_state(vkey) & 255 }.pack('C*'))
        1
      end

      def rectangle(window, buffer)
        size = window == DESKTOP ? Shell.screen : [RGSS::Graphics.width, RGSS::Graphics.height]
        put(buffer, [0, 0, *size].pack('l4'))
        1
      end

      def show_cursor(show)
        @cursor += show && show != 0 ? 1 : -1
        RGSS._show_cursor(@cursor >= 0)
        @cursor
      end

      # Writes over the start of a String that a function was lent.
      def put(buffer, bytes)
        kept = buffer.bytesize
        bytes = bytes.byteslice(0, kept) if bytes.bytesize > kept
        buffer.replace(bytes.b + buffer.byteslice(bytes.bytesize, kept - bytes.bytesize).b)
        nil
      end

      # The bytes of a C string: up to its NUL. Nil for a null pointer, which a script passes as 0 or nil.
      def text(value)
        return nil unless value.is_a?(String)

        bytes = value.b
        stop = bytes.index("\0")
        stop ? bytes.byteslice(0, stop) : bytes
      end

      def milliseconds
        now = Time.now
        (now.to_i * 1000 + now.usec / 1000) & 0x7FFF_FFFF
      end

      # Text as UTF-16 bytes, and back. A length of -1 means up to the NUL, which then counts.
      def to_wide(codepage, bytes, length, buffer, room)
        source = length < 0 ? "#{text(bytes)}\0" : bytes.b.byteslice(0, length)
        source = LCF.cp932_to_utf8(source) if SHIFT_JIS.include?(codepage) && Object.const_defined?(:LCF)
        units = []
        source.dup.force_encoding('UTF-8').unpack('U*').each do |code|
          if code > 0xFFFF
            code -= 0x10000
            units << (0xD800 | (code >> 10)) << (0xDC00 | (code & 0x3FF))
          else
            units << code
          end
        end
        fill(buffer, units.pack('v*'), room, 2)
      end

      def from_wide(codepage, bytes, length, buffer, room)
        units = bytes.unpack('v*')
        units = length < 0 ? units.take(units.index(0) || units.size) << 0 : units.take(length)
        codes = []
        units.each do |unit|
          if unit >= 0xDC00 && unit < 0xE000 && codes[-1] && codes[-1] >= 0xD800 && codes[-1] < 0xDC00
            codes << (0x10000 + ((codes.pop - 0xD800) << 10) + (unit - 0xDC00))
          else
            codes << unit
          end
        end
        out = codes.pack('U*')
        out = LCF.utf8_to_cp932(out) if SHIFT_JIS.include?(codepage) && Object.const_defined?(:LCF)
        fill(buffer, out, room, 1)
      end

      private

      # Answers the size in characters; nothing is written when asked for it alone, or without the room.
      def fill(buffer, bytes, room, width)
        size = bytes.bytesize / width
        return size if room == 0 || !buffer.is_a?(String)
        return 0 if size > room

        put(buffer, bytes)
        size
      end
    end
  end

  # Strings by address: what Array#pack's 'p' gives and String#unpack's 'p' reads. A host keeps a copy of each at a real
  # address (tools/rgss-dll-host/protocol.hpp); without one the addresses only lead back to the strings here.
  module Pointers
    class Entry
      attr_reader :address, :string, :hosted
      attr_accessor :sent, :kept

      def initialize(address, string, sent, hosted)
        @address = address
        @string = string
        @sent = sent
        @hosted = hosted
      end
    end

    # Past this many the oldest are forgotten; a script that packs afresh each frame would fill the memory.
    KEPT = 256
    MADE_UP = 0x0A00_0000
    # The directives that take one item however large their count, and those that take none.
    ONE = 'aAZbBhHuMmwP'
    NONE = 'xX@'
    @entries = []
    @next = MADE_UP

    class << self
      def address(string)
        return 0 if string.nil?
        return string if string.is_a?(Integer)

        entry = @entries.find { |e| e.string.equal?(string) }
        if entry
          return entry.address if entry.sent.bytesize == string.bytesize

          forget(entry)
        end
        forget(@entries.find { |e| !e.kept }) if @entries.count { |e| !e.kept } >= KEPT
        sent = string.b
        address = shared("P 0 #{sent.unpack('H*')[0]}")
        entry = Entry.new(address || @next, string, sent, !address.nil?)
        unless address
          @next += (sent.bytesize + 16) & ~15
        end
        @entries << entry
        entry.address
      end

      # The address of a string that stays until it is released.
      def keep(string)
        at = address(string)
        @entries.find { |e| e.address == at }.kept = true
        at
      end

      def release(address)
        entry = @entries.find { |e| e.kept && e.address == address }
        forget(entry) if entry
      end

      # A built-in function's arguments, with the strings themselves for the addresses of strings.
      def arguments(values)
        return values if values.none? { |value| pointer?(value) }

        values.map do |value|
          next value unless pointer?(value)

          entry = @entries.find { |e| e.address == value.to_i }
          entry ? entry.string : value.to_i
        end
      end

      # Before a call: what the script wrote into its strings since. One it made longer or shorter keeps the room it had.
      def send_changes
        @entries.each do |entry|
          now = entry.string.b
          next if now == entry.sent

          size = entry.sent.bytesize
          now = now.byteslice(0, size)
          now += "\0".b * (size - now.bytesize)
          next if now == entry.sent

          entry.sent = now
          shared("P #{entry.address} #{now.unpack('H*')[0]}") if entry.hosted
        end
      end

      # After it: what the DLL wrote.
      def changed(address, bytes)
        entry = @entries.find { |e| e.address == address }
        return unless entry

        entry.sent = bytes
        entry.string.replace(bytes) unless entry.string.frozen?
      end

      # `size` bytes at `address`, or up to the NUL without a size; nil where nothing is known to be.
      def read(address, size = nil)
        return nil if address == 0

        entry = holder(address)
        if entry
          bytes = entry.string.b
          bytes = bytes.byteslice(address - entry.address, bytes.bytesize)
          return size ? bytes.byteslice(0, size) : bytes.split("\0", 2)[0].to_s
        end
        pixels = size && Memory.read(address, size)
        return pixels if pixels

        reply = hosted? ? Host.exchange("G #{address}#{" #{size}" if size}") : nil
        reply && reply.start_with?('R s') ? [reply[3..-1].chomp].pack('H*') : nil
      end

      def write(address, bytes)
        entry = holder(address)
        unless entry
          # The host's own memory, where a bitmap it was handed is.
          Memory.write(address, bytes) || (hosted? && Host.call('kernel32', 'RtlMoveMemory', 'l', [address, bytes, bytes.bytesize]))
          return
        end
        return if entry.string.frozen?

        at = address - entry.address
        old = entry.string.b
        bytes = bytes.byteslice(0, old.bytesize - at)
        entry.string.replace(old.byteslice(0, at) + bytes + old.byteslice(at + bytes.bytesize, old.bytesize).to_s)
      end

      # RtlMoveMemory: each end is a String or an address.
      def move(to, from, size)
        bytes = from.is_a?(String) ? from.b.byteslice(0, size) : read(from, size)
        return 0 unless bytes

        to.is_a?(String) ? Windows.put(to, bytes) : write(to, bytes)
        0
      end

      # A pack format with its 'p's as integers, and the items with addresses for their strings.
      def pack(items, format)
        items = items.dup
        at = 0
        plain = format.gsub(/([@a-zA-Z])([_!<>]*)(\*|\d+)?/) do
          text = Regexp.last_match(0)
          kind = Regexp.last_match(1)
          count = Regexp.last_match(3)
          if kind == 'p' || kind == 'P'
            many = kind == 'P' || count.nil? ? 1 : count == '*' ? items.size - at : count.to_i
            many.times { |i| items[at + i] = address(items[at + i]) }
            at += many
            "V#{many}"
          else
            at += if NONE.include?(kind) then 0
                  elsif count.nil? || ONE.include?(kind) then 1
                  else count == '*' ? items.size - at : count.to_i
                  end
            text
          end
        end
        [items, plain]
      end

      # String#unpack of addresses alone: 'p', 'p3', 'p*', or 'P8' for eight bytes at one address.
      def unpack(bytes, format)
        kind = format[0]
        count = format[1..-1]
        return bytes.unpack('V').map { |a| read(a, count.empty? ? 1 : count.to_i) } if kind == 'P'

        bytes.unpack("V#{count}").map { |a| a && read(a) }
      end

      private

      # A number large enough for an address, or a pointer of Ruby's own DL.
      def pointer?(value) = value.is_a?(Integer) ? value >= MADE_UP : value.is_a?(DL::CPtr)

      def hosted?
        Win32API.const_defined?(:Host) && Host.available?
      end

      def shared(line)
        reply = hosted? ? Host.exchange(line) : nil
        reply && reply.start_with?('R i') ? reply[3..-1].to_i : nil
      end

      def forget(entry)
        @entries.delete_if { |e| e.equal?(entry) }
        shared("P #{entry.address}") if entry.hosted
      end

      def holder(address)
        @entries.find { |e| address >= e.address && address < e.address + e.sent.bytesize }
      end
    end
  end

  # GetPrivateProfileString and its kin. Text stays in the file's own bytes, as in Windows' "A" functions.
  module Ini
    class << self
      def string(section, key, default, buffer, size, file)
        section = Windows.text(section)
        key = Windows.text(key)
        lines = read(file)
        value = if section.nil? then list(lines.map { |line| name(line) })
                elsif key.nil? then list(body(lines, section).map { |line| pair(line)&.first })
                else find(lines, section, key) || Windows.text(default) || ''
                end
        return 0 if size <= 0

        value = value.byteslice(0, size - 1)
        Windows.put(buffer, "#{value}\0")
        value.bytesize
      end

      def integer(section, key, default, file)
        value = find(read(file), Windows.text(section), Windows.text(key))
        value ? value.to_i : default
      end

      def write(section, key, value, file)
        section = Windows.text(section)
        key = Windows.text(key)
        value = Windows.text(value)
        lines = read(file)
        from = lines.index { |line| same?(name(line), section) }
        if from.nil?
          return 1 if key.nil? || value.nil?

          from = lines.size
          lines << "[#{section}]"
        end
        to = from + 1
        to += 1 while to < lines.size && name(lines[to]).nil?
        lines = lines[0...from] + changed(lines[from...to], key, value) + lines[to..-1]
        save(lines, file)
      end

      private

      def save(lines, file)
        File.open(path(file), 'wb') { |io| io.write(lines.map { |line| "#{line}\r\n" }.join) }
        1
      rescue SystemCallError, IOError
        0
      end

      # One section's lines with its key set, or taken out when the value is null; none when the key is.
      def changed(lines, key, value)
        return [] if key.nil?

        at = lines.index { |line| same?(pair(line)&.first, key) }
        if value.nil?
          lines.delete_at(at) if at
        elsif at
          lines[at] = "#{key}=#{value}"
        else
          at = lines.size
          at -= 1 while lines[at - 1].empty?
          lines.insert(at, "#{key}=#{value}")
        end
        lines
      end

      def find(lines, section, key)
        found = body(lines, section).map { |line| pair(line) }.find { |entry| entry && same?(entry[0], key) }
        return nil unless found

        value = found[1]
        quoted = value.bytesize > 1 && (value[0] == '"' || value[0] == "'") && value[-1] == value[0]
        quoted ? value.byteslice(1, value.bytesize - 2) : value
      end

      def body(lines, section)
        from = lines.index { |line| same?(name(line), section) }
        return [] unless from

        lines[(from + 1)..-1].take_while { |line| name(line).nil? }
      end

      def name(line)
        close = line[0] == '[' ? line.index(']') : nil
        close && line[1...close]
      end

      def pair(line)
        at = line[0] == ';' ? nil : line.index('=')
        at && [line[0...at].strip, line[(at + 1)..-1].strip]
      end

      def list(names) = names.compact.map { |entry| "#{entry}\0" }.join

      def same?(one, other) = !one.nil? && !other.nil? && one.downcase == other.downcase

      def read(file)
        at = path(file)
        return [] unless File.file?(at)

        File.open(at, 'rb') { |io| io.read.to_s }.b.split("\n").map { |line| line.strip }
      end

      # A bare name is looked for in Windows' own directory there; here everything is the game's.
      def path(file)
        at = Windows.from_script(file).tr('\\', '/')
        return at if File.file?(at)

        parts = at.split('/')
        wanted = parts.pop.to_s.downcase
        folder = parts.empty? ? '.' : parts.join('/')
        found = File.directory?(folder) && Dir.entries(folder).find { |entry| entry.downcase == wanted }
        found ? "#{folder}/#{found}" : at
      end
    end
  end

  fallback('user32', 'GetAsyncKeyState') { |vkey| Windows.async_key_state(vkey) }
  fallback('user32', 'GetKeyState') { |vkey| Windows.key_state(vkey) }
  fallback('user32', 'GetKeyboardState') { |buffer| Windows.keyboard_state(buffer) }
  fallback('user32', 'GetCursorPos') do |point|
    Windows.put(point, [RGSS.mouse_x, RGSS.mouse_y].pack('l2'))
    1
  end
  %w[ScreenToClient ClientToScreen].each { |name| fallback('user32', name) { |_window, _point| 1 } }
  %w[GetClientRect GetWindowRect].each { |name| fallback('user32', name) { |window, rect| Windows.rectangle(window, rect) } }
  %w[FindWindow FindWindowA FindWindowEx FindWindowExA GetActiveWindow GetForegroundWindow GetFocus].each do |name|
    fallback('user32', name) { |*| Windows::HWND }
  end
  %w[RtlMoveMemory RtlCopyMemory].each { |name| fallback('kernel32', name) { |*args| Pointers.move(*args) } }
  fallback('user32', 'ShowCursor') { |show| Windows.show_cursor(show) }
  fallback('winmm', 'timeGetTime') { |*| Windows.milliseconds }
  fallback('kernel32', 'GetTickCount') { |*| Windows.milliseconds }
  fallback('kernel32', 'MultiByteToWideChar') do |codepage, _flags, bytes, length, buffer, room|
    Windows.to_wide(codepage, bytes, length, buffer, room)
  end
  fallback('kernel32', 'WideCharToMultiByte') do |codepage, _flags, bytes, length, buffer, room, *|
    Windows.from_wide(codepage, bytes, length, buffer, room)
  end
  %w[GetPrivateProfileString GetPrivateProfileStringA].each do |name|
    fallback('kernel32', name) { |*args| Ini.string(*args) }
  end
  %w[GetPrivateProfileInt GetPrivateProfileIntA].each { |name| fallback('kernel32', name) { |*args| Ini.integer(*args) } }
  %w[WritePrivateProfileString WritePrivateProfileStringA].each do |name|
    fallback('kernel32', name) { |*args| Ini.write(*args) }
  end
end

# Pointers in packed structures, for Win32API: [buffer].pack('p') is the address of the buffer. RGSS.builtin_pack and RGSS.builtin_unpack
# are the built-in methods.
class Array
  def pack(format)
    return RGSS.builtin_pack(self, format) unless format.include?('p') || format.include?('P')

    items, format = Win32API::Pointers.pack(self, format)
    RGSS.builtin_pack(items, format)
  end
end

class String
  def unpack(format)
    if format.start_with?('p', 'P')
      Win32API::Pointers.unpack(self, format)
    else
      RGSS.builtin_unpack(self, format)
    end
  end

  # What scripts take the NULs out of a filled buffer with; the runtime has only `delete`.
  def delete!(characters)
    kept = self.delete(characters)
    kept.bytesize == bytesize ? nil : replace(kept)
  end
end
