# frozen_string_literal: true

# biud436's RS-InputCore.dll, which scripts of VX Ace and XP read the wheel, the mouse and typed text with. It listens to
# the messages of the game's window, which no host of DLLs has, so the engine answers in its place.
class Win32API
  module RsInput
    BUTTONS = { 'l' => 1, 'r' => 2, 'm' => 4 }.freeze
    LAST_KEY = 254
    @wheel = 0
    @reset_at = nil
    @text = +''
    @line_done = false
    @seen = nil
    @watching = false
    @watched_at = nil
    @hit = {}
    @hidden = {}

    class << self
      # The last turn since the reset: 1 away from the player, -1 towards them.
      def wheel
        listen
        @wheel
      end

      def reset_wheel
        @wheel = 0
        @reset_at = RGSS::Graphics.frame_count
        0
      end

      def down?(vkey)
        listen
        held?(vkey) ? 1 : 0
      end

      # Whether the key was pressed since the last `clear`. From the first question on, every key is watched.
      def pressed?(vkey)
        @watching = true
        listen
        held?(vkey)
        @hit[vkey] ? 1 : 0
      end

      def any_down?
        listen
        (0..LAST_KEY).any? { |vkey| held?(vkey) } ? 1 : 0
      end

      def clear
        @hit = {}
        (0..LAST_KEY).each { |vkey| @hidden[vkey] = true if Windows.key(vkey, false) & Windows::HELD != 0 }
        0
      end

      # Level 0 is for the letters an input method is still putting together, which never come here.
      def clear_text(level)
        listen
        publish(+'') if level != 0
        0
      end

      def button(name) = Windows.key(BUTTONS[name], false) & Windows::HELD

      private

      # A key cleared while it is held counts again when it is pressed again.
      def held?(vkey)
        return false if vkey > LAST_KEY

        held = Windows.key(vkey, false) & Windows::HELD != 0
        @hidden.delete(vkey) unless held
        held &&= !@hidden[vkey]
        @hit[vkey] = true if held
        held
      end

      def listen
        if @watching && @watched_at != RGSS::Graphics.frame_count
          @watched_at = RGSS::Graphics.frame_count
          (0..LAST_KEY).each { |vkey| held?(vkey) }
        end
        turned = RGSS::Input._turned
        @wheel = turned > 0 ? 1 : -1 if turned != 0 && @reset_at != RGSS::Graphics.frame_count
        typed = RGSS::Input._typed
        return if typed.empty? || typed.equal?(@seen)

        @seen = typed
        typed.each_char { |character| type(character) }
        publish(@text)
      end

      # Enter ends the text: the next character starts a new one.
      def type(character)
        if ["\n", "\r"].include?(character)
          @line_done = true
          return
        end
        @text = +'' if @line_done
        @line_done = false
        @text += character
      end

      def publish(text)
        @text = text
        $input_char = text
      end
    end
  end

  fallback('RS-InputCore', 'RSGetWheelDelta') { |*| RsInput.wheel }
  fallback('RS-InputCore', 'RSResetWheelDelta') { |*| RsInput.reset_wheel }
  fallback('RS-InputCore', 'is_any_key_down') { |*| RsInput.any_down? }
  fallback('RS-InputCore', 'clear') { |*| RsInput.clear }
  fallback('RS-InputCore', 'is_key_down') { |vkey| RsInput.down?(vkey) }
  fallback('RS-InputCore', 'was_key_pressed') { |vkey| RsInput.pressed?(vkey) }
  fallback('RS-InputCore', 'clear_text') { |level| RsInput.clear_text(level) }
  fallback('RS-InputCore', 'get_mouse_x') { |*| RGSS.mouse_x }
  fallback('RS-InputCore', 'get_mouse_y') { |*| RGSS.mouse_y }
  RsInput::BUTTONS.each_key { |name| fallback('RS-InputCore', "get_mouse_#{name}button") { |*| RsInput.button(name) } }
  # The letters still being put together: none.
  fallback('RS-InputCore', 'get_text') { |*| '' }
  %w[is_composing RSInitWithCoreSystem RSRemoveCoreSystem].each { |name| fallback('RS-InputCore', name) { |*| 0 } }
end
