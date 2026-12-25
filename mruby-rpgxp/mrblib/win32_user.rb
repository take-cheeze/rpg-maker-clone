# frozen_string_literal: true

# What scripts ask Windows about its user (docs/rgss-dll.md): message boxes, the language, and the few registry values
# that RPG Maker's own programs keep. The computer's registry is never read.
class Win32API
  module Windows
    # MessageBox. The desktop program shows one (RGSS._message_box); elsewhere the text goes to the log.
    module MessageBox
      BUTTONS = 15
      OK_ONLY = 0
      OK = 1
      # What MessageBox answers when it could not be shown. No script takes it for a yes.
      NOT_SHOWN = 0

      class << self
        def show(text, title, type)
          answer = RGSS._message_box(text.to_s, title.to_s, type)
          return answer if answer

          $stderr.puts "[RGSS] MessageBox: #{title}: #{text}"
          type & BUTTONS == OK_ONLY ? OK : NOT_SHOWN
        end
      end
    end

    # The user's language, from the environment's; English where that says nothing.
    module Language
      ENGLISH = [0x0409, 'en-US'].freeze
      # The environment's name => Windows' number and name. The first of a language stands for its other countries.
      KNOWN = {
        'ja_JP' => 0x0411, 'ko_KR' => 0x0412, 'zh_CN' => 0x0804, 'zh_TW' => 0x0404, 'de_DE' => 0x0407, 'fr_FR' => 0x040C,
        'es_ES' => 0x0C0A, 'it_IT' => 0x0410, 'pt_BR' => 0x0416, 'pt_PT' => 0x0816, 'ru_RU' => 0x0419, 'pl_PL' => 0x0415,
        'en_US' => 0x0409, 'en_GB' => 0x0809
      }.freeze

      class << self
        def number = current[0]

        def name_to(buffer, room)
          name = "#{Windows.to_utf16(current[1])}\0\0".b
          return 0 if name.bytesize > room * 2

          Windows.put(buffer, name)
          name.bytesize / 2
        end

        private

        def current = @current ||= find(setting)

        def setting
          return '' unless Object.const_defined?(:ENV)

          %w[LC_ALL LC_MESSAGES LANG].map { |name| ENV[name].to_s }.find { |value| !value.empty? }.to_s
        end

        def find(setting)
          name = setting.split('.', 2)[0].to_s
          known = KNOWN.keys.find { |key| key == name } || KNOWN.keys.find { |key| key[0, 2] == name[0, 2] }
          known ? [KNOWN[known], known.tr('_', '-')] : ENGLISH
        end
      end
    end

    # Keys are numbered as they are opened; there is nothing to write to.
    module Registry
      NOT_FOUND = 2
      INVALID_HANDLE = 6
      MORE_DATA = 234
      TEXT = 1
      NUMBER = 4
      ROOTS = { 0x8000_0001 => 'user', 0x8000_0002 => 'machine' }.freeze
      RTP = /\Amachine\\software\\enterbrain\\rgss[23]?\\rtp\z/
      LOCALE = 'user\\control panel\\international'
      SOUND = /\Auser\\software\\enterbrain\\rgss[23]?\z/
      @keys = {}
      @last = 0x0400_0000

      class << self
        def open(root, path, out)
          name = "#{ROOTS[root & 0xFFFF_FFFF] || @keys[root]}\\#{path.to_s.downcase}".chomp('\\')
          return NOT_FOUND unless name == LOCALE || SOUND.match?(name) || (RTP.match?(name) && rtp)

          @last += 4
          @keys[@last] = name
          Windows.put(out, [@last].pack('V'))
          0
        end

        def close(key) = @keys.delete(key) ? 0 : INVALID_HANDLE

        def query(key, name, type, data, size, wide)
          path = @keys[key]
          return INVALID_HANDLE unless path

          value = value(path, name.to_s.downcase)
          return NOT_FOUND unless value

          kind = value.is_a?(Integer) ? NUMBER : TEXT
          bytes = kind == NUMBER ? [value].pack('V') : encode(value, wide)
          Windows.put(type, [kind].pack('V')) if type.is_a?(String)
          room = size.is_a?(String) ? size.unpack('V')[0] : 0
          Windows.put(size, [bytes.bytesize].pack('V')) if size.is_a?(String)
          return 0 unless data.is_a?(String)
          return MORE_DATA if bytes.bytesize > room

          Windows.put(data, bytes)
          0
        end

        private

        def encode(text, wide) = wide ? "#{Windows.to_utf16(text)}\0\0".b : "#{Windows.to_system(text)}\0".b

        # A game looks its RTP up under the name in its Game.ini; there is only one here, whatever its name.
        def value(path, name)
          return name.empty? ? nil : rtp if RTP.match?(path)
          return name == 'locale' ? format('%08X', Language.number) : nil if path == LOCALE

          # The sound settings of the F1 dialog.
          %w[playmusic playsound].include?(name) ? 1 : nil
        end

        def rtp
          folder = Object.const_defined?(:RTP_DIR) ? RTP_DIR.to_s : ''
          folder.empty? ? nil : folder
        end
      end
    end

    # ole32.dll's: the sixteen bytes of a class id written as "{...}".
    INVALID_CLASS = -2_147_221_005

    def self.class_id(text, out)
      digits = from_utf16(text).to_s
      return INVALID_CLASS unless digits.start_with?('{') && digits.end_with?('}')

      GdiPlus.uuid(digits[1...-1], out) == 0 ? 0 : INVALID_CLASS
    end
  end

  { '' => false, 'A' => false, 'W' => true }.each do |suffix, wide|
    fallback('user32', "MessageBox#{suffix}") do |_window, text, title, type|
      text, title = [text, title].map { |value| wide ? Windows.from_utf16(value) : Windows.from_script(value) }
      Windows::MessageBox.show(text, title, type)
    end
    fallback('advapi32', "RegOpenKeyEx#{suffix}") do |root, path, _options, _access, out|
      Windows::Registry.open(root, wide ? Windows.from_utf16(path) : Windows.from_script(path), out)
    end
    fallback('advapi32', "RegQueryValueEx#{suffix}") do |key, name, _reserved, type, data, size|
      Windows::Registry.query(key, wide ? Windows.from_utf16(name) : Windows.from_script(name), type, data, size, wide)
    end
  end
  fallback('advapi32', 'RegCloseKey') { |key| Windows::Registry.close(key) }
  %w[GetUserDefaultLangID GetSystemDefaultLangID GetUserDefaultLCID GetSystemDefaultLCID GetUserDefaultUILanguage
     GetSystemDefaultUILanguage].each { |name| fallback('kernel32', name) { |*| Windows::Language.number } }
  %w[GetUserDefaultLocaleName GetSystemDefaultLocaleName].each do |name|
    fallback('kernel32', name) { |buffer, room| Windows::Language.name_to(buffer, room) }
  end
  fallback('ole32', 'CLSIDFromString') { |text, out| Windows.class_id(text, out) }
end
