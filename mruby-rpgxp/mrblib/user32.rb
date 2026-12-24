# frozen_string_literal: true

# The Windows functions that many games' scripts call for the keyboard, the mouse, INI files, text conversion and time,
# answered by the engine (docs/rgss-dll.md). The window's top left is the screen's: ScreenToClient changes nothing.
class Win32API
  module Windows
    HWND = 0x10001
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

        (RGSS::Input.press?(button) ? HELD : 0) | (RGSS::Input.trigger?(button) ? HIT : 0)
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

      def rectangle(buffer)
        put(buffer, [0, 0, RGSS::Graphics.width, RGSS::Graphics.height].pack('l4'))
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
        File.open(path(file), 'wb') { |io| io.write(lines.map { |line| "#{line}\r\n" }.join) }
        1
      rescue SystemCallError, IOError
        0
      end

      private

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
        at = Windows.text(file).dup.force_encoding('UTF-8').tr('\\', '/')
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
    Windows.put(point, [RGSS::Input.mouse_x, RGSS::Input.mouse_y].pack('l2'))
    1
  end
  %w[ScreenToClient ClientToScreen].each { |name| fallback('user32', name) { |_window, _point| 1 } }
  %w[GetClientRect GetWindowRect].each { |name| fallback('user32', name) { |_window, rect| Windows.rectangle(rect) } }
  %w[FindWindow FindWindowA FindWindowEx FindWindowExA GetActiveWindow GetForegroundWindow GetFocus].each do |name|
    fallback('user32', name) { |*| Windows::HWND }
  end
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
