# RPG Tsukuru Dante98 / Dante98 II (PC-9801) games. OpenDT's engines play them
# (src/dante98.cxx) and draw every pixel themselves; this gives them RGSS's
# frames and input.
class Dante98
  # The PC-98's vertical syncs against RGSS's frames, both in 0.1 Hz.
  VSYNC_RATE = 564
  FRAME_RATE = 600
  FAST_FORWARD = 8

  # The keys of each engine input, in src/dante98.cxx's Key order.
  KEYS = [
    [RGSS::Input::UP, RGSS::Input::N8],
    [RGSS::Input::DOWN, RGSS::Input::N2],
    [RGSS::Input::LEFT, RGSS::Input::N4],
    [RGSS::Input::RIGHT, RGSS::Input::N6],
    [RGSS::Input::C],
    [RGSS::Input::B],
    [RGSS::Input::SHIFT],
    [RGSS::Input::CTRL],
    [RGSS::Input::L],
    [RGSS::Input::R]
  ].freeze

  # Engine frames per update of a --dante98_keys script: nobody watches one.
  SCRIPT_SPEED = 32

  # --dante98_keys' name of each of KEYS, and the frames a bare one is held and
  # then let go.
  KEY_NAMES = "udlrzxqcpn"
  KEY_PRESS = 4

  def self.vsync
    Fiber.yield
  end

  def initialize(_args)
    two = Dante98._dt_open(GAME_DIR, TEST_PLAY)
    name = two ? "Dante98 II" : "Dante98"
    RGSS.window_title = "RPG Tsukuru #{name}"
    $stderr.puts "[DANTE98] #{name}"
    @engine = Fiber.new { Dante98._dt_run }
    @owed = 0
    @script = DANTE98_KEYS.empty? ? nil : parse_script(DANTE98_KEYS)
  end

  def start
    loop { main_loop }
  rescue RGSS::Timeout
    screenshot
  end

  # Graphics.update first: the engine's picture goes over what it draws.
  def main_loop
    RGSS::Graphics.update
    RGSS::Input.update
    @owed += VSYNC_RATE
    return if @owed < FRAME_RATE

    @owed -= FRAME_RATE
    frames = @script ? SCRIPT_SPEED : RGSS::Input.press?(RGSS::Input::X) ? FAST_FORWARD : 1
    keys = @script ? 0 : held_keys
    while frames > 0
      frames -= 1
      keys = @script.shift if @script
      quit unless keys
      Dante98._dt_input(keys, frames == 0)
      @engine.resume
      # The game's own Quit.
      quit unless @engine.alive?
    end
  end

  private

  def quit
    screenshot
    exit
  end

  # The keys held in each frame of a --dante98_keys script.
  def parse_script(text)
    frames = []
    text.split.each do |step|
      names, count = step.split("*")
      if names.to_i > 0
        names.to_i.times { frames << 0 }
        next
      end
      bits = 0
      names.each_char do |name|
        i = KEY_NAMES.index(name)
        raise ArgumentError, "--dante98_keys: #{step}" unless i

        bits |= 1 << i
      end
      (count ? count.to_i : KEY_PRESS).times { frames << bits }
      KEY_PRESS.times { frames << 0 }
    end
    frames
  end

  def held_keys
    bits = 0
    KEYS.each_with_index do |keys, i|
      bits |= 1 << i if keys.any? { |k| RGSS::Input.press?(k) }
    end
    bits
  end

  def screenshot
    return if DANTE98_SCREENSHOT.empty?
    return if Dante98._dt_screenshot(DANTE98_SCREENSHOT)

    $stderr.puts "[DANTE98] could not write #{DANTE98_SCREENSHOT}"
  end
end
