# The NScripter runtime shell: boots a game directory (0.txt .. 99.txt or
# nscript.dat) and plays its script -- the role `class RenpyVN` plays for
# Ren'Py. NScr::Interpreter runs the commands; this draws what it queues.
class NScripter
  FRAME_RATE = 60
  OVERLAY_Z = 10_000
  TEXT_Z = 20_000
  # sprites stand above the standing pictures, a lower number in front
  SPRITE_Z = 2_000
  # and lsp2's before all of those
  SPRITE2_Z = 4_000

  def initialize(_args)
    @dir = GAME_DIR
    @script = NScr::Script.load(@dir)
    RGSS::Graphics.resize_screen(@script.width, @script.height)
    RGSS::Graphics.frame_rate = FRAME_RATE
    RGSS.window_title = File.basename(@dir)
    # a game's own default.ttf draws its text: a translation may keep its
    # accented letters in it
    own = File.join(@dir, "default.ttf")
    if File.exist?(own)
      RGSS::Font.default_path = own
    else
      RGSS::Font.default_path ||= RGSS.default_font_path
    end
    @archives = archives = NScr::Archive.open_all(@dir, @script.key_table)
    sub = @script.archive_dir
    sub = NScr.find_file(@dir, sub) unless sub.nil?
    archives.concat(NScr::Archive.open_all(sub, @script.key_table)) unless sub.nil?
    archives.each do |a|
      $stderr.puts "[NSCR-ARCHIVE] #{File.basename(a.path)}: #{a.entries.size} entries"
    end
    $stderr.puts "[NSCR-SCRIPT] lines=#{@script.lines.size} labels=#{@script.labels.size} " \
                 "screen=#{@script.width}x#{@script.height}"
    @interp = NScr::Interpreter.new(@script, @dir)
    @interp.store = NScr::Save::Files.new(@dir)
    RGSS.asset_archive = NScr::Assets.new(archives) unless archives.empty?
    @interp.plugins = NScr::Plugins.new(DllHost)
    @screen = Screen.new(@dir, @script.width, @script.height, @interp.font_height, @interp.plugins)
    @interp.measure = @screen.fonts
    @menu = Menu.new(@screen, @interp, @script.width, @script.height)
    @auto = defined?(NSCR_AUTO_TEST) && NSCR_AUTO_TEST
    @skip = false
    @frames = 0
    @wait = nil
    @wait_until = 0
    @choice = 0
    @mouse_was_down = false
    @right_was_down = false
    # what NSGetClick answers next: left up, right up, wheel, left down, right down
    @clicks = [false, false, 0, false, false]
    @lua = false
    @done = false
    @hits = {}
    # the text field being typed into
    @field = nil
    @button_from = 0
    @auto_from = 0
    start_lua
  end

  def start
    loop do
      main_loop
      break if @done
    end
  rescue RGSS::Timeout
  end

  # One frame: the script acts on the previous frame's input state, then
  # Graphics flips the screen, as every other engine's main_loop does.
  def main_loop
    update unless @done
    @screen.flush_direct
    RGSS::Input.update
    RGSS::Graphics.update
  end

  # ---- what the NS.. functions of Lua ask (NScr::Interpreter#start_lua) ----

  # A file of the game's folder or its archives, or nil.
  def read_file(name)
    path = NScr.find_file(@dir, name)
    return File.open(path, "rb") { |f| f.read } unless path.nil?
    @archives.each { |a| return a.read(name) unless a.entry(name).nil? }
    nil
  end

  # [archive, offset, size]; a loose file has only its name.
  def file_info(name)
    return [name, 0, 0] unless NScr.find_file(@dir, name).nil?
    @archives.each do |a|
      e = a.entry(name)
      return [File.basename(a.path), e.offset, e.size] unless e.nil?
    end
    nil
  end

  def take_clicks
    out = @clicks
    @clicks = [false, false, 0, false, false]
    out
  end

  # Those KEY_CODES has no name for.
  LUA_KEYS = { "CTRL" => 17, "ENTER" => 13 }.freeze

  def key_down?(name)
    name = name.upcase
    vk = LUA_KEYS[name] || KEY_CODES[name]
    vk = VK_F1 + name[1, 2].to_i - 1 if vk.nil? && name.size > 1 && name.start_with?("F")
    vk = name.getbyte(0) if vk.nil? && name.bytesize == 1
    !vk.nil? && vk_down?(vk)
  end

  # Once what the script did to the sprite is done.
  def sprite_size(no, second)
    apply_ops
    @screen.sprite_size(no, second)
  end

  # Whether a sound channel still plays.
  def playing?(channel)
    apply_ops
    @screen.playing?(channel)
  end

  # An NSD.. function, on the screen as the script has left it.
  def direct(op)
    apply_ops
    @screen.direct(op)
  end

  private

  # Runs the game's system.lua, if it has one.
  def start_lua
    return if read_file("system.lua").nil?
    $stderr.puts "[NSCR-LUA] system.lua"
    @lua = true
    begin
      @interp.start_lua(NSLua, self)
    rescue NScr::Error => e
      $stderr.puts "[NSCR] system.lua: #{e.message}"
    end
  end

  def note_clicks(down)
    right = vk_down?(2)
    @clicks[0] = true if @mouse_was_down && !down
    @clicks[1] = true if @right_was_down && !right
    @clicks[2] += RGSS::Input.scroll_y
    @clicks[3] = true if down && !@mouse_was_down
    @clicks[4] = true if right && !@right_was_down
    @right_was_down = right
  end

  def now_ms
    @frames * 1000 / FRAME_RATE
  end

  def update
    @frames += 1
    # the first Input.update is when a backend says whether it has typed text
    return if @frames == 1
    @interp.clock_ms = now_ms
    @interp.skipping = skipping?
    @screen.update
    down = RGSS::Input.mouse_pressed?
    clicked = down && !@mouse_was_down
    close_window if @lua && RGSS._close_asked?
    note_clicks(down) if @lua
    @mouse_was_down = down
    @interp.mouse_down = down
    @interp.release_key unless @interp.last_key.empty? || held?(@interp.last_key, down)
    @interp.mouse_x = RGSS::Input.mouse_x || 0
    @interp.mouse_y = RGSS::Input.mouse_y || 0
    cancel = cancel?
    return update_menu(clicked, cancel) if @menu.open?
    return update_field unless @field.nil?
    # any input takes auto mode off, and does what it does besides
    @interp.auto = false if @interp.auto && (clicked || cancel || confirm?)
    begin_wait if @wait.nil?
    return if @wait.nil? || @menu.open? || !@field.nil?
    if @lua
      @interp.lua_animate
      apply_ops
    end
    if cancel && @wait[0] == :click && @wait[2]
      @interp.ret_int = 0
      answer
      return
    end
    if cancel && (@wait[0] == :click || @wait[0] == :select) && @interp.menu?
      @menu.open("rmenu", false)
      return
    end
    case @wait[0]
    when :click
      # the wheel turned up goes back through the pages, as in NScripter
      if !@auto && RGSS::Input.scroll_y > 0 && @screen.history_size > 0
        @menu.open("lookback", true)
        return
      end
      return unless @auto || clicked || confirm? || skipping? || auto_due?
      # the first click shows the rest of the page, the next one goes on
      if @screen.revealing? && !@auto && !skipping?
        @screen.finish_reveal
      else
        answer
      end
    when :delay
      if trapped?(clicked)
        spring_trap
      elsif now_ms >= @wait_until || (@wait[2] && (@auto || clicked || confirm? || skipping?))
        answer
      end
    when :effect
      if trapped?(clicked)
        spring_trap
      elsif !@screen.fading?
        answer
      elsif @wait[1] && (clicked || confirm? || skipping?)
        @screen.show_now
        answer
      end
    when :select
      update_select(clicked)
    when :button
      update_button(clicked, cancel)
    when :bexec
      update_bexec(clicked, cancel)
    when :end
      finish
    else
      @wait = nil
    end
  end

  def finish
    @interp.lua_notify("end")
    $stderr.puts "[NSCR-END]"
    @done = true
  end

  # The wait on the screen, if any, begins again once Lua has said no.
  def close_window
    $stderr.puts "[NSCR-CLOSE]"
    @menu.close if @menu.open?
    @field.dispose unless @field.nil?
    @field = nil
    @interp.close_window
    @wait = nil
  end

  def confirm?
    RGSS::Input.trigger?(RGSS::Input::C)
  end

  # Cancel or a right click (where the backend tells mouse buttons apart).
  def cancel?
    return true if RGSS::Input.trigger?(RGSS::Input::B)
    return false unless RGSS.respond_to?(:_vkey)
    bits = RGSS._vkey(2, true)
    !bits.nil? && (bits & 2) != 0
  end

  # Holding Ctrl runs through every click wait, as in NScripter; the menu's
  # skip does until the next choice.
  def skipping?
    @skip || RGSS::Input.press?(RGSS::Input::CTRL)
  end

  # Whether auto mode has shown the page for its time, counted from when all of
  # it is there.
  def auto_due?
    return false unless @interp.auto
    @auto_from = now_ms if @screen.revealing?
    ms = @interp.auto_ms
    ms = -ms * @interp.said_chars if ms < 0
    now_ms - @auto_from >= ms
  end

  def pressed?(key)
    RGSS::Input.trigger?(key) || RGSS::Input.repeat?(key)
  end

  def update_menu(clicked, cancel)
    wheel = RGSS::Input.scroll_y
    action = @menu.update(clicked, confirm?, cancel, pressed?(RGSS::Input::UP) || wheel > 0,
                          pressed?(RGSS::Input::DOWN) || wheel < 0,
                          RGSS::Input.mouse_x, RGSS::Input.mouse_y)
    return if action.nil?
    system = @wait[0] == :system
    case action[0]
    when :answer
      @interp.answer_dialog(action[1])
      @wait = nil
      return
    when :save
      save_game(action[1])
    when :load
      return if load_game(action[1])
    when :reset
      $stderr.puts "[NSCR-RESET]"
      @interp.reset!
      @wait = nil
      return
    when :skip
      @skip = true
    when :autoplay
      @interp.auto = true
      @auto_from = now_ms
    when :end
      finish
    end
    answer if system
  end

  def save_game(slot)
    @interp.save_slot(slot)
    $stderr.puts "[NSCR-SAVE] #{slot}"
  rescue NScr::Error, SystemCallError => e
    $stderr.puts "[NSCR] save #{slot}: #{e.message}"
  end

  # true when the game is now the saved one.
  def load_game(slot)
    @interp.load_slot(slot)
    $stderr.puts "[NSCR-LOAD] #{slot}"
    @skip = false
    @wait = nil
    true
  rescue NScr::Error => e
    $stderr.puts "[NSCR] load #{slot}: #{e.message}"
    false
  end

  # A `systemcall` screen; the auto test passes them by.
  def begin_system(kind)
    $stderr.puts "[NSCR-SYSTEM] #{kind}"
    case kind
    when "skip"
      @skip = true
      answer
    when "automode"
      @interp.auto = true
      answer
    when "rmenu", "save", "load", "lookback", "windowerase"
      @auto ? answer : @menu.open(kind, true)
    else
      $stderr.puts "[NSCR] systemcall #{kind}: unsupported"
      answer
    end
  end

  def answer
    @screen.stop_quake
    @interp.resume
    @wait = nil
  end

  # Without a backend that delivers text the field could never be left.
  def begin_field
    @skip = false
    @screen.show_now
    $stderr.puts "[NSCR-INPUT] #{@wait[1]}"
    if !@auto && RGSS::Input.text_host?
      @field = Field.new(@screen.viewport, @wait, @script.width, @script.height)
      return
    end
    $stderr.puts "[NSCR] no typed text here; the field keeps its text" unless @auto
    @interp.answer_text(@wait[1])
    @wait = nil
  end

  def update_field
    return unless @field.update(RGSS::Input.text)
    @interp.answer_text(@field.text)
    @field.dispose
    @field = nil
    @wait = nil
  end

  def trapped?(clicked)
    @interp.trap?(skipping?) && (@auto || clicked || confirm?)
  end

  def spring_trap
    $stderr.puts "[NSCR-TRAP]"
    @interp.spring_trap(skipping?)
    @skip = false
    @screen.show_now
    @wait = nil
  end

  def apply_ops
    @interp.ops.each do |op|
      if op[0] == :skipoff
        @skip = false
      else
        @screen.apply(op)
      end
    end
    @interp.ops.clear
  end

  def begin_wait
    @wait = @interp.run
    @auto_from = now_ms
    apply_ops
    @screen.finish_reveal if @auto || skipping? || @wait[0] != :click
    case @wait[0]
    when :click
      text = @wait[1]
      $stderr.puts "[NSCR-TEXT] #{text.split("\n").join(' / ')}" unless text.empty?
    when :delay
      @wait_until = now_ms + @wait[1]
    when :system
      begin_system(@wait[1])
    when :dialog
      $stderr.puts "[NSCR-DIALOG] #{@wait[1]}"
      if @auto
        @interp.answer_dialog(false)
        @wait = nil
      else
        labels = @wait[3] ? %w[OK キャンセル] : %w[はい いいえ]
        @menu.ask(@wait[1], @wait[2], @wait[3] == :ok ? %w[OK] : labels)
      end
    when :textfield
      begin_field
    when :select
      @skip = false
      rows = @wait[1]
      $stderr.puts "[NSCR-SELECT] #{rows.map { |r| r[2] }.join(' | ')}"
      @choice = 0
      @screen.draw_choices(rows, @choice)
    when :bexec
      begin_buttons
      $stderr.puts "[NSCR-BUTTONS] #{@wait[1].sort.map { |no| "S#{no}" }.join(' ')}"
      @screen.show_now
    when :button
      @skip = false unless @interp.text_buttons
      begin_buttons
      numbers = @wait[1].map { |pair| pair[1] } + @wait[3].map { |area| area[0] }
      $stderr.puts "[NSCR-BUTTONS] #{numbers.sort.join(' ')}"
      @screen.show_now
      @screen.button_picture(@wait[2])
    end
  end

  # Windows key codes, which is what RGSS._vkey answers to.
  VK_MIDDLE = 4
  VK_TAB = 9
  VK_ENTER = 13
  VK_SHIFT = 16
  VK_ESC = 27
  VK_SPACE = 32
  VK_F1 = 112
  # key code, the value btnwait gives it, its name, the command that asks for it
  BUTTON_KEYS = [
    [VK_MIDDLE, -70, "MCLICK", "getmclick"],
    [33, -12, "PAGEUP", "getpage"], [34, -13, "PAGEDOWN", "getpage"],
    [38, -40, "UP", "getcursor"], [39, -41, "RIGHT", "getcursor"],
    [40, -42, "DOWN", "getcursor"], [37, -43, "LEFT", "getcursor"],
    [VK_TAB, -20, "TAB", "gettab"], [45, -50, "INSERT", "getinsert"],
    [90, -51, "Z", "getzxc"], [88, -52, "X", "getzxc"], [67, -53, "C", "getzxc"]
  ].freeze
  KEY_CODES = { "RCLICK" => 2, "MCLICK" => VK_MIDDLE, "RETURN" => VK_ENTER, "SHIFT" => VK_SHIFT, "ESC" => VK_ESC,
                "SPACE" => VK_SPACE, "PAGEUP" => 33, "PAGEDOWN" => 34, "LEFT" => 37, "UP" => 38,
                "RIGHT" => 39, "DOWN" => 40 }.freeze
  # the ones a bexec asks for by itself
  BEXEC_KEYS = %w[getmclick getpage getfunction].freeze

  # Whether a key went down since it was last asked about; false where the
  # backend does not tell keys apart.
  def hit?(vk)
    return false unless RGSS.respond_to?(:_vkey)
    bits = RGSS._vkey(vk, true)
    !bits.nil? && bits >= 0 && (bits & 2) != 0
  end

  # Whether the input of that name is still down.
  def held?(name, mouse_down)
    return false if @auto
    return mouse_down if name == "LCLICK"
    vk = KEY_CODES[name]
    vk = name.getbyte(0) if vk.nil? && name.bytesize == 1
    !vk.nil? && vk_down?(vk)
  end

  def vk_down?(vk)
    return false unless RGSS.respond_to?(:_vkey)
    bits = RGSS._vkey(vk, false)
    !bits.nil? && bits >= 0 && (bits & 1) != 0
  end

  # A button wait starts now: keys hit before it do not count.
  def begin_buttons
    @button_from = now_ms
    BUTTON_KEYS.each { |k| hit?(k[0]) }
    [VK_ENTER, VK_SHIFT, VK_ESC, VK_SPACE].each { |vk| hit?(vk) }
    12.times { |i| hit?(VK_F1 + i) }
    (48..90).each { |vk| hit?(vk) }
  end

  # The input a button wait ends on, other than the mouse on a button:
  # [value, name], or nil. An Enter answers [nil, "RETURN"], which takes the
  # button under the pointer.
  def button_input(bexec, cancel)
    text = @interp.text_buttons && !bexec
    wheel = RGSS::Input.scroll_y
    if wheel > 0
      return [-2, "WHEELUP"] if bexec || text || @interp.wheel
    elsif wheel < 0
      return [-3, "WHEELDOWN"] if bexec || @interp.wheel
      return [0, "WHEELDOWN"] if text
    end
    keys = @interp.button_keys
    BUTTON_KEYS.each do |vk, value, name, asked|
      wanted = keys[asked] ||
               (bexec && (BEXEC_KEYS.include?(asked) || (@interp.bcursor && asked == "getcursor")))
      return [value, name] if wanted && hit?(vk)
    end
    if bexec || keys["getfunction"]
      12.times { |i| return [-21 - i, "F#{i + 1}"] if hit?(VK_F1 + i) }
    end
    if bexec
      (48..57).each { |vk| return [-1, vk.chr] if hit?(vk) }
      (65..90).each { |vk| return [-1, vk.chr] if hit?(vk) }
      return [-1, "SHIFT"] if hit?(VK_SHIFT)
    end
    if hit?(VK_SPACE)
      return [@interp.esc_space ? -11 : 0, "SPACE"]
    end
    if hit?(VK_ENTER) || confirm?
      return [keys["getenter"] ? -19 : nil, "RETURN"]
    end
    return [-10, "ESC"] if @interp.esc_space && hit?(VK_ESC)
    return [-1, "RCLICK"] if cancel
    return [bexec ? -1 : 0, @skip ? "SKIP" : "CTRL"] if (bexec || text) && skipping?
    return [bexec ? -1 : 0, "AUTO"] if (text || (bexec && @interp.text_waiting?)) && auto_due?
    limit = @interp.button_ms
    return nil if limit.nil? || limit < 0 || now_ms - @button_from < limit
    [@interp.wheel ? -5 : -2, "TIMEOUT"]
  end

  # A bexec button wait: the sprite under the pointer shows its hover state,
  # and a click or Enter on it answers "S<n>"; other input answers with its
  # name. The auto test presses the lowest-numbered button.
  def update_bexec(clicked, cancel)
    sprites = @wait[1]
    hover = @screen.sprite_at(sprites, RGSS::Input.mouse_x, RGSS::Input.mouse_y, @interp.btrans)
    @interp.bexec_hover(hover)
    unless @interp.ops.empty?
      apply_ops
      @screen.show_now
    end
    result = nil
    hover = sprites.min if @auto
    if @auto || clicked
      result = hover.nil? ? "LCLICK" : "S#{hover}"
    else
      input = button_input(true, cancel)
      return if input.nil?
      if input[0].nil? && !hover.nil?
        result = "S#{hover}"
      else
        hover = nil
        result = input[1]
      end
    end
    $stderr.puts "[NSCR-BUTTON] #{result}"
    @interp.bexec_answer(result, hover)
    apply_ops
    @screen.show_now
    @wait = nil
  end

  # The auto test presses the lowest-numbered button.
  def update_button(clicked, cancel)
    pairs = @wait[1]
    hover = @screen.button_at(pairs, @wait[3], RGSS::Input.mouse_x, RGSS::Input.mouse_y)
    value = nil
    key = "LCLICK"
    if @auto
      numbers = pairs.map { |pair| pair[1] } + @wait[3].map { |area| area[0] }
      value = numbers.empty? ? 0 : numbers.min
    elsif clicked
      value = hover || 0
    else
      input = button_input(false, cancel)
      return if input.nil?
      value = input[0] || hover || 0
      key = input[1]
    end
    $stderr.puts "[NSCR-BUTTON] #{value}"
    @screen.button_picture(nil)
    @interp.press(value, key)
    @wait = nil
  end

  def update_select(clicked)
    rows = @wait[1]
    picked = @auto
    index = @choice
    if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
      index = (index - 1) % rows.size
    elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
      index = (index + 1) % rows.size
    elsif confirm?
      picked = true
    else
      hover = @screen.choice_at(rows, RGSS::Input.mouse_x, RGSS::Input.mouse_y)
      unless hover.nil?
        index = hover
        picked = true if clicked
      end
    end
    if index != @choice
      @choice = index
      @screen.draw_choices(rows, @choice)
    end
    return unless picked
    $stderr.puts "[NSCR-PICK] #{@choice} #{rows[@choice][2]}"
    @interp.choose(@choice)
    @wait = nil
  end

  # NScr::Plugins' way to tools/rgss-dll-host, which runs only when the player
  # asked for it (docs/nscr-dll.md).
  module DllHost
    def self.request(line)
      RGSS.respond_to?(:dll_host_request) ? RGSS.dll_host_request(line + "\n") : nil
    end
  end

  # The picture: background, three standing images, the text window and its
  # text, and the old screen held above them while an effect fades it out.
  class Screen
    SELECT_ON = "#ffffff"
    SELECT_OFF = "#a0a0a0"
    HISTORY = 50
    # milliseconds a character until the script says (`defaultspeed`)
    TEXT_SPEED = 20

    attr_reader :viewport

    def initialize(dir, width, height, font_height, plugins)
      @plugins = plugins
      # sprite number => [sprite, layer number] of the plugin layers shown
      @layers = {}
      @layer_ms = 0
      @plugin_effect = false
      @dir = dir
      @w = width
      @h = height
      @viewport = RGSS::Viewport.new(0, 0, width, height)
      @bg = RGSS::Sprite.new(@viewport)
      @bg.bitmap = RGSS::Bitmap.new(width, height)
      @bg.bitmap.fill_rect(0, 0, width, height, RGSS::Color.new(0, 0, 0, 255))
      @standing = {}
      @sprites = {}
      @sprites2 = {}
      # the [:char] ops of the page on show, and of the pages before it
      @page = []
      @history = []
      @btn_spec = nil
      # [:char] ops not yet drawn, and the time owed to them
      @reveal = []
      @reveal_ms = 0
      @char_ms = TEXT_SPEED
      @default_ms = TEXT_SPEED
      @bgm_volume = 100
      @bgm_down = false
      @bgm_ducked = false
      @sounds = Sounds.new
      @btn_hover = RGSS::Sprite.new(@viewport)
      @btn_hover.z = SPRITE_Z + 1
      @btn_hover.visible = false
      # its own viewport, so a scroll can move the new picture without it
      @overlay_viewport = RGSS::Viewport.new(0, 0, width, height)
      @overlay_viewport.z = 1
      @overlay = RGSS::Sprite.new(@overlay_viewport)
      @overlay.z = OVERLAY_Z
      @overlay.visible = false
      @holding = false
      @fade_left = 0
      @fade_total = 0
      # [axis, count, frames, frames done]
      @quake = nil
      @shot = nil
      # monocro's colour and nega's mode, and the picture as they make it
      @monocro = nil
      @nega = 0
      @filter = RGSS::Sprite.new(@viewport)
      @filter.z = OVERLAY_Z - 1
      @filter.visible = false
      # what blt drew, until the next print
      @blt = RGSS::Sprite.new(@viewport)
      @blt.z = OVERLAY_Z
      @blt.visible = false
      @blt_source = nil
      @blt_spec = nil
      @effect_dlls = {}
      @effect = 10
      # the dissolve map of effects 15 / 18, the new picture of effect 17
      @mask = nil
      @mosaic = nil
      @mosaic_level = -1
      @back = RGSS::Sprite.new(@viewport)
      @back.z = TEXT_Z
      @back.bitmap = RGSS::Bitmap.new(width, height)
      @text = RGSS::Sprite.new(@viewport)
      @text.z = TEXT_Z + 1
      @text.bitmap = RGSS::Bitmap.new(width, height)
      @font_h = font_height
      @bold = true
      @transmode = "leftup"
      @underline = height - 1
      draw_back("#999999", [0, 0, width - 1, height - 1])
      show_text(false)
      @keep_text = false
      init_direct
    end

    def fonts
      @fonts ||= NScr::Fonts.new(@dir)
    end

    def fading?
      @fade_left > 0 || @plugin_effect
    end

    QUAKE_SIZE = 12

    # A quake swings the picture `count` times, less and less.
    def step_quake
      axis, count, total, done = @quake
      if done >= total
        stop_quake
        return
      end
      @quake[3] = done + 1
      if axis == "quake"
        @viewport.ox = count * (rand(3) - 1) * 2
        @viewport.oy = count * (rand(3) - 1) * 2
        return
      end
      swing = Math.sin(2 * Math::PI * count * done / total) * QUAKE_SIZE * count * (total - done) / total
      if axis == "quakex"
        @viewport.ox = -swing.to_i
      else
        @viewport.oy = -swing.to_i
      end
    end

    def stop_quake
      return if @quake.nil?
      @quake = nil
      @viewport.ox = 0
      @viewport.oy = 0
    end

    # The screen as it is, at w x h, for savescreenshot; 0 x 0 forgets it.
    def take_screenshot(w, h)
      flush_direct
      @shot.dispose unless @shot.nil?
      @shot = nil
      return if w <= 0 || h <= 0
      full = RGSS::Graphics.snap_to_bitmap
      if full.nil?
        $stderr.puts "[NSCR] getscreenshot: the screen cannot be read here"
        return
      end
      @shot = RGSS::Bitmap.new(w, h)
      @shot.stretch_blt(RGSS::Rect.new(0, 0, w, h), full, RGSS::Rect.new(0, 0, full.width, full.height))
      full.dispose
    end

    def save_screenshot(name)
      if @shot.nil?
        $stderr.puts "[NSCR] savescreenshot: #{name}: no getscreenshot before it"
        return
      end
      path = Screen.output_path(@dir, name)
      File.open(path, "wb") { |f| f.write(Screen.bmp(@shot.width, @shot.height, RGSS.bitmap_rgba(@shot))) }
    rescue NScr::Error, SystemCallError => e
      $stderr.puts "[NSCR] savescreenshot: #{name}: #{e.message}"
    end

    # Where a script's file goes: always under the game folder, whose missing
    # folders are made.
    def self.output_path(dir, name)
      parts = name.tr("\\", "/").split("/")
      parts.delete_if { |part| part.empty? || part == "." }
      bad = parts.empty? || parts.any? { |part| part == ".." || part.include?(":") }
      raise NScr::Error, "not a path in the game folder" if bad
      file = parts.pop
      parts.each do |part|
        found = NScr.entry_named(dir, part)
        dir = "#{dir}/#{found || part}"
        Dir.mkdir(dir) if found.nil?
      end
      "#{dir}/#{NScr.entry_named(dir, file) || file}"
    end

    # A 24-bit bottom-up BMP of R, G, B, A bytes.
    def self.bmp(w, h, rgba)
      stride = (w * 3 + 3) / 4 * 4
      out = "\0" * (54 + stride * h)
      out.setbyte(0, 0x42)
      out.setbyte(1, 0x4d)
      fields = [[2, 54 + stride * h], [10, 54], [14, 40], [18, w], [22, h], [26, 1], [28, 24], [34, stride * h]]
      fields.each do |at, v|
        (at == 26 || at == 28 ? 2 : 4).times { |i| out.setbyte(at + i, (v >> (8 * i)) & 0xff) }
      end
      h.times do |y|
        from = (h - 1 - y) * w * 4
        to = 54 + y * stride
        w.times do |x|
          3.times { |c| out.setbyte(to + x * 3 + c, rgba.getbyte(from + x * 4 + 2 - c)) }
        end
      end
      out
    end

    # bgmdownmode: the music is at half while the voice channel plays.
    def duck_bgm
      voice = @bgm_down && @sounds.playing?(Sounds::VOICE) ? true : false
      return if voice == @bgm_ducked
      @bgm_ducked = voice
      RGSS::Audio.bgm_volume(heard_bgm_volume)
    end

    def heard_bgm_volume
      @bgm_ducked ? @bgm_volume / 2 : @bgm_volume
    end

    def update
      @sounds.update
      duck_bgm
      step_quake unless @quake.nil?
      step_layers unless @layers.empty?
      step_plugin_effect if @plugin_effect
      if @fade_left > 0
        @fade_left -= 1
        step_effect(@fade_total - @fade_left)
        finish_effect if @fade_left == 0
      end
      unless @reveal.empty?
        @reveal_ms += 1000 / FRAME_RATE
        while !@reveal.empty? && @reveal_ms >= @char_ms
          @reveal_ms -= @char_ms
          op = @reveal.shift
          draw_string(op[1], op[2], op[3], op[4], op[5])
        end
      end
      @viewport.update
    end

    def apply(op)
      case op[0]
      when :char
        end_direct
        show_text(true)
        @page << op
        if @char_ms > 0
          @reveal << op
        else
          draw_string(op[1], op[2], op[3], op[4], op[5])
        end
      when :textspeed
        @char_ms = op[1] || @default_ms
      when :defaultspeed
        @default_ms = op[1]
        @char_ms = op[1]
      when :clear
        end_direct
        @reveal = []
        @reveal_ms = 0
        unless @page.empty?
          @history << @page
          @history.shift if @history.size > HISTORY
          @page = []
        end
        @text.bitmap.clear
      when :window
        @font_h = op[1]
        @bold = op[2]
        draw_back(op[4], op[5])
      when :texton
        end_direct
        show_text(true)
      when :erasetextwindow
        @keep_text = !op[1]
      when :textoff
        end_direct
        show_text(false)
      when :direct_end
        end_direct
      when :bg
        hold_screen
        set_background(op[1])
      when :ld
        hold_screen
        set_standing(op[1], op[2])
      when :cl
        hold_screen
        clear_standing(op[1])
      when :lsp
        hold_screen
        if op[2].start_with?("*")
          set_layer(op[1], op[2], op[6])
        else
          set_sprite(op[1], op[2], op[3], op[4], op[5], op[6])
        end
      when :layer_changed
        refresh_layers if !@holding && @layers.any? { |_no, entry| entry[1] == op[1] }
      when :csp
        hold_screen
        clear_sprite(op[1])
      when :vsp
        hold_screen
        entry = @sprites[op[1]]
        entry[0].visible = op[2] unless entry.nil?
      when :msp
        hold_screen
        move_sprite(op[1], op[2], op[3], op[4], op[5])
      when :lsp2
        hold_screen
        set_sprite2(op[1], op[2, 9])
      when :msp2
        hold_screen
        entry = @sprites2[op[1]]
        place_sprite2(entry, op[2, 6]) unless entry.nil?
      when :csp2
        hold_screen
        clear_sprite2(op[1])
      when :vsp2
        hold_screen
        entry = @sprites2[op[1]]
        entry.visible = op[2] unless entry.nil?
      when :mosaic
        run_mosaic(op[1], op[2], op[3], op[4])
      when :pointer
        RGSS._show_cursor(op[1]) if RGSS.respond_to?(:_show_cursor)
      when :cell
        hold_screen
        show_cell(op[1], op[2])
      when :effect
        hold_screen if direct_open?
        run_effect(op[1], op[2], op[3])
      when :bgm
        $stderr.puts "[NSCR-BGM] #{op[1]}"
        path = asset_path(op[1])
        volume = heard_bgm_volume
        # an ME would bring the BGM before it back when it ends
        RGSS::Audio.bgm_stop
        if op[2]
          RGSS::Audio.bgm_play(path, volume, 100, 0, op[3])
        else
          RGSS::Audio.me_play(path, volume, 100, op[3])
        end
      when :bgm_stop
        # fades an ME too: both play on the one music stream
        op[1] > 0 ? RGSS::Audio.bgm_fade(op[1]) : RGSS::Audio.bgm_stop
      when :se
        if op[5]
          @sounds.play_then_loop(op[1], asset_path(op[2]), op[5], op[4])
        else
          @sounds.play(op[1], asset_path(op[2]), op[3], op[4])
        end
      when :loopbgm
        @sounds.loopbgm(asset_path(op[1]), asset_path(op[2]))
      when :loopbgm_stop
        @sounds.stop_loopbgm
      when :bgmdownmode
        @bgm_down = op[1]
      when :volume
        case op[1]
        when :bgm
          @bgm_volume = op[2]
          RGSS::Audio.bgm_volume(heard_bgm_volume)
        when :voice
          @sounds.voice_volume = op[2]
        else
          @sounds.se_volume = op[2]
        end
      when :channel_volume
        @sounds.set_volume(op[1], op[2])
      when :channel_fade
        @sounds.fade(op[1], op[2], op[3], op[4] * FRAME_RATE / 1000, op[5])
      when :said
        $stderr.puts "[NSCR-TEXT] #{op[1].split("\n").join(' / ')}"
      when :se_stop
        @sounds.stop(op[1])
      when :monocro
        hold_screen
        @monocro = op[1].nil? ? nil : Screen.color(op[1])
      when :nega
        hold_screen
        @nega = op[1]
      when :blt
        blt_picture(op[1], op[2])
      when :quake
        @quake = [op[1], op[2], op[3] * FRAME_RATE / 1000, 0]
      when :textshow
        @text.visible = op[1]
      when :screenshot
        take_screenshot(op[1], op[2])
      when :savescreenshot
        save_screenshot(op[1])
      when :caption
        RGSS.window_title = op[1]
      when :hold_close
        RGSS._hold_close(true) if RGSS.respond_to?(:_hold_close)
      when :transmode
        @transmode = op[1]
      when :underline
        @underline = op[1]
      when :reset
        @monocro = nil
        @nega = 0
        clear_blt
        @page = []
        @history = []
        hold_screen
        set_background("#000000")
        clear_sprite(-1)
        clear_sprite2(-1)
        drop_overlay
      end
    end

    def draw_choices(rows, selected)
      show_text(true)
      rows.each_with_index do |row, i|
        @text.bitmap.fill_rect(row[0], row[1], @w - row[0], @font_h + 4, RGSS::Color.new(0, 0, 0, 0))
        draw_string(row[0], row[1], row[2], i == selected ? SELECT_ON : SELECT_OFF)
      end
    end

    # The row under a point, or nil.
    def choice_at(rows, x, y)
      return nil if x.nil? || y.nil?
      rows.each_with_index do |row, i|
        return i if x >= row[0] && y >= row[1] && y < row[1] + @font_h + 4
      end
      nil
    end

    # Shows what is pending without an effect.
    def show_now
      refresh_layers
      refresh_filter
      drop_overlay
    end

    # The lowest-numbered (front) of the sprites that covers a point, shown or
    # not: a bexec button may hide itself for another sprite while hovered.
    # solid: only where its picture is not transparent.
    def sprite_at(numbers, x, y, solid)
      return nil if x.nil? || y.nil?
      numbers.sort.each do |no|
        entry = @sprites[no]
        next if entry.nil?
        sprite = entry[0]
        rect = sprite.src_rect
        next if x < sprite.x || x >= sprite.x + rect.width || y < sprite.y || y >= sprite.y + rect.height
        return no if !solid || sprite.bitmap.get_pixel(rect.x + x - sprite.x, rect.y + y - sprite.y).alpha > 0
      end
      nil
    end

    # The picture `btn` areas show while a button wait lasts; nil ends it.
    def button_picture(spec)
      @btn_hover.visible = false
      return if spec == @btn_spec
      old = @btn_hover.bitmap
      @btn_hover.bitmap = nil
      old.dispose unless old.nil?
      @btn_spec = spec
      @btn_hover.bitmap = load_image(spec, "copy", "btndef") unless spec.nil?
    end

    # The button under a point, or nil. A sprite button with a second cell
    # shows it while the pointer is over it; a `btn` area shows its part of
    # the btndef picture.
    def button_at(pairs, areas, x, y)
      found = nil
      @btn_hover.visible = false
      areas.each do |area|
        next if x.nil? || y.nil? || x < area[1] || y < area[2] || x >= area[1] + area[3] || y >= area[2] + area[4]
        found = area[0]
        next if @btn_hover.bitmap.nil?
        @btn_hover.src_rect = RGSS::Rect.new(area[5], area[6], area[3], area[4])
        @btn_hover.x = area[1]
        @btn_hover.y = area[2]
        @btn_hover.visible = true
        break
      end
      pairs.each do |pair|
        entry = @sprites[pair[0]]
        next if entry.nil?
        sprite = entry[0]
        rect = sprite.src_rect
        over = sprite.visible && !x.nil? && !y.nil? &&
               x >= sprite.x && x < sprite.x + rect.width &&
               y >= sprite.y && y < sprite.y + rect.height
        show_cell(pair[0], over ? 1 : 0) if entry[1] > 1
        found = pair[1] if over && found.nil?
      end
      found
    end

    # Whether the page is still appearing character by character.
    def revealing?
      !@reveal.empty?
    end

    def finish_reveal
      @reveal.each { |op| draw_string(op[1], op[2], op[3], op[4], op[5]) }
      @reveal = []
      @reveal_ms = 0
    end

    def history_size
      @history.size
    end

    # Shows a page already read in place of the current one.
    def show_page(index)
      draw_page(@history[index])
    end

    def show_current
      draw_page(@page)
    end

    def playing?(channel)
      @sounds.playing?(channel)
    end

    # [width, height, cells], or nil without such a sprite.
    def sprite_size(no, second)
      sprite = second ? @sprites2[no] : (@sprites[no] || [nil])[0]
      return nil if sprite.nil?
      rect = sprite.src_rect
      [rect.width, rect.height, sprite.bitmap.width / rect.width]
    end

    def show_text(on)
      @back.visible = on
      @text.visible = on
    end

    private

    def draw_page(page)
      @reveal = []
      @text.bitmap.clear
      page.each { |op| draw_string(op[1], op[2], op[3], op[4], op[5]) }
      show_text(true)
    end

    # face: Ponscripter's [font file, size, italic, bold] for one letter.
    def draw_string(x, y, text, color, face = nil)
      font = @text.bitmap.font
      height = @font_h
      if face.nil?
        font.size = height
        font.bold = @bold
      else
        height = face[1]
        fonts.apply(font, face)
        font.bold = true if @bold
      end
      font.color = Screen.color(color)
      @text.bitmap.draw_text(x, y, @w - x, height + 4, text)
    end

    def self.color(spec, alpha = 255)
      v = spec[1, 6].to_i(16)
      RGSS::Color.new((v >> 16) & 255, (v >> 8) & 255, v & 255, alpha)
    end

    # NScripter multiplies the picture by the window colour; a black veil of
    # the matching strength stands in for that.
    def draw_back(back, rect)
      b = @back.bitmap
      b.clear
      x1 = rect[0] || 0
      y1 = rect[1] || 0
      if back.start_with?("#")
        x2 = rect[2] || @w - 1
        y2 = rect[3] || @h - 1
        c = Screen.color(back)
        veil = 255 - (c.red + c.green + c.blue) / 3
        b.fill_rect(x1, y1, x2 - x1 + 1, y2 - y1 + 1, RGSS::Color.new(0, 0, 0, veil.to_i))
      else
        image = load_image(back, nil, "setwindow")
        return if image.nil?
        b.blt(x1, y1, image, RGSS::Rect.new(0, 0, image.width / Screen.split_spec(back)[1], image.height))
        image.dispose
      end
    end

    # Keeps the screen as it is now above the changes that follow, until an
    # effect shows them. The text window goes with it, as NScripter's does.
    def hold_screen
      flush_direct
      return end_direct if @holding
      shown = @text.visible
      show_text(false)
      snap = RGSS::Graphics.snap_to_bitmap
      # under `erasetextwindow 0` the window stays, live, over the held picture
      show_text(true) if shown && @keep_text
      end_direct
      return if snap.nil?
      @overlay.bitmap = snap
      @overlay.x = 0
      @overlay.y = 0
      @overlay.opacity = 255
      @overlay.visible = true
      @holding = true
    end

    def drop_overlay
      @fade_left = 0
      @plugin_effect = false
      return unless @holding
      @holding = false
      @overlay.visible = false
      old = @overlay.bitmap
      @overlay.bitmap = nil
      old.dispose unless old.nil?
      @viewport.ox = 0
      @viewport.oy = 0
      @mask.dispose unless @mask.nil?
      @mask = nil
      drop_mosaic
    end

    def run_effect(number, ms, mask)
      clear_blt
      refresh_layers
      refresh_filter
      return if number == 99 && ms > 0 && @holding && start_plugin_effect(mask, ms)
      if number == 99 && !@effect_dlls.key?(mask)
        @effect_dlls[mask] = true
        $stderr.puts "[NSCR] effect plugin #{mask.inspect} is not run (docs/nscr-dll.md); cross-fading"
      end
      frames = ms * FRAME_RATE / 1000
      if !@holding || number == 1 || frames < 1
        drop_overlay
        return
      end
      @effect = number
      @fade_total = frames
      @fade_left = frames
      case number
      when 15, 18
        @mask = effect_mask(mask)
        @effect = 10 if @mask.nil?
      when 16
        @mosaic_level = -1
      when 17
        @mosaic_level = -1
        drop_mosaic
        @mosaic = snap_without([@overlay])
        @effect = 10 if @mosaic.nil?
      end
    end

    # effect numbers of its own for mosaicout and mosaicin
    MOSAIC_OUT = -1
    MOSAIC_IN = -2

    def run_mosaic(open, size, steps, ms)
      clear_blt
      refresh_layers
      refresh_filter
      hold_screen
      frames = ms * FRAME_RATE / 1000
      if !@holding || (open && frames < 1)
        drop_overlay
        return
      end
      drop_mosaic
      @mosaic = open ? snap_without([@overlay]) : RGSS::Graphics.snap_to_bitmap
      if @mosaic.nil?
        $stderr.puts "[NSCR] mosaic: the screen cannot be read here"
        drop_overlay
        return
      end
      @effect = open ? MOSAIC_IN : MOSAIC_OUT
      @mosaic_level = -1
      @mosaic_size = size
      @mosaic_steps = steps
      if frames < 1
        mosaic(@mosaic, size)
        finish_effect
        return
      end
      @fade_total = frames
      @fade_left = frames
    end

    # A mosaicout stays on the screen for the next effect to start from.
    def finish_effect
      if @effect == MOSAIC_OUT
        drop_mosaic
      else
        drop_overlay
      end
    end

    def drop_mosaic
      @mosaic.dispose unless @mosaic.nil?
      @mosaic = nil
    end

    # The screen as it is without these sprites, or nil.
    def snap_without(sprites)
      shown = sprites.map { |sprite| sprite.visible }
      sprites.each { |sprite| sprite.visible = false }
      snap = RGSS::Graphics.snap_to_bitmap
      sprites.each_with_index { |sprite, i| sprite.visible = shown[i] }
      snap
    end

    # A plugin's transition: its host draws each frame from the old and the
    # new picture. False when no host runs it.
    def start_plugin_effect(call, ms)
      new = snap_without([@text, @back, @overlay])
      return false if new.nil? || call.nil?
      started = @plugins.start_effect(call, @w, @h, ms, RGSS.bitmap_rgba(@overlay.bitmap), RGSS.bitmap_rgba(new))
      new.dispose
      return false unless started
      $stderr.puts "[NSCR-PLUGIN] effect #{call}"
      @plugin_effect = true
    end

    def step_plugin_effect
      frame = @plugins.effect_frame
      if frame.nil?
        drop_overlay
      elsif frame != :same
        RGSS.bitmap_set_rgba(@overlay.bitmap, frame)
      end
    end

    # A plugin layer draws on the whole picture beneath it, so its sprite is as
    # large as the screen; its place in the script says nothing.
    def set_layer(no, spec, visible)
      clear_sprite(no)
      layer = spec[1, spec.size - 1].to_i
      # setlayer has said why
      return unless @plugins.layer?(layer)
      sprite = RGSS::Sprite.new(@viewport)
      sprite.bitmap = RGSS::Bitmap.new(@w, @h)
      sprite.z = SPRITE_Z - no
      sprite.visible = visible
      @sprites[no] = [sprite, 1]
      @layers[no] = [sprite, layer]
      $stderr.puts "[NSCR-PLUGIN] layer #{layer} on sprite #{no}"
    end

    # The picture has changed: every layer draws on the new one, the hindmost
    # first.
    def refresh_layers
      @layers.keys.sort.reverse.each do |no|
        sprite, layer = @layers[no]
        next unless sprite.visible
        above = [@text, @back, @overlay, @blt, @filter, @btn_hover, @direct]
        @sprites2.each { |_other, sprite2| above << sprite2 }
        @sprites.each { |other, entry| above << entry[0] if other <= no || other >= NScr::Interpreter::OWN_SPRITES }
        snap = snap_without(above)
        if snap.nil?
          $stderr.puts "[NSCR] layer: the screen cannot be read here"
          return
        end
        draw_layer(no, layer, RGSS.bitmap_rgba(snap))
        snap.dispose
      end
    end

    # rgba: the picture beneath, or nil for the one the layer got last.
    def draw_layer(no, layer, rgba)
      drawn = @plugins.draw(layer, @w, @h, rgba)
      RGSS.bitmap_set_rgba(@layers[no][0].bitmap, drawn) unless drawn.nil?
    end

    # With one layer on show its Timer needs no new look at what is beneath;
    # with more, each stands on the ones behind it.
    def step_layers
      @layer_ms += 1000 / FRAME_RATE
      return if @holding
      shown = @layers.keys.select { |no| @layers[no][0].visible }
      changed = shown.select { |no| @plugins.tick(@layers[no][1], @layer_ms) }
      return if changed.empty?
      if shown.size == 1
        draw_layer(shown[0], @layers[shown[0]][1], nil)
      else
        refresh_layers
      end
    end

    # Redraws the picture under monocro and nega. As in NScripter it changes
    # with the next print, not with the sprites.
    def refresh_filter
      old = @filter.bitmap
      @filter.visible = false
      @filter.bitmap = nil
      old.dispose unless old.nil?
      return if @monocro.nil? && @nega == 0
      snap = snap_without([@text, @back, @overlay, @blt, @direct])
      if snap.nil?
        $stderr.puts "[NSCR] monocro / nega: the screen cannot be read here"
        return
      end
      rgba = RGSS.bitmap_rgba(snap)
      Screen.recolour(rgba, @monocro, @nega)
      RGSS.bitmap_set_rgba(snap, rgba)
      @filter.bitmap = snap
      @filter.visible = true
    end

    # nega 1 inverts before monocro, 2 after it.
    def self.recolour(rgba, colour, nega)
      mono = !colour.nil?
      red = mono ? colour.red.to_i : 0
      green = mono ? colour.green.to_i : 0
      blue = mono ? colour.blue.to_i : 0
      i = 0
      n = rgba.bytesize
      while i < n
        r = rgba.getbyte(i)
        g = rgba.getbyte(i + 1)
        b = rgba.getbyte(i + 2)
        if nega == 1
          r = 255 - r
          g = 255 - g
          b = 255 - b
        end
        if mono
          y = (r * 77 + g * 151 + b * 28) >> 8
          r = (y * red) >> 8
          g = (y * green) >> 8
          b = (y * blue) >> 8
        end
        if nega == 2
          r = 255 - r
          g = 255 - g
          b = 255 - b
        end
        rgba.setbyte(i, r)
        rgba.setbyte(i + 1, g)
        rgba.setbyte(i + 2, b)
        i += 4
      end
    end

    # blt: part of the btndef picture straight onto the screen, which is the
    # held one while a print is still to come.
    def blt_picture(spec, v)
      dx, dy, dw, dh, sx, sy, sw, sh = v
      if dw <= 0 || dh <= 0 || sw <= 0 || sh <= 0
        $stderr.puts "[NSCR] blt #{v.join(",")}: only positive sizes are drawn"
        return
      end
      if spec != @blt_spec
        @blt_source.dispose unless @blt_source.nil?
        @blt_source = load_image(spec, "copy", "blt")
        @blt_spec = spec
      end
      return if @blt_source.nil?
      if @holding
        to = @overlay.bitmap
      else
        @blt.bitmap = RGSS::Bitmap.new(@w, @h) if @blt.bitmap.nil?
        @blt.visible = true
        to = @blt.bitmap
      end
      from = RGSS::Rect.new(sx, sy, sw, sh)
      if dw == sw && dh == sh
        to.blt(dx, dy, @blt_source, from)
      else
        to.stretch_blt(RGSS::Rect.new(dx, dy, dw, dh), @blt_source, from)
      end
    end

    def clear_blt
      return unless @blt.visible
      @blt.visible = false
      @blt.bitmap.clear
    end

    # The mask at the screen's size: a smaller one is tiled, a larger one cut.
    # nil, which cross-fades, when there is none.
    def effect_mask(spec)
      if spec.nil?
        $stderr.puts "[NSCR] effect: a mask effect without its mask; cross-fading"
        return nil
      end
      image = load_image(spec, "copy", "effect")
      return image if image.nil? || (image.width == @w && image.height == @h)
      full = RGSS::Bitmap.new(@w, @h)
      rect = RGSS::Rect.new(0, 0, image.width, image.height)
      y = 0
      while y < @h
        x = 0
        while x < @w
          full.blt(x, y, image, rect)
          x += image.width
        end
        y += image.height
      end
      image.dispose
      full
    end

    SHUTTER = 16
    CURTAIN = 24

    # The old picture, held above the new one, gives way over the effect's
    # frames: 2-5 shutters, 6-9 curtains (each from the left, right, top,
    # bottom), 11-14 scrolls, 15 / 18 a hard or soft mask, 16 / 17 a mosaic of
    # the old or the new picture, and the rest a cross-fade.
    def step_effect(done)
      o = @overlay
      case @effect
      when 2, 3, 4, 5
        open_stripes(@effect - 2, SHUTTER) { |_i, _length| SHUTTER * done / @fade_total }
      when 6, 7, 8, 9
        open_stripes(@effect - 6, CURTAIN) do |i, length|
          CURTAIN * 2 * done / @fade_total - CURTAIN * CURTAIN * i / length
        end
      when 11
        o.x = @w * done / @fade_total
        @viewport.ox = @w - o.x
      when 12
        o.x = -(@w * done / @fade_total)
        @viewport.ox = -@w - o.x
      when 13
        o.y = @h * done / @fade_total
        @viewport.oy = @h - o.y
      when 14
        o.y = -(@h * done / @fade_total)
        @viewport.oy = -@h - o.y
      when 15
        dissolve(RGSS.fraction(done, @fade_total), RGSS.brightness(0))
      when 18
        dissolve(RGSS.fraction(done * 2 - @fade_total, @fade_total), RGSS.unit)
      when 16
        mosaic(o.bitmap, 160 >> (5 - 6 * done / (@fade_total + 1)))
      when 17
        mosaic(@mosaic, 160 >> (6 * done / (@fade_total + 1)))
      when MOSAIC_OUT
        mosaic(@mosaic, @mosaic_size * (@mosaic_steps * done / @fade_total) / @mosaic_steps)
      when MOSAIC_IN
        mosaic(@mosaic, @mosaic_size * (@mosaic_steps - @mosaic_steps * done / @fade_total) / @mosaic_steps)
      else
        o.opacity = 255 * @fade_left / @fade_total
      end
    end

    # Clears the old picture's stripes, each as far as the block says for its
    # index and the screen's length. side: 0 left, 1 right, 2 top, 3 bottom.
    def open_stripes(side, size)
      clear = RGSS::Color.new(0, 0, 0, 0)
      length = side < 2 ? @w : @h
      count = (length + size - 1) / size
      count.times do |i|
        open = yield(i, length)
        next if open <= 0
        open = size if open > size
        at = side == 0 || side == 2 ? i * size : length - i * size - open
        if side < 2
          @overlay.bitmap.fill_rect(at, 0, open, @h, clear)
        else
          @overlay.bitmap.fill_rect(0, at, @w, open, clear)
        end
      end
    end

    def dissolve(progress, softness)
      return if @overlay.bitmap._transition_alpha(@mask, progress, softness)
      $stderr.puts "[NSCR] effect: the mask cannot be applied here; cross-fading"
      @effect = 10
    end

    # Blocks of `size` pixels, from the screen's bottom left, each in the
    # colour of its bottom-left pixel.
    def mosaic(from, size)
      return if size == @mosaic_level
      @mosaic_level = size
      return if size < 2
      to = @overlay.bitmap
      bottom = @h - 1
      while bottom >= 0
        x = 0
        while x < @w
          to.fill_rect(x, bottom - size + 1, size, size, from.get_pixel(x, bottom))
          x += size
        end
        bottom -= size
      end
    end

    def set_background(spec)
      clear_standing("a")
      b = @bg.bitmap
      if spec.start_with?("#")
        $stderr.puts "[NSCR-BG] #{spec}"
        b.fill_rect(0, 0, @w, @h, Screen.color(spec))
        return
      end
      image = load_image(spec, "copy", "bg")
      return if image.nil?
      $stderr.puts "[NSCR-BG] #{spec} #{image.width}x#{image.height}"
      b.fill_rect(0, 0, @w, @h, RGSS::Color.new(0, 0, 0, 255))
      b.blt((@w - image.width) / 2, (@h - image.height) / 2, image, RGSS::Rect.new(0, 0, image.width, image.height))
      image.dispose
    end

    def set_standing(pos, spec)
      clear_standing(pos)
      image = load_image(spec, nil, "ld #{pos}")
      return if image.nil?
      sprite = RGSS::Sprite.new(@viewport)
      sprite.bitmap = image
      width = image.width / Screen.split_spec(spec)[1]
      sprite.src_rect = RGSS::Rect.new(0, 0, width, image.height)
      centre = pos == "l" ? @w / 4 : (pos == "c" ? @w / 2 : @w * 3 / 4)
      sprite.x = centre - width / 2
      sprite.y = @underline + 1 - image.height
      sprite.z = pos == "c" ? 12 : (pos == "l" ? 11 : 10)
      @standing[pos] = sprite
      $stderr.puts "[NSCR-LD] #{pos} #{spec} #{width}x#{image.height} at #{sprite.x},#{sprite.y}"
    end

    def set_sprite(no, spec, x, y, alpha, visible)
      clear_sprite(no)
      image = load_image(spec, nil, "lsp #{no}")
      return if image.nil?
      cells = Screen.split_spec(spec)[1]
      sprite = RGSS::Sprite.new(@viewport)
      sprite.bitmap = image
      sprite.src_rect = RGSS::Rect.new(0, 0, image.width / cells, image.height)
      sprite.x = x
      sprite.y = y
      # the engine's own sprites (cselbtn, bar, prnum) stand before the script's
      sprite.z = no >= NScr::Interpreter::OWN_SPRITES ? SPRITE2_Z + 1 : SPRITE_Z - no
      sprite.opacity = alpha
      sprite.visible = visible
      @sprites[no] = [sprite, cells]
      $stderr.puts "[NSCR-LSP] #{no} #{spec} #{image.width / cells}x#{image.height} at #{x},#{y}"
    end

    # v: [spec, x, y, scale x, scale y, angle, alpha, blend, shown] of lsp2.
    def set_sprite2(no, v)
      clear_sprite2(no)
      image = load_image(v[0], nil, "lsp2 #{no}")
      return if image.nil?
      sprite = RGSS::Sprite.new(@viewport)
      sprite.bitmap = image
      width = image.width / Screen.split_spec(v[0])[1]
      sprite.src_rect = RGSS::Rect.new(0, 0, width, image.height)
      sprite.ox = width / 2
      sprite.oy = image.height / 2
      sprite.z = SPRITE2_Z - no
      sprite.blend_type = v[7]
      sprite.visible = v[8]
      @sprites2[no] = sprite
      place_sprite2(sprite, v[1, 6])
      $stderr.puts "[NSCR-LSP2] #{no} #{v[0]} #{width}x#{image.height} at #{v[1]},#{v[2]} " \
                   "scale #{v[3]},#{v[4]} angle #{v[5]}"
    end

    # A negative scale turns the picture over; upside down is half a turn of
    # the mirrored one.
    def place_sprite2(sprite, v)
      sprite.x = v[0]
      sprite.y = v[1]
      sprite.zoom_x = RGSS.fraction(v[2].abs, 100)
      sprite.zoom_y = RGSS.fraction(v[3].abs, 100)
      sprite.mirror = (v[2] < 0) != (v[3] < 0)
      sprite.angle = v[3] < 0 ? v[4] + 180 : v[4]
      sprite.opacity = v[5]
    end

    # -1 clears every one.
    def clear_sprite2(no)
      numbers = no < 0 ? @sprites2.keys : [no]
      numbers.each do |n|
        sprite = @sprites2.delete(n)
        next if sprite.nil?
        image = sprite.bitmap
        sprite.dispose
        image.dispose unless image.nil?
      end
    end

    # -1 clears every sprite.
    def clear_sprite(no)
      numbers = no < 0 ? @sprites.keys : [no]
      numbers.each do |n|
        entry = @sprites.delete(n)
        @layers.delete(n)
        next if entry.nil?
        image = entry[0].bitmap
        entry[0].dispose
        image.dispose unless image.nil?
      end
    end

    def move_sprite(no, x, y, alpha, relative)
      entry = @sprites[no]
      return if entry.nil?
      sprite = entry[0]
      if relative
        sprite.x += x
        sprite.y += y
        sprite.opacity += alpha unless alpha.nil?
      else
        sprite.x = x
        sprite.y = y
        sprite.opacity = alpha unless alpha.nil?
      end
    end

    def show_cell(no, cell)
      entry = @sprites[no]
      return if entry.nil? || cell < 0 || cell >= entry[1]
      rect = entry[0].src_rect
      entry[0].src_rect = RGSS::Rect.new(cell * rect.width, 0, rect.width, rect.height)
    end

    def clear_standing(pos)
      names = pos == "a" ? @standing.keys : [pos]
      names.each do |name|
        sprite = @standing.delete(name)
        next if sprite.nil?
        image = sprite.bitmap
        sprite.dispose
        image.dispose unless image.nil?
      end
    end

    # The real path of an asset, or its name for the archives to answer.
    def asset_path(name)
      NScr.find_file(@dir, name) || name
    end

    # An image by its NScripter spec, `[:tag;]file`: the tag says where the
    # transparency comes from (`a` a mask in the right half, `l`/`r` the top
    # left/right pixel's colour, `c` none, `#rrggbb` that colour). mode
    # overrides it. nil, with a log line, when the file does not load.
    # The picture keeps every cell of a `/n` tag, side by side.
    def load_image(spec, mode, what)
      tag, _cells, file = Screen.split_spec(spec)
      return text_image(tag, spec) if !tag.nil? && tag.start_with?("s")
      return box_image(tag, spec) if !tag.nil? && tag.start_with?("t/")
      return bar_image(tag, file) if !tag.nil? && tag.start_with?("b/")
      return texture_image(file) if file.start_with?("nsd:")
      mode = Screen.trans_mode(tag, @transmode, file) if mode.nil?
      image = file.start_with?(">") ? Screen.filled(file) : RGSS::Bitmap.new(asset_path(file))
      return image if mode == "copy"
      out = Screen.cut_out(image.width, image.height, RGSS.bitmap_rgba(image), mode)
      image.dispose
      out
    rescue RGSS::Bitmap::LoadError, NScr::Error => e
      $stderr.puts "[NSCR] #{what}: #{spec.inspect} failed to load: #{e.message}"
      nil
    end

    # A text sprite, `:s[/w,h,pitch[,bold]];#colour[#colour..]text`: one cell
    # per colour, side by side.
    # `:b/w,h;#rrggbb`, a bar's own spec.
    def bar_image(tag, colour)
      w, h = tag[2, tag.size - 2].split(",").map { |v| v.to_i }
      out = RGSS::Bitmap.new(w, h)
      out.fill_rect(0, 0, w, h, Screen.color(colour))
      out
    end

    # `:t/cols,rows,w,h,dx,dy,bold;#rrggbb..text`, a strsp's own spec: the text
    # wrapped into the box, once for each colour.
    def box_image(tag, spec)
      cols, rows, fw, fh, dx, dy, bold = tag[2, tag.size - 2].split(",").map { |v| v.to_i }
      _tag, cells, text = Screen.split_spec(spec)
      colours = Screen.text_colours(spec)
      cw = cols * (fw + dx)
      ch = rows * (fh + dy)
      raise NScr::Error, "a text box of #{cw}x#{ch}" if cw <= 0 || ch <= 0
      out = RGSS::Bitmap.new(cw * cells, ch + 4)
      font = out.font
      font.size = fh
      font.bold = bold != 0
      cells.times do |i|
        font.color = Screen.color(colours[i])
        tx = 0
        ty = 0
        NScr.utf8_chars(text).each do |c|
          w = c == "\n" ? 0 : NScr.cell_width(c)
          if c == "\n" || tx + w > cols * 2
            tx = 0
            ty += 1
          end
          break if ty >= rows
          next if c == "\n"
          out.draw_text(cw * i + tx * (fw + dx) / 2, ty * (fh + dy), fw * 2, fh + 4, c)
          tx += w
        end
      end
      out
    end

    def text_image(tag, spec)
      _tag, cells, text = Screen.split_spec(spec)
      colours = Screen.text_colours(spec)
      slash = tag.index("/")
      sizes = slash.nil? ? [] : tag[slash + 1, tag.size - slash - 1].split(",").map { |v| v.to_i }
      fw = sizes[0] || @font_h
      fh = sizes[1] || @font_h
      pitch = sizes[2] || 0
      cw = NScr.sjis_width(text) * (fw + pitch) / 2
      cw = 1 if cw < 1
      out = RGSS::Bitmap.new(cw * cells, fh + 4)
      font = out.font
      font.size = fh
      font.bold = sizes[3].nil? ? @bold : sizes[3] != 0
      cells.times do |i|
        font.color = Screen.color(colours[i])
        x = cw * i
        NScr.utf8_chars(text).each do |ch|
          out.draw_text(x, 0, fw * 2, fh + 4, ch)
          x += NScr.cell_width(ch) * (fw + pitch) / 2
        end
      end
      out
    end

    # The picture `>width,height,#rrggbb[#rrggbb..]` names: one column of equal
    # width for each colour.
    def self.filled(file)
      w, h, colours = file[1, file.size - 1].split(",")
      list = (colours || "").split("#").reject { |c| c.empty? }
      w = w.to_i
      h = h.to_i
      raise NScr::Error, "bad fill" if w < 1 || h < 1 || list.empty?
      out = RGSS::Bitmap.new(w, h)
      list.each_with_index do |c, i|
        from = w * i / list.size
        out.fill_rect(from, 0, w * (i + 1) / list.size - from, h, color("##{c}"))
      end
      out
    end

    # The colours a text sprite's body starts with; white when it names none.
    def self.text_colours(spec)
      body = split_tag(spec)[1]
      colours = []
      while body.size >= 7 && body.start_with?("#")
        colours << body[0, 7]
        body = body[7, body.size - 7]
      end
      colours.empty? ? ["#ffffff"] : colours
    end

    # [tag or nil, the rest] of a spec. A text sprite may go straight from
    # its tag to its colours, without the `;`.
    def self.split_tag(spec)
      return [nil, spec] unless spec.start_with?(":")
      semi = spec.index(";")
      hash = spec.start_with?(":s") ? spec.index("#") : nil
      return [spec[1, hash - 1], spec[hash, spec.size - hash]] if !hash.nil? && (semi.nil? || hash < semi)
      return [nil, spec] if semi.nil?
      [spec[1, semi - 1], spec[semi + 1, spec.size - semi - 1]]
    end

    # [tag or nil, cells, file] of `[:tag[/cells,...];]file`. For a text
    # sprite the cells are its colours and the file is its text.
    def self.split_spec(spec)
      tag, file = split_tag(spec)
      return [tag, 1, file] if !tag.nil? && tag.start_with?("b/")
      if !tag.nil? && (tag.start_with?("s") || tag.start_with?("t/"))
        colours = Screen.text_colours(spec)
        named = file.start_with?("#") ? colours.size : 0
        return [tag, colours.size, file[named * 7, file.size - named * 7]]
      end
      cells = 1
      unless tag.nil?
        slash = tag.index("/")
        unless slash.nil?
          cells = tag[slash + 1, tag.size - slash - 1].to_i
          tag = tag[0, slash]
        end
      end
      [tag, cells < 1 ? 1 : cells, file]
    end

    def self.trans_mode(tag, default, file)
      if tag.nil? || tag.empty?
        return file.downcase.end_with?(".png") ? "copy" : default
      end
      return "alpha" if tag.start_with?("a")
      return "leftup" if tag.start_with?("l")
      return "rightup" if tag.start_with?("r")
      return "copy" if tag.start_with?("c")
      tag.start_with?("#") ? tag : "copy"
    end

    # A bitmap of a picture `sw` wide (R, G, B, A bytes in `src`), made
    # transparent the way `mode` says. An alpha picture's right half is the
    # mask of its left half, cells and all.
    def self.cut_out(sw, h, src, mode)
      w = mode == "alpha" ? sw / 2 : sw
      w = 1 if w < 1
      dst = "\0" * (w * h * 4)
      key = nil
      if mode == "leftup"
        key = [src.getbyte(0), src.getbyte(1), src.getbyte(2)]
      elsif mode == "rightup"
        at = (sw - 1) * 4
        key = [src.getbyte(at), src.getbyte(at + 1), src.getbyte(at + 2)]
      elsif mode.start_with?("#")
        c = color(mode)
        key = [c.red.to_i, c.green.to_i, c.blue.to_i]
      end
      y = 0
      while y < h
        s = y * sw * 4
        d = y * w * 4
        x = 0
        while x < w
          r = src.getbyte(s)
          g = src.getbyte(s + 1)
          b = src.getbyte(s + 2)
          a = src.getbyte(s + 3)
          if mode == "alpha"
            a = 255 - src.getbyte(s + w * 4)
          elsif !key.nil? && r == key[0] && g == key[1] && b == key[2]
            a = 0
          end
          dst.setbyte(d, r)
          dst.setbyte(d + 1, g)
          dst.setbyte(d + 2, b)
          dst.setbyte(d + 3, a)
          s += 4
          d += 4
          x += 1
        end
        y += 1
      end
      out = RGSS::Bitmap.new(w, h)
      RGSS.bitmap_set_rgba(out, dst)
      out
    end
  end
end
