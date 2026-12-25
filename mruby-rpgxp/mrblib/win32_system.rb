# frozen_string_literal: true

# More of what scripts ask Windows for (docs/rgss-dll.md): the window's size and title, a keyboard's characters, file
# searches, and whole sections of INI files.
class Win32API
  module Windows
    # The program's own window (RGSS._window).
    module Shell
      RESIZE = 0
      FULL_SCREEN = 1
      SCREEN_SIZE = 2
      KEEP_SIZE = 1
      ALT = [0x12, 0xA4, 0xA5].freeze
      ENTER = 0x0D
      KEY_UP = 2
      WORK_AREA = 0x30
      @alt = false

      class << self
        # The screen's size, or the game's where there is no window.
        def screen = RGSS._window(SCREEN_SIZE, 0, 0) || [RGSS::Graphics.width, RGSS::Graphics.height]

        # The window has no frame here: it is as large inside as outside, and every other measure is 0.
        def metrics(index)
          case index
          when 0, 16, 78 then screen[0]
          when 1, 17, 79 then screen[1]
          else 0
          end
        end

        # The picture is stretched over the window, which stays in the middle of the screen.
        def resize(width, height, flags)
          return 1 if flags & KEEP_SIZE != 0

          return 1 if RGSS._window(RESIZE, width, height)

          RGSS.warn_stub('Win32API user32.SetWindowPos (no window to size)')
          0
        end

        # Scripts press Alt and Enter for the player, which RGSS answers with full screen.
        def press(key, flags)
          down = flags & KEY_UP == 0
          if ALT.include?(key)
            @alt = down
          elsif key == ENTER && @alt
            RGSS._window(FULL_SCREEN, 0, 0) if down
          else
            RGSS.warn_stub("Win32API user32.keybd_event of key #{key}")
          end
          0
        end

        def parameter(action, buffer)
          if action == WORK_AREA
            Windows.put(buffer, [0, 0, *screen].pack('l4'))
            return 1
          end
          RGSS.warn_stub("Win32API user32.SystemParametersInfo of #{action}")
          0
        end

        # The title as Windows counts it: in bytes of the system's code page, or in UTF-16.
        def title(wide)
          text = RGSS.window_title.to_s
          return text.b if text.empty?

          wide ? Windows.to_utf16(text) : Windows.to_system(text)
        end

        def title_text(buffer, room, wide)
          width = wide ? 2 : 1
          return 0 if room <= 0

          text = title(wide).byteslice(0, (room - 1) * width)
          Windows.put(buffer, text + "\0" * width)
          text.bytesize / width
        end

        def retitle(text)
          RGSS.window_title = text
          1
        end
      end
    end

    # The US keyboard: what a virtual key is on it, and which characters it types.
    module Keyboard
      LAYOUT = 0x0409_0409
      # Virtual key => scan code, the key alone, with Shift.
      KEYS = {}
      add = lambda do |scan, plain, shifted, keys|
        keys.each_with_index { |key, i| KEYS[key] = [scan + i, plain[i], shifted[i]] }
      end
      add.call(2, '1234567890', '!@#$%^&*()', [*0x31..0x39, 0x30])
      add.call(0x0C, '-=', '_+', [0xBD, 0xBB])
      add.call(0x10, 'qwertyuiop', 'QWERTYUIOP', 'QWERTYUIOP'.bytes)
      add.call(0x1A, '[]', '{}', [0xDB, 0xDD])
      add.call(0x1E, 'asdfghjkl', 'ASDFGHJKL', 'ASDFGHJKL'.bytes)
      add.call(0x27, ";'`", ':"~', [0xBA, 0xDE, 0xC0])
      add.call(0x2B, '\\', '|', [0xDC])
      add.call(0x2C, 'zxcvbnm', 'ZXCVBNM', 'ZXCVBNM'.bytes)
      add.call(0x33, ',./', '<>?', [0xBC, 0xBE, 0xBF])
      add.call(0x56, '\\', '|', [0xE2])
      add.call(0x37, '*', '*', [0x6A])
      add.call(0x4A, '-', '-', [0x6D])
      add.call(0x4E, '+', '+', [0x6B])
      add.call(0x53, '.', '.', [0x6E])
      add.call(0x35, '/', '/', [0x6F])
      add.call(0x39, ' ', ' ', [0x20])
      add.call(1, "\e", "\e", [0x1B])
      add.call(0x0E, "\b\t", "\b\t", [8, 9])
      add.call(0x1C, "\r", "\r", [0x0D])
      # The number pad types nothing with Shift.
      '789456123'.each_char.with_index { |digit, i| KEYS[digit.ord + 0x30] = [0x47 + i + i / 3, digit, nil] }
      KEYS[0x60] = [0x52, '0', nil]
      KEYS.freeze
      # The scan codes of keys without a character: Shift, Ctrl, Alt, Caps Lock, the arrows and their block, F1 to F12.
      SCANS = {
        0x10 => 0x2A, 0x11 => 0x1D, 0x12 => 0x38, 0x14 => 0x3A, 0x21 => 0x49, 0x22 => 0x51, 0x23 => 0x4F, 0x24 => 0x47,
        0x25 => 0x4B, 0x26 => 0x48, 0x27 => 0x4D, 0x28 => 0x50, 0x2D => 0x52, 0x2E => 0x53, 0x70 => 0x3B, 0x71 => 0x3C,
        0x72 => 0x3D, 0x73 => 0x3E, 0x74 => 0x3F, 0x75 => 0x40, 0x76 => 0x41, 0x77 => 0x42, 0x78 => 0x43, 0x79 => 0x44,
        0x7A => 0x57, 0x7B => 0x58
      }.freeze
      CONTROL_ALONE = {
        8 => "\x7F", 0x0D => "\n", 0x1B => "\e", 0x20 => ' ', 0xDB => "\e", 0xDC => "\x1C", 0xDD => "\x1D", 0xE2 => "\x1C"
      }.freeze
      CONTROL_SHIFT = { 0x32 => "\0", 0x36 => "\x1E", 0xBD => "\x1F" }.freeze
      SHIFT = 0x10
      CONTROL = 0x11
      CAPITAL = 0x14

      class << self
        # MapVirtualKey: 0 gives the key's scan code, 2 its character.
        def map(code, type)
          key = KEYS[code]
          case type
          when 0 then key ? key[0] : SCANS[code] || 0
          when 2 then key ? key[1].upcase.ord : 0
          else
            RGSS.warn_stub("Win32API user32.MapVirtualKey of type #{type}")
            0
          end
        end

        # The character a key types with the keys held in `state` (GetKeyboardState's bytes); nil for none.
        def character(code, state)
          key = KEYS[code]
          return nil unless key

          shift = state.getbyte(SHIFT) & 0x80 != 0
          return control(code, shift) if state.getbyte(CONTROL) & 0x80 != 0

          letter = code >= 0x41 && code <= 0x5A
          shift = !shift if letter && state.getbyte(CAPITAL) & 1 != 0
          shift ? key[2] : key[1]
        end

        private

        # Ctrl with a letter types its number in the alphabet.
        def control(code, shift)
          return (code - 0x40).chr if code >= 0x41 && code <= 0x5A

          (shift ? CONTROL_SHIFT : CONTROL_ALONE)[code]
        end
      end
    end

    # FindFirstFile and its kin. The error a script may ask for with GetLastError is the last of theirs.
    module Search
      NOT_FOUND = 2
      NO_PATH = 3
      NO_MORE = 18
      INVALID_HANDLE = 6
      FOLDER = 0x10
      ARCHIVE = 0x20
      # Seconds from 1601 to 1970.
      EPOCH = 11_644_473_600
      NAME_ROOM = 260
      SHORT_NAME = 14
      @searches = {}
      @last = 0x0300_0000
      @error = 0

      class << self
        attr_reader :error

        def first(pattern, data, wide)
          parts = pattern.tr('\\', '/').split('/', -1)
          mask = parts.pop.to_s
          folder = parts.empty? ? '.' : parts.join('/')
          folder = '/' if folder.empty?
          return fail_with(NO_PATH, -1) unless File.directory?(folder)

          names = matching(folder, mask)
          return fail_with(NOT_FOUND, -1) if names.empty?

          @last += 4
          @searches[@last] = [folder, names]
          describe(folder, names.shift, data, wide)
          @last
        end

        def next(handle, data, wide)
          folder, names = @searches[handle]
          return fail_with(INVALID_HANDLE, 0) unless names
          return fail_with(NO_MORE, 0) if names.empty?

          describe(folder, names.shift, data, wide)
          1
        end

        def close(handle) = @searches.delete(handle) ? 1 : fail_with(INVALID_HANDLE, 0)

        private

        def fail_with(error, result)
          @error = error
          result
        end

        # Sorted without regard to case, as NTFS keeps them; '*.*' means all, and a dot at the end a name without one.
        def matching(folder, mask)
          return [] if mask.empty?

          bare = mask.end_with?('.') && mask.size > 1
          mask = mask[0...-1] if bare
          mask = '*' if mask == '*.*'
          names = Dir.entries(folder).select { |name| match?(name.downcase, mask.downcase) }
          names = names.reject { |name| name.include?('.') && !%w[. ..].include?(name) } if bare
          names.sort_by { |name| [%w[. ..].index(name) || 2, name.downcase] }
        end

        # Whether a name fits a mask of '*' and '?'.
        def match?(name, mask)
          at = star = kept = 0
          star = nil
          i = 0
          while at < name.size
            if i < mask.size && mask[i] == '*'
              star = i
              kept = at
              i += 1
            elsif i < mask.size && (mask[i] == '?' || mask[i] == name[at])
              i += 1
              at += 1
            elsif star
              i = star + 1
              kept += 1
              at = kept
            else
              return false
            end
          end
          i += 1 while mask[i] == '*'
          i >= mask.size
        end

        # WIN32_FIND_DATA. One time stands for all three.
        def describe(folder, name, data, wide)
          path = "#{folder}/#{name}"
          directory = File.directory?(path)
          size = directory ? 0 : File.size(path)
          ticks = (File.mtime(path).to_i + EPOCH) * 10_000_000
          time = [ticks & 0xFFFF_FFFF, ticks >> 32]
          text = wide ? Windows.to_utf16(name) : Windows.to_system(name)
          width = wide ? 2 : 1
          text = text.byteslice(0, (NAME_ROOM - 1) * width)
          bytes = [directory ? FOLDER : ARCHIVE, *time, *time, *time, size >> 32, size & 0xFFFF_FFFF, 0, 0].pack('V11')
          Windows.put(data, bytes + text + "\0" * ((NAME_ROOM + SHORT_NAME) * width - text.bytesize))
        end
      end
    end

    class << self
      # UTF-16 without its NUL, as UTF-8, and back.
      def from_utf16(value)
        return nil unless value.is_a?(String)

        out = "\0" * (value.bytesize * 2 + 1)
        size = from_wide(UTF8, value.bytesize.odd? ? value.byteslice(0, value.bytesize - 1) : value, -1, out, out.bytesize)
        out.byteslice(0, size - 1).force_encoding('UTF-8')
      end

      # All of the text, NULs too.
      def units_to_utf8(bytes)
        out = "\0" * (bytes.bytesize * 2 + 1)
        out.byteslice(0, from_wide(UTF8, bytes, bytes.bytesize / 2, out, out.bytesize)).force_encoding('UTF-8')
      end

      def to_utf16(text)
        out = "\0" * (text.bytesize * 2)
        out.byteslice(0, to_wide(UTF8, text, text.bytesize, out, text.bytesize) * 2)
      end

      # Text between UTF-8 and the system's code page, which is the Japanese one here (SHIFT_JIS).
      def to_system(text) = Object.const_defined?(:LCF) ? LCF.utf8_to_cp932(text).b : text.b
      def from_system(bytes) = Object.const_defined?(:LCF) ? LCF.cp932_to_utf8(bytes) : bytes.dup.force_encoding('UTF-8')

      # What a script hands an "A" function: many give it UTF-8 all the same.
      def from_script(value)
        bytes = text(value).to_s
        utf8 = bytes.dup.force_encoding('UTF-8')
        utf8.valid_encoding? ? utf8 : from_system(bytes)
      end
    end
  end

  # Whole sections, and the "W" functions, whose text goes through the file's own bytes.
  module Ini
    class << self
      def names(buffer, size, file) = fill_list(buffer, list(read(file).map { |line| name(line) }), size)

      # A section's lines as `key=value`, without its comments.
      def section(name, buffer, size, file)
        lines = body(read(file), Windows.text(name)).reject { |line| line.empty? || line[0] == ';' }
        fill_list(buffer, list(lines.map { |line| pair(line)&.join('=') || line }), size)
      end

      def write_section(section, lines, file)
        section = Windows.text(section)
        kept = read(file)
        at = kept.index { |line| same?(name(line), section) } || kept.size
        rest = kept.drop(at + 1).drop_while { |line| name(line).nil? }
        added = []
        if lines.is_a?(String)
          items = lines.b.split("\0\0", 2)[0].to_s.split("\0")
          added = ["[#{section}]"] + items.map { |line| pair(line)&.join('=') || line }
        end
        save(kept.take(at) + added + rest, file)
      end

      def wide_string(section, key, default, buffer, size, file)
        section, key, default = [section, key, default].map { |value| narrow(value) }
        out = "\0" * (size * 3 + 1)
        length = string(section, key, default, out, out.bytesize, Windows.from_utf16(file))
        text = Windows.to_utf16(Windows.from_system(out.byteslice(0, length))).byteslice(0, (size - 1) * 2)
        Windows.put(buffer, "#{text}\0\0".b)
        text.bytesize / 2
      end

      def wide_write(section, key, value, file)
        write(narrow(section), narrow(key), narrow(value), Windows.from_utf16(file))
      end

      private

      def narrow(value) = value.is_a?(String) ? Windows.to_system(Windows.from_utf16(value)) : nil

      # A list that does not fit is cut, and still ends in two NULs.
      def fill_list(buffer, text, size)
        text = text.b
        if text.bytesize + 1 > size
          return 0 if size < 2

          text = text.byteslice(0, size - 2)
          Windows.put(buffer, "#{text}\0\0".b)
          return text.bytesize
        end
        Windows.put(buffer, text.empty? ? "\0\0".b : "#{text}\0".b)
        text.bytesize
      end
    end
  end

  fallback('user32', 'GetSystemMetrics') { |index| Windows::Shell.metrics(index) }
  %w[SystemParametersInfo SystemParametersInfoA].each do |name|
    fallback('user32', name) { |action, _size, buffer, _save| Windows::Shell.parameter(action, buffer) }
  end
  fallback('user32', 'GetDesktopWindow') { |*| Windows::DESKTOP }
  fallback('user32', 'SetWindowPos') { |_window, _after, _x, _y, width, height, flags| Windows::Shell.resize(width, height, flags) }
  fallback('user32', 'MoveWindow') { |_window, _x, _y, width, height, *| Windows::Shell.resize(width, height, 0) }
  fallback('user32', 'keybd_event') { |key, _scan, flags, _extra| Windows::Shell.press(key & 255, flags) }
  # The game's window is the only one, and the player's.
  %w[SetForegroundWindow SetActiveWindow SetFocus].each { |name| fallback('user32', name) { |*| Windows::HWND } }
  %w[FindWindowW FindWindowExW].each { |name| fallback('user32', name) { |*| Windows::HWND } }
  { 'A' => false, 'W' => true, '' => false }.each do |suffix, wide|
    fallback('user32', "GetWindowText#{suffix}") { |_window, buffer, room| Windows::Shell.title_text(buffer, room, wide) }
    fallback('user32', "GetWindowTextLength#{suffix}") { |*| Windows::Shell.title(wide).bytesize / (wide ? 2 : 1) }
    fallback('user32', "SetWindowText#{suffix}") do |_window, text|
      Windows::Shell.retitle(wide ? Windows.from_utf16(text) : Windows.from_script(text))
    end
    %W[MapVirtualKey#{suffix} MapVirtualKeyEx#{suffix}].each do |name|
      fallback('user32', name) { |code, type, *| Windows::Keyboard.map(code, type) }
    end
    fallback('kernel32', "FindFirstFile#{suffix}") do |pattern, data|
      Windows::Search.first(wide ? Windows.from_utf16(pattern) : Windows.from_script(pattern), data, wide)
    end
    fallback('kernel32', "FindNextFile#{suffix}") { |handle, data| Windows::Search.next(handle, data, wide) }
  end
  fallback('kernel32', 'FindClose') { |handle| Windows::Search.close(handle) }
  fallback('kernel32', 'GetLastError') { |*| Windows::Search.error }
  fallback('user32', 'GetKeyboardLayout') { |*| Windows::Keyboard::LAYOUT }
  %w[ToUnicode ToUnicodeEx].each do |name|
    fallback('user32', name) do |code, _scan, state, buffer, *|
      typed = Windows::Keyboard.character(code, state)
      typed ? (Windows.put(buffer, [typed.ord].pack('v')); 1) : 0
    end
  end
  %w[ToAscii ToAsciiEx].each do |name|
    fallback('user32', name) do |code, _scan, state, buffer, *|
      typed = Windows::Keyboard.character(code, state)
      typed ? (Windows.put(buffer, [typed.ord].pack('v')); 1) : 0
    end
  end
  fallback('msvcrt', 'memcpy') { |to, from, size| Pointers.move(to, from, size) }
  ['', 'A'].each do |suffix|
    fallback('kernel32', "GetPrivateProfileSectionNames#{suffix}") { |buffer, size, file| Ini.names(buffer, size, file) }
    fallback('kernel32', "GetPrivateProfileSection#{suffix}") { |*args| Ini.section(*args) }
    fallback('kernel32', "WritePrivateProfileSection#{suffix}") { |*args| Ini.write_section(*args) }
  end
  fallback('kernel32', 'GetPrivateProfileStringW') { |*args| Ini.wide_string(*args) }
  fallback('kernel32', 'WritePrivateProfileStringW') { |*args| Ini.wide_write(*args) }
end
