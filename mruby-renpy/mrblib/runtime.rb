# The Ren'Py runtime shell: boots a project (mruby-renpy's Renpy::Script
# parser) into its main menu and first dialogue, the same role mruby-rpg2k's
# `class RPG2k` and mruby-rpgu2u's `class RPGU2U` play for their makers.
#
# Ren'Py has no scripting language to host: the game state a script keeps
# (`default`/`define`, `$` lines and `python:` blocks, `if`/`while`, choice
# conditions, `[var]` interpolation) runs through Renpy::Expr's Python
# subset; Python outside it is skipped and logged (Renpy::Python), and the .rpy say / menu / jump subset above runs as a small
# interpreter over the parsed statements. What exists here besides that is
# the display foundation every later piece sits on: the project's screen
# size, a background/say renderer on RGSS::Bitmap/Sprite/Window, and
# confirm-advance input.
class RenpyVN
  # Ren'Py's own default when options.rpy sets no config.screen_width/height.
  DEFAULT_W = 1280
  DEFAULT_H = 720
  # Dialogue window geometry, in screen pixels.
  SAY_H = 200
  LINE_H = 28

  def initialize(_args)
    # Sprites here are placed by their top left corner and scaled about their centre.
    RGSS._ignore_sprite_origin
    @dir = GAME_DIR
    @project = Renpy::Project.new(@dir)
    RGSS.asset_archive = Renpy::ArchivedSounds.new(@project) unless @project.archives.empty?
    @title = @project.title
    @title = File.basename(@dir) if @title.strip.empty?
    w, h = @project.screen_size
    RGSS::Graphics.resize_screen(w, h)
    RGSS.window_title = @title
    RGSS::Font.default_path ||= RGSS.default_font_path
    # Load failures were logged as they happened (Project#load_compiled).
    @project.compiled.each do |e|
      $stderr.puts "[RENPY] #{e}: compiled script loaded"
    end
    @project.rpa_files.each do |e|
      a = @project.archives[e]
      if a.nil?
        $stderr.puts "[RENPY] game/#{e}: archive not readable"
      else
        $stderr.puts "[RENPY] game/#{e}: #{a.entries.size} entries (RPA-#{a.version})"
      end
    end
    @refused = false
    if @project.stmts.empty? &&
       (!@project.rpyc_only.empty? || !@project.rpa_files.empty?)
      $stderr.puts "[RENPY] no script loaded: refusing to run a compiled-only tree"
      @refused = true
    end
    @project.unknowns.each do |name, ln, line|
      $stderr.puts "[RENPY] #{name}:#{ln}: skipped: #{line}"
    end
    @stmts = @project.stmts
    @pc = @project.labels["start"] || 0
    $stderr.puts "[RENPY-SCRIPT] stmts=#{@stmts.size} start=#{@pc}"
    @scene = nil
    if defined?(RENPY_CONTINUE_TEST) && RENPY_CONTINUE_TEST
      continue_saved
    elsif defined?(RENPY_START) && RENPY_START
      begin_start
    else
      $stderr.puts "[RENPY-SCENE] menu"
      build_menu_scene
    end
  end

  def start
    # Raised out of start rather than initialize so the host's SystemExit
    # path ends the run with a status, not a crash report (src/main.cxx
    # pending_exit).
    exit 1 if @refused
    loop do
      main_loop
      break unless @scene
    end
  rescue RGSS::Timeout
  end

  # A window with a contents bitmap to draw into: RGSS::Window.new starts
  # with a 1x1 placeholder, and the content area is inset 16px on each side.
  def self.text_window(x, y, w, h)
    win = RGSS::Window.new(x, y, w, h)
    win.contents = RGSS::Bitmap.new(w - 32, h - 32)
    win
  end

  # One frame: the scene acts on the previous frame's input state, then
  # Graphics flips the screen -- the RPG2k/RPGXP/Wolf/U2U shape, so the web
  # build's per-frame callback drives this the same way it drives every other
  # maker.
  def main_loop
    Pointer.poll
    @scene.update if @scene
    Renpy::PyLib.title_tick
    RGSS::Input.update
    RGSS::Graphics.update
  end

  private

  # Deferred scene transitions use core-mruby lambdas (Kernel#lambda is in
  # mruby core; Kernel#method lives in the mruby-method gem this build does
  # not carry, and Kernel#proc is not core either).
  def build_menu_scene
    Renpy::Saves.adopt(@project.dir)
    # The game's own main_menu screen when screen.rb can draw it.
    @scene = RenpyVN.game_main_menu(@project, lambda { |label| begin_start(label) }, lambda { |slot| load_slot(slot) },
                                    lambda { |what, menu| begin_replay(what, menu) })
    play_title_music
    return unless @scene.nil?
    @scene = MenuScene.new(@project, lambda { |_label| begin_start },
                           lambda { continue_saved },
                           lambda { |slot| load_slot(slot) })
  end

  # label: where Start("label") begins, nil for `start`.
  def begin_start(label = nil)
    pc = label.nil? ? @pc : @project.labels[label]
    if pc.nil?
      $stderr.puts "[RENPY-SCENE] Start: no label #{label.inspect}; starting at start"
      pc = @pc
    end
    $stderr.puts "[RENPY-SCENE] start#{label.nil? ? '' : " #{label}"}"
    leave_title
    @scene = PlayScene.new(@project, @stmts, pc, lambda { back_to_menu })
  end

  # Replay(label): the label alone, then the menu it was picked in.
  def begin_replay(what, menu)
    pc = @project.labels[what[0]]
    return $stderr.puts("[RENPY-REPLAY] no label #{what[0].inspect}") if pc.nil?
    leave_title
    @scene = PlayScene.new(@project, @stmts, pc,
                           lambda do
                             back_to_menu
                             @scene.open_menu(menu) if @scene.is_a?(ScreenMenuScene) && !menu.nil?
                           end, nil, what)
  end

  # Continue: resume the autosave, the last line read. No save yet means
  # the entry does nothing, like the real engine's disabled Continue button.
  def continue_saved
    load_slot(Renpy::AUTO_SLOT, "CONTINUE")
  end

  # Resume one slot (Continue, or a pick from the title Load picker).
  def load_slot(slot, tag = "LOAD")
    state = Renpy.parse_save(@project.dir, slot)
    if state.nil?
      $stderr.puts "[RENPY-#{tag}] no save in slot #{slot}"
      return
    end
    $stderr.puts "[RENPY-#{tag}] slot=#{slot} pc=#{state['pc']}"
    leave_title
    @scene = PlayScene.new(@project, @stmts, state["pc"].to_i,
                           lambda { back_to_menu }, state)
  end

  # The built-in title's window goes with it; a game's own main_menu screen
  # disposes its view itself.
  def leave_title
    @scene.dispose if @scene.is_a?(MenuScene)
    Renpy::PyLib.leave_title
  end

  def back_to_menu
    $stderr.puts "[RENPY-SCENE] menu"
    build_menu_scene
  end

  # A save-slot list over the current screen: up/down pick a row, confirm
  # returns its slot, cancel returns :cancel, anything else nil. Rows are
  # Renpy.slot_label; `slots` limits which slots are offered.
  class SlotPicker
    # extras: {symbol => label} rows after the slots, returned as the symbol.
    def initialize(project, slots, title, extras = {})
      @project = project
      @extras = extras
      @slots = slots + extras.keys
      @index = 0
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      ww = w - 160
      wh = (slots.size + 1) * 28 + 32
      @window = RenpyVN.text_window(80, (h - wh) / 2, ww, wh)
      @window.z = 200
      @title = title
      refresh
      $stderr.puts "[RENPY-SLOTS] #{title}: #{slots.size} slots"
    end

    def update
      if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @index = (@index - 1) % @slots.size
        refresh
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @index = (@index + 1) % @slots.size
        refresh
      elsif RGSS::Input.trigger?(RGSS::Input::C) || pointer_pick
        return @slots[@index]
      elsif RGSS::Input.trigger?(RGSS::Input::B)
        return :cancel
      end
      nil
    end

    def dispose
      @window.dispose
    end

    private

    def refresh
      c = @window.contents
      c.clear
      c.draw_text(8, 4, c.width - 16, 28, @title)
      @slots.each_with_index do |slot, i|
        mark = i == @index ? "> " : "  "
        c.draw_text(8, 32 + i * 28, c.width - 16, 28, mark + (@extras[slot] || Renpy.slot_label(@project, slot)))
      end
      @window.cursor_rect = RGSS::Rect.new(0, 28 + @index * 28, c.width, 28)
    end
  end

  # The title menu: Start / Continue / Load / Preferences / Quit as plain
  # text rows over the window size the project asked for. Start runs `start`
  # when present, else the first statement; Continue resumes the autosave;
  # Load picks any slot; Preferences opens PrefsMenu; Quit ends the run.
  class MenuScene
    ENTRIES = ["Start", "Continue", "Load", "Preferences", "Quit"].freeze

    def initialize(project, on_start, on_continue, on_load)
      @project = project
      @on_start = on_start
      @on_continue = on_continue
      @on_load = on_load
      @picker = nil
      @index = 0
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      @viewport = RGSS::Viewport.new(0, 0, w, h)
      @window = RenpyVN.text_window(w / 2 - 160, h / 2 - 90, 320, 180)
      refresh
    end

    def update
      if @picker
        update_picker
      elsif @prefs
        @prefs = nil unless @prefs.update.nil?
      elsif RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @index = (@index - 1) % ENTRIES.size
        refresh
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @index = (@index + 1) % ENTRIES.size
        refresh
      elsif RGSS::Input.trigger?(RGSS::Input::C)
        case ENTRIES[@index]
        when "Start"
          @on_start.call(nil)
        when "Continue"
          @on_continue.call
        when "Load"
          @picker = SlotPicker.new(@project, (1..Renpy::SAVE_SLOTS).to_a, "Load")
        when "Preferences"
          open_preferences
        when "Quit"
          exit
        end
      end
      @viewport.update unless @gone
    end

    def dispose
      @gone = true
      @window.dispose
      @viewport.dispose
    end

    private

    # An empty slot stays open (nothing to load), like a disabled button.
    def update_picker
      r = @picker.update
      return if r.nil?
      if r == :cancel
        @picker.dispose
        @picker = nil
      elsif Renpy.parse_save(@project.dir, r)
        @picker.dispose
        @picker = nil
        @on_load.call(r)
      end
    end

    def refresh
      c = @window.contents
      c.clear
      ENTRIES.each_with_index do |e, i|
        mark = i == @index ? "> " : "  "
        c.draw_text(8, 8 + i * 28, c.width - 16, 28, mark + e)
      end
      @window.cursor_rect = RGSS::Rect.new(0, @index * 28, c.width, 28)
    end
  end

  # Runs the parsed statements: say shows a dialogue window advanced by
  # confirm; menu: collects its :choice rows and dispatches on confirm;
  # jump/call/return move the pc; scene/show/hide swap the background or log
  # the sprite op; everything else logs and continues.
  class PlayScene
    SAY_H = 200
    # One wrapped text row, in pixels.
    ROW_H = 28
    # Confirm-tap cadence for the headless choice probe (--renpy_choice_test):
    # a press, HELD frames later a release, like RPGXP::ScriptHost's
    # CONFIRM_HOLD. Taps repeat back-to-back so the probe advances as fast as
    # the engine will go rather than idling out its timeout budget.
    PROBE_TAP_HOLD = 4
    # Statements one step may run without reaching a say or menu: a
    # `while` whose body never waits would otherwise hang the frame.
    STEP_BUDGET = 100_000
    # A transition's old-screen still sits above every window and sprite.
    TRANSITION_Z = 10_000

    # ROW_H under the player's font size and line spacing preferences.
    def row_h
      Renpy.scaled_row(@store, ROW_H)
    end
    # replay: the [label, scope] of a Replay().
    def initialize(project, stmts, pc, on_quit, state = nil, replay = nil)
      @project = project
      Renpy::PyLib.bind_scene(project, lambda { |text, scope| python_hook(text, scope) })
      bind_painter
      @stmts = stmts
      @pc = pc
      @owner = owners(stmts)
      @call_stack = []
      # Per call frame, the label parameters it bound: name => [had, old
      # value], put back at its return (Ren'Py's dynamic scoping).
      @call_scopes = []
      # [positional, keyword] arguments a call hands its label.
      @call_args = nil
      @on_quit = on_quit
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      @viewport = RGSS::Viewport.new(0, 0, w, h)
      @bg = RGSS::Sprite.new(@viewport)
      @shown = {}
      @shown_rel = {}
      # Tag -> TRANSFORMS name or Project#transforms key; kept across
      # re-shows without `at`, dropped by hide/scene, as Ren'Py does.
      @shown_at = {}
      @shown_from = {}
      @shown_kept = {}
      # Tag -> the Renpy::ATL playing on its sprite, stepped every frame.
      @atl = {}
      @bg_rel = nil
      @say = RenpyVN.text_window(40, h - SAY_H, w - 80, SAY_H)
      @say.visible = false
      # A say too tall for the window grown to half the screen: its pages,
      # the one shown, and the speaker; nil when the line fits one page.
      @say_pages = nil
      @say_page = 0
      @say_ch = nil
      # NVL mode (renpy.org/doc/html/nvl_mode.html): full-screen accumulated
      # text instead of the bottom box, toggled by `nvl show`/`nvl hide` and
      # emptied by `nvl clear`. Drawn lazily, only once a line is added.
      @nvl = RenpyVN.text_window(0, 0, w, h)
      @nvl.visible = false
      @nvl_lines = []
      @nvl_on = false
      # The `centered` speaker: text mid-screen, no window.
      @center = RGSS::Sprite.new(@viewport)
      @center.bitmap = RGSS::Bitmap.new(w, h)
      @center.z = 150
      @center.visible = false
      @speakers = {}
      # Side image beside the say window (Character image=); nil until used.
      @side = nil
      @side_name = nil
      # Side images that failed to load, so the failure logs once.
      @side_bad = {}
      @last_say = nil
      @choices_win = nil
      @choice_rows = []
      @choice_index = 0
      @menu_end = nil
      @waiting = false
      # A say cut at {w}/{p} (Renpy.text_stages): the stages, the one shown,
      # the runs shown so far, and frames left on a timed wait (nil: none).
      @say_stages = nil
      @say_stage = 0
      @say_shown = []
      @say_wait = nil
      @say_cap = 1
      # A `pause` in progress; @pause_left nil waits for confirm only.
      @pausing = false
      @pause_left = nil
      @pause_total = 0
      # `window show` keeps the empty say window up between lines.
      @window_mode = "auto"
      @unknown_tags = {}
      @probe = defined?(RENPY_CHOICE_TEST) && RENPY_CHOICE_TEST
      @probe_frames = 0
      @probe_t0 = 0
      @probe_phase = :advancing
      @picked = nil
      @reported = false
      @picker = nil
      # The screen before this interaction's visual changes, held for the
      # `with` that blends it away; @trans is the blend in flight.
      @trans_old = nil
      # Sprite positions at snap_old, for a move transition (transition.rb).
      @trans_pos = nil
      @trans = nil
      # The modal `call screen` view (screen.rb) and `show screen`s by name.
      @screen_call = nil
      @screens_shown = {}
      # A Gallery's images over the game (GalleryShow).
      @gallery = nil
      init_controls
      init_store
      init_language
      apply_say_screen
      restore_state(state) unless state.nil?
      init_replay(replay)
      # A load counts as a rollback: what it comes back to does not autosave.
      @rolling_back = !state.nil?
      advance
      @rolling_back = false
    end

    def update
      unplace_layers
      @atl.each do |tag, player|
        apply_atl(@shown[tag], player.advance(Renpy::ATL::FRAME)) unless player.done?
      end
      tick_kids unless @atl_kids.nil? || @atl_kids.empty?
      # A window copies its contents when it is updated, not when they are drawn on.
      [@say, @nvl, @history_win, @text_input.nil? ? nil : @text_input[2], @choices_win].each do |win|
        win.update if win.is_a?(RGSS::Window)
      end
      tick_movies unless @movies.nil? || @movies.empty?
      tick_shaders
      tick_nests
      tick_cutscene unless @cutscene.nil?
      tick_hiding unless @hiding.nil? || @hiding.empty?
      tick_widgets unless @widgets.nil? || @widgets.empty?
      tick_reveal if revealing?
      sync_ctc
      tick_audio
      tick_screens unless @screens_shown.empty?
      tick_screen_transforms
      probe_drive if @probe
      if @trans
        update_transition
      elsif @confirm
        update_confirm
      elsif @gallery
        update_gallery
      elsif @picker
        update_save_picker
      elsif @text_input
        update_text_input
      elsif @screen_call
        update_screen_call
      elsif widget_events
        # A shown displayable object took the input (displayable.rb).
      elsif type_into_screens
        # Typing went to a shown screen's input (screen.rb).
      elsif scroll_or_adjust_screens
        # A shown viewport or bar took the input (screen.rb).
      elsif overlay_pick
        # A quick menu button ran (style.rb).
      elsif update_controls
        # Rollback, history, skip or auto-forward took the frame (controls.rb).
      elsif @choices_win
        update_choices
      elsif @pausing
        update_pause
      elsif @waiting
        due = false
        # A {w=N} timer starts once its text is typed out.
        unless @say_wait.nil? || revealing?
          @say_wait -= 1
          due = @say_wait <= 0
        end
        if RGSS::Input.trigger?(RGSS::Input::B)
          # Cancel at a line opens the game's save screen, else the picker
          # over the manual slots; the autosave is not offered, it is
          # rewritten at the next say.
          return open_preferences("save") if Renpy.menu_screen?("save")
          @picker = SlotPicker.new(@project, (Renpy::AUTO_SLOT + 1..Renpy::SAVE_SLOTS).to_a, "Save",
                                   { prefs: "Preferences" })
        elsif RGSS::Input.trigger?(RGSS::Input::C) || Pointer.click?
          confirm_say
        elsif due
          next_stage
        end
      end
      sync_overlays
      place_layers
      @viewport.update
    end

    private

    # The next page of a paged line, else its next {w}/{p} stage, else the
    # next statement.
    def confirm_say
      # While typing, a confirm shows the rest of the stage (Ren'Py's click).
      return if finish_reveal
      if !@say_pages.nil? && @say_page + 1 < @say_pages.size
        @say_page += 1
        begin_reveal(@say_pages[@say_page])
      else
        next_stage
      end
    end

    def next_stage
      if !@say_stages.nil? && @say_stage + 1 < @say_stages.size
        @say_stage += 1
        reveal_stage
      else
        finish_say
      end
    end

    def advance
      clear_brief_layers
      drop_transient
      step until @waiting || @pausing || @choices_win || @trans || @text_input || @confirm || done?
      widgets_interact
      start_queued_transition
    end

    # Dismisses the line and runs on; keep leaves it up ({nw}: the next
    # line or menu replaces it, as in Ren'Py).
    def finish_say(keep = false)
      @waiting = false
      @reveal_page = nil
      @say_stages = nil
      @say_wait = nil
      unless keep
        @center.visible = false
        @side.visible = false unless @side.nil?
        if @window_mode == "show"
          show_empty_window
        else
          @say.visible = false
        end
      end
      end_say_attrs
      advance
    end

    def show_empty_window
      unless Renpy.empty_window?(@store)
        $stderr.puts "[RENPY-WINDOW] no empty window (show empty window preference off)" if @say.visible
        @say.visible = false
        return
      end
      resize_say(@say_h)
      if @say_geo.nil?
        @say.contents.clear
      else
        draw_say_geo(@say.contents, nil, nil)
      end
      @say.visible = true
    end

    # `pause` / renpy.pause: arg is the delay source ("" for none). Returns
    # whether a pause started; a zero delay does not stop the script. A
    # hard pause ignores confirm; with no delay it could never end, so
    # confirm still does.
    def run_pause(arg, label, hard = false, scope = @store)
      frames = pause_frames(arg, scope)
      if !frames.nil? && frames <= 0
        $stderr.puts "[RENPY-PAUSE] #{label} (instant)"
        return false
      end
      @pausing = true
      @pause_left = frames
      @pause_total = frames || 0
      @pause_hard = hard && !frames.nil?
      $stderr.puts "[RENPY-PAUSE] hard pause with no delay; confirm ends it" if hard && frames.nil?
      $stderr.puts "[RENPY-PAUSE] #{label}#{frames.nil? ? ' until confirm' : " #{frames} frames"}#{@pause_hard ? ' (hard)' : ''}"
      true
    end

    # Delay seconds as frames; nil (confirm only) for no delay or a value
    # that is not a number, which is logged.
    def pause_frames(arg, scope = @store)
      src = arg.to_s.strip
      return nil if src.empty? || src == "None"
      f = Renpy.transition_frames(src)
      return f unless f.nil?
      v = Renpy::Expr.value(src, scope)
      return (v.to_f * Renpy::TRANSITION_FPS).round.to_i if v.is_a?(Numeric)
      $stderr.puts "[RENPY-PAUSE] delay #{src} is #{Renpy::Expr.repr(v)}, not a number; waiting for confirm"
      nil
    end

    # Confirm ends any pause early, as Ren'Py's click does.
    def update_pause
      if !@pause_hard && (RGSS::Input.trigger?(RGSS::Input::C) || Pointer.click?)
        $stderr.puts "[RENPY-PAUSE] confirmed#{@pause_left.nil? ? '' : " at #{@pause_total - @pause_left}/#{@pause_total}"}"
        @py_result = true
      elsif @pause_left.nil?
        return
      else
        @pause_left -= 1
        return if @pause_left > 0
        $stderr.puts "[RENPY-PAUSE] done at #{@pause_total}/#{@pause_total}"
        @py_result = false
      end
      @pausing = false
      advance
    end

    # renpy.pause(delay=None, ...): the delay as source text.
    def renpy_pause_arg(args)
      Renpy.split_args(args).each_with_index do |a, i|
        return a.sub(/\Adelay\s*=\s*/, "") if a.match?(/\Adelay\s*=/)
        return a if i == 0 && !a.match?(/\A\w+\s*=[^=]/)
      end
      ""
    end

    def renpy_pause_hard?(args)
      Renpy.split_args(args).any? { |a| a.match?(/\Ahard\s*=\s*True\z/) }
    end

    def update_save_picker
      r = @picker.update
      return if r.nil?
      save_shown(r) unless r == :cancel || r == :prefs
      @picker.dispose
      @picker = nil
      open_preferences if r == :prefs
    end

    # Headless choice probe: tap C through dialogue, and on the first menu
    # press DOWN once (second entry) then confirm, reporting which branch ran
    # as [RENPY-CHOICE-PLAY]. State machine over scheduled press/release
    # pairs; a push on frame N surfaces as a trigger on frame N+1 (drained by
    # Graphics.update), so each phase reads the effect of the last.
    def probe_drive
      return if @probe_phase == :done
      @probe_frames += 1
      f = @probe_frames - @probe_t0
      case @probe_phase
      when :advancing
        if f == 1
          RGSS::Input._push(RGSS::Input::C, true)
        elsif f == 1 + PROBE_TAP_HOLD
          RGSS::Input._push(RGSS::Input::C, false)
          @probe_t0 = @probe_frames
        end
        # A caption still typing takes the taps first (update_choices).
        if @choices_win && !revealing?
          # The tap in flight may still be holding C; release it so the
          # confirm below starts from a released key (a press while held
          # is no edge and would never trigger).
          RGSS::Input._push(RGSS::Input::C, false)
          @probe_phase = :down
          @probe_t0 = @probe_frames
        end
      when :down
        if f == 1
          RGSS::Input._push(RGSS::Input::DOWN, true)
        elsif f == 1 + PROBE_TAP_HOLD
          RGSS::Input._push(RGSS::Input::DOWN, false)
          @probe_phase = :confirm
          @probe_t0 = @probe_frames
        end
      when :confirm
        if f == 1
          @picked = @choice_rows[@choice_index][0]
          RGSS::Input._push(RGSS::Input::C, true)
        elsif f == 1 + PROBE_TAP_HOLD
          RGSS::Input._push(RGSS::Input::C, false)
          @probe_phase = :wait_dialogue
        end
      end
    end

    def done?
      @pc.nil? || @pc >= @stmts.size
    end

    # The speaker for a say's who: what a store variable of that name holds
    # (held_speaker), else the define or built-in (define_speaker).
    def speaker_of(who)
      return expr_speaker(who) if Renpy.expr_who?(who)
      held = held_speaker(who)
      held.nil? ? define_speaker(who) : held
    end

    # The Renpy.speaker for a say's who, resolved once per who and logged.
    def define_speaker(who)
      return @speakers[who] if @speakers.key?(who)
      ch = Renpy.speaker(@project.defines, who)
      unless who.nil?
        $stderr.puts "[RENPY-SPEAKER] #{who} -> #{ch[:name].inspect} kind=#{ch[:kind]}#{ch[:color].nil? ? '' : ' color=' + ch[:color]}"
      end
      @speakers[who] = ch
    end

    # A say's who is a Python expression in Ren'Py: a store variable holding
    # a Character (other than the define of that name) or a str speaks as
    # that value. nil when the name holds neither.
    def held_speaker(who)
      return nil if who.nil? || !@store.key?(who)
      v = @store[who]
      return expr_speaker(who) if v.nil?
      if v.is_a?(Renpy::PyRef) && v.character?
        return nil if v.args.nil? && v.src == who
        ch = character_speaker(v)
      elsif v.is_a?(String)
        ch = { name: v, kind: "adv" }
      else
        return nil
      end
      @held_logged = {} if @held_logged.nil?
      unless @held_logged[who] == ch
        @held_logged[who] = ch
        $stderr.puts "[RENPY-SPEAKER] #{who} holds #{Renpy::Expr.repr(v)} -> #{ch[:name].inspect} kind=#{ch[:kind]}"
      end
      ch
    end

    # The speaker of a Character value: a define's own, or the one an
    # ad-hoc Character's arguments make.
    def character_speaker(ref)
      ref.args.nil? || ref.spec.nil? ? define_speaker(ref.src) : ref.spec
    end

    # The name a line shows: see Renpy::PyRef.live_name.
    def live_speaker(ch)
      name = ch[:name]
      return ch unless name.is_a?(String)
      return ch.merge(name: Renpy::PyRef.live_name(name, ch[:dynamic], @store)) if ch[:dynamic] || name.include?("[")
      shown = Renpy.translate_string(name)
      shown == name ? ch : ch.merge(name: shown)
    end

    # `extend` re-shows the previous line with the new text appended, by
    # the previous speaker (renpy.org/doc/html/dialogue.html).
    def extend_say(text)
      if @last_say.nil?
        # Only reachable by loading a save taken at the extend line itself.
        $stderr.puts "[RENPY] extend with no previous line; shown as narration"
        show_say(speaker_of(nil), text)
      else
        # Ren'Py's own extend: {fast} shows the earlier part without
        # replaying its waits.
        show_say(@last_say[0], @last_say[1] + text, true, @last_say[1] + "{fast}" + text)
      end
    end

    # An NVL-kind speaker (or any line while `nvl show` is on) goes to the
    # NVL page; an ADV speaker hides the page, which keeps its lines until
    # `nvl clear`, as in Ren'Py.
    def show_say(ch, raw, extending = false, staged = nil)
      ch = live_speaker(ch)
      record_interaction(ch, raw, extending)
      @last_say = [ch, raw]
      text = "#{ch[:what_prefix]}#{raw}#{ch[:what_suffix]}"
      who = ch[:name]
      line = who.nil? || who.empty? ? text : who + ": " + text
      @say_pages = nil
      @say_stages = nil
      @say_wait = nil
      @reveal_page = nil
      @side.visible = false unless @side.nil?
      voice_for_line(ch)
      mode = ch[:kind] == "centered" ? :center : (@nvl_on || ch[:kind] == "nvl" ? :nvl : :say)
      mode_transition(mode)
      @reveal_mode = mode
      @say_ch = ch
      @say_stage = 0
      @say_shown = []
      src = staged.nil? ? text : "#{ch[:what_prefix]}#{staged}#{ch[:what_suffix]}"
      @say_stages = Renpy.text_stages(text_segs(src))
      all = []
      @say_stages.each { |st| all.concat(st[0]) }
      if mode == :center
        @say.visible = false
        b = @center.bitmap
        @center_total = wrap_runs(b, b.width - 16, all).size
      elsif mode == :nvl
        # A {nw} line may have left the say window up.
        @say.visible = false
        @nvl_lines.pop if extending && !@nvl_lines.empty?
        # The line's typed runs so far (reveal_stage fills them).
        @nvl_lines.push([who, ch[:color], text, @say_shown])
      else
        @nvl.visible = false
        @say.visible = true
        draw_side(ch)
        rows = wrap_runs(@say.contents, say_wrap_w, all, say_what_color(ch))
        $stderr.puts "[RENPY-WRAP] #{rows.size} rows" if rows.size > 1
        $stderr.puts "[RENPY-TEXT] font size #{Renpy.font_scale(@store)}: rows #{row_h} px" unless row_h == ROW_H
        if @say_geo.nil?
          # The window grows upward to fit the whole text, up to half the
          # screen; past that the line pages, one confirm a page.
          rh = row_h
          top = who.nil? || who.empty? ? 8 : rh + 10
          @say_cap = (RGSS::Graphics.height / 2 - 32 - top - 8) / rh
          @say_cap = 1 if @say_cap < 1
          pages = Renpy.paginate(rows, @say_cap)
          resize_say([@say_h, 32 + top + pages[0].size * rh + 8].max)
        else
          # The say screen's text area is fixed; a longer line pages.
          @say_cap = @say_geo[:text_h] / row_h
          @say_cap = 1 if @say_cap < 1
        end
      end
      reveal_stage
      $stderr.puts "[RENPY-DIALOGUE] #{line}"
      if @probe && @picked && !@reported
        $stderr.puts "[RENPY-CHOICE-PLAY] picked=#{@picked.inspect} dialogue=#{line.inspect}"
        @reported = true
        @probe_phase = :done
      end
      # {nw} on a one-stage line: the script runs on with the line shown
      # (once typed out; see reveal_done).
      @waiting = @say_stages.nil? || @say_stages.size > 1 || @say_stages[0][1] != :nowait || revealing?
      @say_stages = nil unless @waiting
      return unless @replay.nil?
      save_state
      count_autosave
    end

    # Draws the line up to the current stage. A later stage of a say shows
    # the last page, where its text landed; NVL and centered text do not
    # page.
    def reveal_stage
      runs, wait = @say_stages[@say_stage]
      @say_shown.concat(type_runs(runs))
      if @reveal_mode == :nvl
        page = nvl_layout(@nvl.contents, @nvl_lines.last, false)[1]
        $stderr.puts "[RENPY-NVL] stage #{@say_stage + 1}/#{@say_stages.size}" if @say_stages.size > 1
      elsif @reveal_mode == :center
        page = wrap_runs(@center.bitmap, @center.bitmap.width - 16, @say_shown)
      else
        rows = wrap_runs(@say.contents, say_wrap_w, @say_shown, say_what_color(@say_ch))
        pages = Renpy.paginate(rows, @say_cap)
        @say_pages = pages.size > 1 ? pages : nil
        @say_page = @say_stage == 0 ? 0 : pages.size - 1
        page = pages[@say_page]
      end
      @say_wait = nil
      if wait.is_a?(Array)
        @say_wait = wait[1]
        $stderr.puts "[RENPY-TEXT] #{wait[0]}#{wait[1].nil? ? '' : " #{wait[1]} frames"}"
      elsif wait == :nowait
        $stderr.puts "[RENPY-TEXT] nowait"
      end
      # Last: a {nw} stage shown at once runs the script on from here.
      begin_reveal(page)
    end

    # config.adv_nvl_transition / nvl_adv_transition when a line moves
    # between the say window and the NVL page, run once the line shows.
    def mode_transition(mode)
      prev = @last_mode
      @last_mode = mode
      return if prev.nil? || prev == mode || mode == :center || prev == :center
      key = mode == :nvl ? "config.adv_nvl_transition" : "config.nvl_adv_transition"
      src = @project.defines[key]
      return if src.nil? || !blend?(src)
      snap_old if @trans_old.nil?
      @trans_next = src
      $stderr.puts "[RENPY-NVL] #{key} #{src}"
    end

    # Bottom-anchored, so a taller window grows upward; contents are
    # re-made only when the height changes.
    def resize_say(wh)
      return if @say.height == wh
      old = @say.contents
      @say.y = @say_bottom - wh
      @say.height = wh
      @say.contents = RGSS::Bitmap.new(@say.width - 32, wh - 32)
      old.dispose
    end

    # log: false for the typewriter's redraws of a page already logged.
    def draw_say_page(page, log = true)
      c = @say.contents
      if @say_geo.nil?
        c.clear
        y = 8
        who = @say_ch[:name]
        unless who.nil? || who.empty?
          c.font.color = @say_ch[:color].nil? ? RGSS::Color.new(255, 255, 255, 255) : parse_color(@say_ch[:color])
          c.font.size = (RGSS::Font.default_size * Renpy.font_scale(@store)).round
          c.draw_text(8, y, c.width - 16, row_h, who)
          y += row_h + 2
        end
        draw_rows(c, 8, y, c.width - 16, page, @say_ch[:what_color])
      else
        draw_say_geo(c, page, @say_ch)
      end
      $stderr.puts "[RENPY-OVERFLOW] page #{@say_page + 1}/#{@say_pages.size}" unless @say_pages.nil? || !log
    end

    # Renpy.expand_text, logging each unknown tag name once a scene.
    def text_segs(text)
      segs = Renpy.expand_text(text)
      segs.each do |seg|
        next unless seg[0] == :unknown && !@unknown_tags.key?(seg[1])
        @unknown_tags[seg[1]] = true
        $stderr.puts "[RENPY-TEXT] unknown tag {#{seg[1]}} not drawn"
      end
      segs
    end

    # Text with its Ren'Py tags applied, wrapped to w into rows of styled
    # runs. Only the say window paces flow markers (reveal_stage); here they
    # are logged beats when log_markers.
    def layout_tagged(c, w, text, log_markers, base_color = nil)
      runs = []
      text_segs(text).each do |seg|
        if seg[1].is_a?(Hash)
          runs.push(seg)
        elsif log_markers && seg[0] != :unknown
          $stderr.puts "[RENPY-TEXT] #{seg[0]}"
        end
      end
      wrap_runs(c, w, runs, base_color)
    end

    # Styled runs wrapped to w (Renpy.wrap_segments) with c's font metrics.
    def wrap_runs(c, w, runs, base_color = nil)
      font = c.font
      measure = lambda do |str, st|
        apply_style(font, st, base_color)
        run_width(c, str, st)
      end
      # Rows are one row_h each, so a vspace is whole blank rows.
      runs = runs.map { |r| r[1][:vspace].nil? ? r : ["\n" * (1 + (r[1][:vspace].to_f / row_h).round), r[1]] }
      rows = Renpy.wrap_segments(runs, w, measure)
      rows
    end

    # Draws wrapped rows one row_h under the other; untagged runs use
    # base_color (a character's what_color). Rows are a fixed row_h, so a
    # {size} run taller than that overlaps its neighbours and pages count
    # rows, not pixels.
    # align 1/2 centres / right-aligns each row in w.
    def draw_rows(c, x, y, w, rows, base_color = nil, align = 0)
      font = c.font
      rh = row_h
      rows.each_with_index do |row, i|
        cx = x
        if align != 0
          rw = 0
          row.each do |run|
            apply_style(font, run[1], base_color)
            rw += run_width(c, run[0], run[1])
          end
          cx += align == 1 ? (w - rw) / 2 : w - rw
        end
        row.each do |run|
          str, st = run
          apply_style(font, st, base_color)
          ry = y + i * rh
          c.draw_text(cx, ry, w, rh, str) if st[:space].nil?
          tw = run_width(c, str, st)
          c.fill_rect(cx, ry + rh - 4, tw, 1, font.color) if st[:underline]
          c.fill_rect(cx, ry + rh / 2, tw, 1, font.color) if st[:strike]
          cx += tw
        end
      end
    end

    # A {space=N} run is N pixels a character (merged runs repeat it).
    def run_width(c, str, st)
      st[:space].nil? ? c.text_size(str).width : st[:space] * str.size
    end

    # Every attribute is set on each call: the font object is shared across
    # runs, so leaving one unset would leak the last run's color/size/bold.
    def apply_style(font, st, base_color = nil)
      color = st[:color] || base_color
      color = nil if Renpy.high_contrast?(@store)
      font.color = color.nil? ? RGSS::Color.new(255, 255, 255, 255) : parse_color(color)
      base = @text_size || RGSS::Font.default_size
      size = st[:size].nil? ? base : parse_size(st[:size], base)
      font.size = (size * Renpy.font_scale(@store)).round
      font.embolden = st[:bold] ? true : false
      font.italic = st[:italic] ? true : false
      text_face(font, st)
    end

    # Wrapped rows centred on the screen as plain text (styles dropped);
    # placed by the whole line's row count so typing does not shift them.
    def draw_centered(rows)
      b = @center.bitmap
      b.clear
      apply_style(b.font, {})
      rh = row_h
      y = (b.height - @center_total * rh) / 2
      rows.each_with_index do |row, i|
        b.draw_text(0, y + i * rh, b.width, rh, row.map { |run| run[0] }.join, 1)
      end
      @center.visible = true
    end

    # "#rgb", "#rgba", "#rrggbb" or "#rrggbbaa" -> RGSS::Color; anything
    # else is white.
    def parse_color(arg)
      hex = arg.to_s.sub(/\A#/, "")
      if hex.size == 3 || hex.size == 4
        hex = (0...hex.size).map { |i| hex[i] + hex[i] }.join
      end
      if (hex.size == 6 || hex.size == 8) && hex.match?(/\A[0-9a-fA-F]+\z/)
        a = hex.size == 8 ? hex[6, 2].to_i(16) : 255
        RGSS::Color.new(hex[0, 2].to_i(16), hex[2, 2].to_i(16), hex[4, 2].to_i(16), a)
      else
        RGSS::Color.new(255, 255, 255, 255)
      end
    end

    # "12" absolute, "+4"/"-2" relative to the current size.
    def parse_size(arg, current)
      s = arg.to_s.strip
      return current unless s.match?(/\A[+-]?\d+\z/)
      base = s.start_with?("+", "-") ? current : 0
      n = base + s.to_i
      n > 0 ? n : current
    end

    # One save slot (see Renpy::AUTO_SLOT): pc, call stack, background and
    # shown tags with their files, as key=value lines (no JSON dependency),
    # `call`/`shown` repeating.
    SAVE_DIR = "save"

    # Saves at the line or menu on screen, so loading shows it again: step
    # has already moved @pc past it, and the last rollback record holds it.
    # at: another statement's "pc" and "vars" to save instead.
    def save_shown(slot, extra = nil, at = nil)
      pc = @pc
      store = @store
      from = at || @rollback.last
      @pc = from["pc"] unless from.nil?
      @store = store.select { |name, _| @constants[name] || Renpy.unrolled?(name) }.merge(at["vars"].to_h) unless at.nil?
      save_state(slot, extra)
    ensure
      @pc = pc
      @store = store
    end

    def save_state(slot = Renpy::AUTO_SLOT, extra = nil)
      Dir.mkdir("#{@project.dir}/#{SAVE_DIR}") unless File.directory?("#{@project.dir}/#{SAVE_DIR}")
      # `define`d names are rebuilt from the script at load, as Ren'Py does.
      vars = []
      @store.each { |name, v| vars.push([name, v]) unless @constants[name] || !Renpy.slot_var?(name, v) }
      # One ref table over the slot, so names sharing a value load sharing it.
      head = slot_lines(slot, extra)
      refs = Renpy::Expr.shared_refs(vars.map { |nv| nv[1] } + @call_scopes.map { |fr| fr.values.map { |saved| saved[1] } })
      File.open(Renpy.slot_path(@project.dir, slot), "w") do |f|
        head.each { |l| f.puts l }
        f.puts "pc=#{@pc}"
        @call_stack.each { |v| f.puts "call=#{v}" }
        scope_entries(refs).each { |i, name, repr| f.puts "scope=#{i}:#{name}#{repr.nil? ? '' : ':' + repr}" }
        f.puts "bg=#{@bg_rel}" unless @bg_rel.nil?
        @shown_rel.each { |tag, rel| f.puts "shown=#{tag}:#{rel}" }
        @shown_at.each { |tag, t| f.puts "at=#{tag}:#{t}" }
        @shown.each { |tag, spr| f.puts "z=#{tag}:#{spr.z}" }
        @shown_from.each { |tag, t| f.puts "from=#{tag}:#{t}" }
        kept_rows.each { |tag, k| f.puts "kept=#{tag}:#{Renpy::Expr.dump(k)}" }
        layer_rows.each { |row| f.puts "layer=#{row.join('|')}" }
        vars.each { |name, v| f.puts "var=#{name}:#{Renpy::Expr.dump(v, refs)}" }
        Renpy.save_music_lines(music_state).each { |l| f.puts l }
        f.puts "chans=#{Renpy::Expr.dump(channel_state)}"
        f.puts "screens=#{Renpy::Expr.dump(screen_state, refs)}" unless @screens_shown.empty?
      end
      Renpy.save_persistent(@project.dir, @store)
      $stderr.puts "[RENPY-SAVE] slot=#{slot} pc=#{@pc}"
    # StandardError: this mruby build defines no SystemCallError (CI).
    rescue StandardError => e
      $stderr.puts "[RENPY] save failed: #{e.class}"
    end

    def restore_state(state)
      @interacted = false
      @pc = state["pc"].to_i
      @call_stack = state["call"]
      loaded = {}
      restore_scopes(state["scope"] || [], loaded)
      # Before the images: one drawn from the store (a displayable object, a
      # layer's condition) reads the saved values.
      memo = {}
      state["vars"].each do |name, repr|
        @store[name] = state["live"] ? Renpy::Python.snapshot(repr, memo, @store) : Renpy::Expr.load(repr, @store, loaded)
        @constants.delete(name)
      end
      unless state["bg"].nil?
        begin
          @bg.bitmap, spec = restored_image(:bg, state["bg"])
          @bg_rel = state["bg"]
          note_widget(:bg, spec, @bg) unless spec.nil?
        rescue StandardError => e
          $stderr.puts "[RENPY] restore bg failed: #{e.class}"
        end
      end
      at = {}
      state["at"].each { |tag, t| at[tag] = t }
      @shown_from = {}
      @shown_kept = {}
      (state["from"] || []).each { |tag, t| @shown_from[tag] = t }
      (state["kept"] || []).each { |tag, k| @shown_kept[tag] = k.is_a?(String) ? Renpy::Expr.value(k, @store) : k }
      state["shown"].each do |tag, rel|
        begin
          spr = layer_sprite(tag)
          spr.z = (state["z"] || {})[tag] || layer_base(key_layer(tag)) + 10 + @shown.size
          spr.bitmap, spec = restored_image(tag, rel)
          @shown[tag] = spr
          @shown_rel[tag] = rel
          spec.nil? ? restore_turned(tag, rel, spr) : note_widget(tag, spec, spr)
          t = at[tag] || "default"
          # An ATL transform restarts from its first step.
          unless transform_known?(t)
            $stderr.puts "[RENPY] at: unknown transform #{t.inspect} in save; using default"
            t = "default"
          end
          @shown_at[tag] = t
          position_sprite(tag, spr)
        rescue StandardError => e
          $stderr.puts "[RENPY] restore sprite #{tag} failed: #{e.class}"
        end
      end
      restore_audio(state)
      restore_layers(state["layers"] || [])
      # A live snapshot's come back once its line is up again (roll_back).
      restore_screens(state["screens"].is_a?(String) ? Renpy::Expr.load(state["screens"], @store, loaded) : []) unless state["live"]
      $stderr.puts "[RENPY-RESTORE] pc=#{@pc} shown=#{@shown.keys.size} vars=#{state['vars'].size}"
    end

    # The store every expression reads: `define`s (constants, not saved),
    # then `default`s, both evaluated in script order before the first
    # statement runs; a save's vars override them in restore_state.
    # A Character is a Renpy::PyRef naming its define; the speaker layer
    # reads the define itself.
    # Names the `define`s and init blocks (Project#inits) set are constants.
    def init_store
      @store = { "config.overlay_screens" => [], "__renpy_statements" => {} }.merge(Renpy.config_defaults(@project))
      @constants = {}
      @store.each_key { |k| @constants[k] = true unless k.start_with?("__") }
      Renpy.scan_audio(@project).each do |name, file|
        @store["audio.#{name}"] = file
        @constants["audio.#{name}"] = true
      end
      Renpy::PyRef.store = @store
      Renpy.load_persistent(@project.dir, @store)
      @project.inits.each do |kind, s|
        if kind == :define
          @store[s.text] = if s.who.to_s.match?(/\A\s*\w*Character\s*\(/)
                             Renpy::PyRef.new(:character, s.text, nil, Renpy.speaker(@project.defines, s.text))
                           else
                             Renpy::Expr.value(s.who, @store)
                           end
          @constants[s.text] = true
        else
          Renpy::Python.run(s, @store).each { |n| @constants[n] = true }
        end
      end
      prepare_statements(@store.delete("__renpy_statements"), @project.cds)
      run_statements_at("execute_init")
      @project.defaults.each do |name, expr|
        # `default persistent.x` only fills a field the persistent file lacks.
        next if name.start_with?("persistent.") && !@store[name].nil?
        @store[name] = Renpy::Expr.value(expr, @store)
      end
      run_statements_at("execute_default")
    end

    # owner[i]: the nearest statement before i indented less than i -- the
    # header (label, if, while, menu, choice, ...) whose block holds i.
    def owners(stmts)
      out = []
      stack = []
      stmts.each_with_index do |s, i|
        stack.pop while !stack.empty? && stmts[stack.last].indent >= s.indent
        out.push(stack.last)
        stack.push(i)
      end
      out
    end

    # First index past statement i's indented block.
    def block_end(i)
      j = i + 1
      j += 1 while j < @stmts.size && @stmts[j].indent > @stmts[i].indent
      j
    end

    # Where control goes once `from` is finished and `n` is next in line:
    # n itself, unless that leaves a `while` body, which loops back to the
    # test. Leaving an if branch needs nothing here: the elif/else it lands
    # on skips the rest of its chain (see step).
    def leave(from, n)
      nind = n < @stmts.size ? @stmts[n].indent : -1
      o = @owner[from]
      while !o.nil? && nind <= @stmts[o].indent
        return o if @stmts[o].kind == :while
        return @post[o] if @post.key?(o)
        o = @owner[o]
      end
      n
    end

    def next_pc(from)
      leave(from, from + 1)
    end

    # First index past an if/elif/else chain starting at k.
    def chain_end(k)
      j = block_end(k)
      while j < @stmts.size && @stmts[j].indent == @stmts[k].indent &&
            (@stmts[j].kind == :elif || @stmts[j].kind == :else)
        j = block_end(j)
      end
      j
    end

    def holds?(src)
      Renpy::Expr.truthy?(Renpy::Expr.value(src, @store))
    end

    # The first branch of the chain at i whose test holds, else past it.
    def run_if(i)
      k = i
      while true
        s = @stmts[k]
        take = s.kind == :else || holds?(s.text)
        $stderr.puts "[RENPY-IF] line #{s.line_no}: #{s.kind == :else ? 'else' : "#{s.kind} #{s.text}"} -> #{take}"
        return next_pc(k) if take
        j = block_end(k)
        unless j < @stmts.size && @stmts[j].indent == s.indent &&
               (@stmts[j].kind == :elif || @stmts[j].kind == :else)
          return leave(i, j)
        end
        k = j
      end
    end

    def run_assign(name, expr)
      run_python([[0, "#{name} = #{expr}"]])
    end

    def run_python(lines)
      look = text_look_key
      Renpy::Python.run(lines, @store).uniq.each do |name|
        @constants.delete(name)
        $stderr.puts "[RENPY-VAR] #{name} = #{Renpy::Expr.repr(@store[name])}"
        pref_assigned(name) if name.start_with?("preferences.")
      end
      restyle_text(look)
      collect_gens("dropped")
    end

    # Python lines as a Renpy::PyTask: its renpy.pause, renpy.say,
    # transition and audio calls (python_hook), at any depth of if/for/
    # while/def or inside an expression, run by the interpreter; one that
    # waits pauses the block in @py_task for step to resume. True while it
    # waits.
    def run_block_lines(lines, &body)
      note_input(lines)
      ruby_task = lambda do
        Renpy::PyTask.new(lines, @store, lambda { |text, scope| python_hook(text, scope) },
                          lambda { |prompt, entry, pw, wn| open_text_input(prompt, entry, pw, wn) },
                          lambda { |ch, args, kw, scope| character_call(ch, args, kw, scope) }, @py_heap, &body)
      end
      # native_py.rb: the nfcast-py engine when built and switched on.
      @py_task = body.nil? ? (native_py_task(lines, ruby_task) || ruby_task.call) : ruby_task.call
      @py_result = nil
      resume_python
    end

    # @py_result: what the call the block waited at returns (renpy.pause:
    # whether the player ended it). A renpy.jump the block waited at drops
    # it and moves the pc.
    def resume_python
      task = @py_task
      result = @py_result
      @py_result = nil
      waiting = task.resume(result)
      jump = @py_jump
      @py_jump = nil
      if waiting && !jump.nil?
        task.abandon("renpy.jump(#{jump.inspect})")
        $stderr.puts "[RENPY-JUMP] python block -> #{jump}"
        @pc = @project.labels[jump]
        waiting = false
      end
      waiting = false if waiting && leave_python(task)
      names = task.assigned.uniq
      task.assigned.clear
      names.each do |name|
        @constants.delete(name)
        $stderr.puts "[RENPY-VAR] #{name} = #{Renpy::Expr.repr(@store[name])}"
      end
      @py_task = nil unless waiting
      waiting
    end

    # The interpreter's handler for one Python call, true when it waits;
    # nil for one Renpy::Python runs. Its arguments read against scope, the
    # store or the calling function's locals.
    def python_hook(text, scope = @store)
      if (m = text.match(/\Arenpy\.pause\((.*)\)\z/m))
        return lambda { run_pause(renpy_pause_arg(m[1]), "renpy.pause(#{m[1]})", renpy_pause_hard?(m[1]), scope) }
      end
      if (m = text.match(/\Arenpy\.display_menu\((.*)\)\z/m))
        args = Renpy.split_args(m[1])
        return lambda { python_display_menu(args, scope) }
      end
      if (m = text.match(/\Arenpy\.say\((.*)\)\z/m))
        return lambda { python_say(Renpy.split_args(m[1]), scope) }
      end
      return lambda { python_jump(text[11, text.size - 12], scope) } if text.match?(/\Arenpy\.jump\(.*\)\z/m)
      return lambda { python_call(Renpy.split_args(text[11, text.size - 12]), scope) } if text.match?(/\Arenpy\.call\(.*\)\z/m)
      if (m = text.match(/\Arenpy\.(show|hide|scene)\((.*)\)\z/m))
        return lambda do
          python_image(m[1], m[2], scope)
          false
        end
      end
      if (m = text.match(/\Arenpy\.movie_cutscene\((.*)\)\z/m))
        return lambda { start_cutscene(Renpy.split_args(m[1]), scope) }
      end
      if (m = text.match(/\Arenpy\.change_language\((.*)\)\z/m))
        return lambda do
          set_language(Renpy.language_arg(Renpy.split_args(m[1]), scope))
          false
        end
      end
      screen = python_screen_hook(text, scope)
      return screen unless screen.nil?
      return lambda { python_call_screen(text[18, text.size - 19], scope) } if text.match?(/\Arenpy\.call_screen\(.*\)\z/m)
      act = Renpy.menu_action_call(text)
      return lambda { python_menu_action(act, text, scope) } unless act.nil?
      if text.match?(/\Arenpy\.(?:full_restart|end_replay)\(.*\)\z/m)
        return lambda { false } if @replay.nil? && text.start_with?("renpy.end")
        return lambda do
          @py_leave = [:restart, text]
          true
        end
      end
      call = Renpy.transition_call(text)
      return lambda { run_transition_call([call[0], scoped_transition(call[1], scope), call[2]]) } unless call.nil?
      if (m = text.match(/\A_?preferences\.set_(?:volume|mixer)\((.*)\)\z/m))
        return lambda do
          run_pref_volume_call(m[1], scope)
          false
        end
      end
      audio = Renpy.audio_call(text)
      unless audio.nil?
        return lambda do
          run_audio_call(audio, scope)
          false
        end
      end
      nil
    end

    # renpy.show(name, at_list=[], what=None, zorder=None, tag=None,
    # behind=[], atl=None), renpy.hide(name) and renpy.scene(), each with a
    # layer=: the show, hide and scene statements they stand for.
    def python_image(fn, src, scope)
      pos, kw = Renpy.transition_args(src)
      snap_old if @trans_old.nil? && !@pc.nil? && @pc > 0 && transition_ahead?(@pc - 1)
      layer = kw["layer"] || (fn == "scene" ? pos[0] : (fn == "hide" ? pos[1] : pos[2]))
      layer = layer.nil? ? nil : Renpy::Expr.value(layer, scope)
      if fn == "scene"
        clear_layer(layer || "master")
        scene_clears_layer(layer || "master")
        return layer.nil? || layer == "master" ? set_background("") : nil
      end
      name = Renpy::Expr.value(kw["name"] || pos[0] || "None", scope)
      name = name.join(" ") if name.is_a?(Array)
      unless name.is_a?(String) && !name.empty?
        $stderr.puts "[RENPY-PY] skipped: renpy.#{fn}(#{src}) (needs an image name)"
        return
      end
      on = layer.nil? ? "" : " onlayer #{layer}"
      return hide_sprite(name + on) if fn == "hide"
      tag = kw.key?("tag") ? Renpy::Expr.value(kw["tag"], scope) : nil
      what = kw["what"]
      desc = what.nil? || what == "None" ? name : "expression #{what} as #{tag || name.split.first}"
      desc += " as #{tag}" if tag.is_a?(String) && (what.nil? || what == "None")
      names, key = python_at_list([kw["at_list"] || pos[1], kw["atl"]], scope)
      desc += " at #{names.join(', ')}" unless names.empty?
      zorder = kw.key?("zorder") ? Renpy::Expr.value(kw["zorder"], scope) : nil
      desc += " zorder #{zorder}" if zorder.is_a?(Integer)
      behind = kw.key?("behind") ? Renpy::Expr.value(kw["behind"], scope) : nil
      desc += " behind #{behind.join(', ')}" if behind.is_a?(Array) && !behind.empty?
      show_sprite(desc + on, key)
    end

    # An at_list's transforms: [names for an `at` clause, the key of a
    # transform value (a creator-defined statement's ATL block) or nil]. A
    # built-in or `transform` name is no Python value, so it goes by its text.
    def python_at_list(sources, scope)
      names = []
      key = nil
      sources.compact.each do |src|
        s = src.strip
        items = s.start_with?("[") || s.start_with?("(") ? Renpy.split_args(s[1...-1]) : [s]
        items.each do |it|
          next if it == "None"
          v = Renpy::PyLib.quiet_scoped(it, scope)
          if v.is_a?(Renpy::PyNative) && v.kind == :atl
            key = v.data[:name]
          elsif v.is_a?(Array)
            v.each { |x| key = x.data[:name] if x.is_a?(Renpy::PyNative) && x.kind == :atl }
          else
            names.push(it)
          end
        end
      end
      [names, key]
    end

    def python_display_menu(args, scope)
      pos, kw = Renpy.transition_args(args.join(", "))
      src = kw.delete("items") || pos.shift
      raise Renpy::ExprError, "renpy.display_menu needs items" if src.nil? || !pos.empty?
      items = Renpy::Expr.value(src, scope)
      opts = menu_options(kw, scope)
      unless items.is_a?(Array) && items.all? { |it| it.is_a?(Array) && it.size == 2 && it[0].is_a?(String) }
        raise Renpy::ExprError, "renpy.display_menu needs (text, value) pairs"
      end
      rows = []
      captions = []
      items.each do |text, value|
        label = Renpy.interpolate(text, scope)
        value.nil? ? captions.push(label) : rows.push([label, value])
      end
      return false if rows.empty?
      unless captions.empty?
        show_say(speaker_of(nil), captions.join("\n"))
        @waiting = false
      end
      show_choices(rows, opts)
      true
    end

    # A menu's keyword arguments, {name => source}: [nvl?, screen, {name =>
    # value}], the last handed to the screen as Ren'Py does.
    def menu_options(kw, scope)
      held = @store["menu"]
      nvl = held.is_a?(Renpy::PyFunc) && held.name == "nvl_menu"
      screen = "choice"
      extra = {}
      kw.each do |k, src|
        v = Renpy::Expr.value(src, scope)
        case k
        when "nvl" then nvl = Renpy::Expr.truthy?(v)
        when "screen" then screen = v.to_s
        when "type" then nil
        when "interact" then $stderr.puts "[RENPY-MENU] interact=False: not applied; the menu waits" unless Renpy::Expr.truthy?(v)
        else extra[k] = v
        end
      end
      [nvl, screen, extra]
    end

    # renpy.say(who, what, interact=, with_=): who and with_ read against
    # scope, the store or the calling function's locals; the line shows as
    # a say statement's would. True while it waits.
    def python_say(args, scope = @store)
      pos = []
      kw = {}
      args.each do |a|
        km = a.match(/\A([A-Za-z_]\w*)\s*=(?!=)\s*(.*)\z/m)
        if km.nil?
          pos.push(a)
        else
          kw[km[1]] = km[2].strip
        end
      end
      who = kw.delete("who") || pos[0]
      what = kw.delete("what") || pos[1]
      if who.nil? || what.nil?
        $stderr.puts "[RENPY-PY] skipped: renpy.say(#{args.join(', ')}) (needs who and what)"
        return false
      end
      opts = {}
      kw.each { |k, src| opts[k] = Renpy::Expr.value(src, scope) }
      python_line(python_speaker(who.strip, scope), Renpy::Expr.value(what, scope), opts, scope)
    end

    # who(what, interact=, with_=) on a Character value; a hook for
    # Python.run_hooked.
    def character_call(ch, args, kwargs, scope)
      opts = {}
      kwargs.each { |k, v| opts[k] = v }
      what = args.empty? ? opts.delete("what") : args[0]
      lambda { python_line(character_speaker(ch), what, opts, scope) }
    end

    # The speaker of a renpy.say who: a name the scope does not bind is read
    # as a say statement's who (a define, a built-in or the bare name).
    def python_speaker(src, scope)
      return speaker_of(nil) if src == "None"
      return speaker_of(src) unless Renpy.literal_of(src).nil?
      if src.match?(/\A[A-Za-z_][\w.]*\z/)
        found, v = Renpy::Expr.resolve(src, scope)
        return speaker_of(src) unless found
      else
        v = Renpy::Expr.value(src, scope)
      end
      return speaker_of(nil) if v.nil?
      return character_speaker(v) if v.is_a?(Renpy::PyRef) && v.character?
      unless v.is_a?(String)
        $stderr.puts "[RENPY-PY] renpy.say: who #{src} is a #{Renpy::Expr.type_name(v)}; shown as its str()"
      end
      { name: Renpy::Expr.to_str(v), kind: "adv" }
    end

    # One line from Python: interact=False shows it without waiting (the
    # next interaction takes over the window), with_ runs as the line shows.
    def python_line(ch, what, opts, scope)
      interact = opts.key?("interact") ? Renpy::Expr.truthy?(opts.delete("interact")) : true
      trans = nil
      if opts.key?("with_")
        t = opts.delete("with_")
        trans = t.is_a?(Renpy::PyRef) && !t.character? ? t.src : nil
        $stderr.puts "[RENPY-PY] say with_=#{Renpy::Expr.repr(t)}: not a transition; none run" if trans.nil? && !t.nil?
      end
      opts.each_key { |k| $stderr.puts "[RENPY-PY] say: #{k}= not applied" }
      @side_words = nil
      snap_old if !trans.nil? && @trans_old.nil? && blend?(trans)
      show_say(ch, Renpy.interpolate(Renpy::Expr.to_str(what), scope))
      start_transition(trans) unless trans.nil?
      return @waiting if interact
      # Not waiting first: a {nw} line's reveal_done would run the script on.
      @waiting = false
      finish_reveal
      @say_stages = nil
      @say_wait = nil
      $stderr.puts "[RENPY-PY] say interact=False: shown, not waited on"
      false
    end

    # A transition argument naming a value in scope (a local holding
    # dissolve, a Dissolve(...) made in Python) as the text a `with` reads;
    # a define or anything else stays as written.
    def scoped_transition(src, scope)
      return src unless src.match?(/\A[A-Za-z_][\w.]*\z/) && !@project.defines.key?(src)
      found, v = Renpy::Expr.resolve(src, scope)
      return src unless found
      return v.src if v.is_a?(Renpy::PyRef) && !v.character?
      return "None" if v.nil?
      $stderr.puts "[RENPY-WITH] #{src} is a #{Renpy::Expr.type_name(v)}, not a transition"
      src
    end

    # renpy.jump(label) from Python: the block waits here and resume_python
    # drops it (its finally blocks run) and jumps. False, logged, for no
    # such label.
    def python_jump(src, scope)
      label = Renpy::Expr.value(src, scope)
      unless label.is_a?(String) && @project.labels.key?(label)
        $stderr.puts "[RENPY] renpy.jump(#{src}): no label #{Renpy::Expr.repr(label)}"
        return false
      end
      @py_jump = label
      true
    end

    # renpy.call(label, *args, **kwargs) from Python: like python_jump, then
    # the call returns to the statement after the python one.
    def python_call(args, scope)
      label = args.empty? ? nil : Renpy::Expr.value(args[0], scope)
      unless label.is_a?(String) && @project.labels.key?(label)
        $stderr.puts "[RENPY] renpy.call(#{args.join(', ')}): no label #{Renpy::Expr.repr(label)}"
        return false
      end
      pos, kw = Renpy.call_values(args[1..].join(", "), scope)
      again = Renpy::Expr.truthy?(kw.delete("from_current"))
      @py_leave = [:call, label, pos.empty? && kw.empty? ? nil : [pos, kw], again]
      true
    end

    # The renpy.call or main-menu return (renpy.full_restart, MainMenu) the
    # block waited at: it is dropped as on a renpy.jump. True when it left.
    def leave_python(task)
      leave = @py_leave
      @py_leave = nil
      return false if leave.nil?
      if leave[0] == :call
        # Set first: the abandoned block's generators may live on in them.
        @call_args = leave[2]
        task.abandon("renpy.call(#{leave[1].inspect})")
        $stderr.puts "[RENPY-CALL] python block -> #{leave[1]}"
        # from_current: back to the statement that called, run again.
        @call_stack.push(leave[3] ? @py_pc : @pc)
        @call_scopes.push({})
        @pc = @project.labels[leave[1]]
      else
        task.abandon(leave[1])
        leave_to_menu(leave[1])
      end
      true
    end

    # Ends the game for the main menu, once: a step that then finds the
    # script done does not quit again.
    def leave_to_menu(why)
      $stderr.puts "[RENPY-PY] #{why}: back to the main menu"
      @pc = nil
      quit = @on_quit
      @on_quit = lambda {}
      quit.call
    end

    # A python block paused at a wait is not resumed past a rollback or load.
    def drop_python(why)
      task = @py_task
      @py_task = nil
      @py_jump = nil
      @py_leave = nil
      task.abandon(why) unless task.nil?
    end

    # `init python`, `init N python` and `python early` openers.
    def init_python?(text)
      text.end_with?(":") && text.match?(/\A(init\b.*\bpython|python\s+early)\b/)
    end

    # The body of the python block opened at i, as Renpy::Python.run lines.
    def python_body(i)
      @stmts[(i + 1)...block_end(i)].map { |b| [b.indent, b.text] }
    end

    # [x, rows] of an NVL line, [name, color, text, typed runs]: its text
    # wrapped beside the name. A line show_say typed draws its typed runs.
    def nvl_layout(c, line, log_markers)
      name = line[0]
      x = 8
      x += c.text_size(name + "  ").width unless name.nil? || name.empty?
      w = c.width - 8 - x
      [x, line[3].nil? ? layout_tagged(c, w, line[2], log_markers) : wrap_runs(c, w, line[3])]
    end

    # NVL pages: the full-screen panel of the accumulated lines. Lines
    # accumulate until `nvl clear` (or `nvl hide`), like the real engine,
    # or until the next line would not fit. cut: the rows of the last line
    # typed so far; log: false for the typewriter's redraws.
    def redraw_nvl(cut = nil, log = true)
      @nvl.visible = true
      c = @nvl.contents
      c.clear
      white = RGSS::Color.new(255, 255, 255, 255)
      last = @nvl_lines.size - 1
      laid = []
      @nvl_lines.each_with_index do |line, i|
        # Only the new line's markers are logged; the rest were at their add.
        laid.push(nvl_layout(c, line, log && i == last))
      end
      # The page is the full screen less the window's 16px insets and the
      # 8px top margin; each line takes its rows plus a 2px gap.
      avail = RGSS::Graphics.height - 40
      rh = row_h
      start = Renpy.nvl_page_start(laid.map { |l| l[1].size * rh + 2 }, avail)
      if start > 0
        $stderr.puts "[RENPY-OVERFLOW] nvl page full; cleared #{start} line#{start == 1 ? '' : 's'}" if log
        @nvl_lines = @nvl_lines[start, @nvl_lines.size - start]
        laid = laid[start, laid.size - start]
      end
      max_rows = (avail - 2) / rh
      y = 8
      rows = 0
      @nvl_lines.each_with_index do |(name, color, _text), i|
        x, r = laid[i]
        if r.size > max_rows
          $stderr.puts "[RENPY-OVERFLOW] nvl line taller than the page; #{r.size - max_rows} rows not shown" if log
          r = r[0, max_rows]
        end
        unless name.nil? || name.empty?
          c.font.color = color.nil? ? white : parse_color(color)
          c.draw_text(8, y, c.width - 16, rh, name)
        end
        # The full rows still place what follows (an NVL menu).
        draw_rows(c, x, y, c.width - 8 - x, !cut.nil? && i == @nvl_lines.size - 1 ? cut : r)
        rows += r.size
        y += r.size * rh + 2
      end
      @nvl_bottom = y
      n = @nvl_lines.size
      $stderr.puts "[RENPY-NVL] #{n} line#{n == 1 ? '' : 's'}, #{rows} row#{rows == 1 ? '' : 's'}" if log
    end

    # nvl: an NVL menu, its rows on the NVL page (nvl_choices_window).
    # opts: see menu_options.
    def show_choices(rows, opts)
      nvl = opts[0]
      @choice_rows = rows
      @choice_nvl = nvl
      @choice_index = 0
      w = RGSS::Graphics.width
      # The game's choice screen draws the rows when it can (screen.rb);
      # the index and picks stay this window's either way.
      @choice_view = nvl ? nil : choice_screen_view(rows, opts[1], opts[2])
      @choices_win = @choice_view || (nvl ? nvl_choices_window(rows.size) : RenpyVN.text_window(w / 2 - 200, 120, 400, rows.size * row_h + 40))
      refresh_choices
      $stderr.puts "[RENPY-CHOICE] #{rows.size} options"
      $stderr.puts "[RENPY-MENU] choices wait for the caption to type out" if revealing?
    end

    # `menu (nvl=True, screen="pick", tone=1):` as menu_options reads it.
    def statement_menu_options(s)
      pos, kw = Renpy.transition_args(s.who.to_s)
      $stderr.puts "[RENPY-MENU] positional arguments (#{pos.join(', ')}): not passed to the screen" unless pos.empty?
      menu_options(kw, @store)
    end

    # The rows sit under the page's last line, the window frame hidden so
    # they read as part of the page; pushed up when they would not fit.
    def nvl_choices_window(n)
      redraw_nvl(nil, false) unless revealing?
      h = n * row_h + 40
      y = @nvl.y + 16 + @nvl_bottom.to_i
      y = RGSS::Graphics.height - h if y + h > RGSS::Graphics.height
      win = RenpyVN.text_window(@nvl.x, y, @nvl.width, h)
      win.opacity = 0
      win.z = (@nvl.z || 0) + 1
      $stderr.puts "[RENPY-MENU] nvl menu: #{n} options on the NVL page"
      win
    end

    def refresh_choices
      return @choice_view.select_action("_choice(#{@choice_index})") unless @choice_view.nil?
      c = @choices_win.contents
      c.clear
      rh = row_h
      c.font.size = (RGSS::Font.default_size * Renpy.font_scale(@store)).round
      @choice_rows.each_with_index do |r, i|
        mark = i == @choice_index ? "> " : "  "
        c.draw_text(8, 8 + i * rh, c.width - 16, rh, mark + r[0])
      end
      @choices_win.cursor_rect = RGSS::Rect.new(0, @choice_index * rh, c.width, rh)
    end

    def update_choices
      # A caption still typing takes confirm (showing the rest) before any
      # choice can be picked.
      if revealing?
        finish_reveal if RGSS::Input.trigger?(RGSS::Input::C) || Pointer.click?
        return
      end
      if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
        @choice_index = (@choice_index - 1) % @choice_rows.size
        refresh_choices
      elsif RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
        @choice_index = (@choice_index + 1) % @choice_rows.size
        refresh_choices
      elsif RGSS::Input.trigger?(RGSS::Input::C) || pointer_choice
        target = @choice_rows[@choice_index][1]
        @choice_view.nil? ? @choices_win.dispose : retire_view(@choice_view)
        @choices_win = nil
        hide_caption
        if @py_task.nil?
          @pc = target
        else
          @py_result = target
        end
        advance
      elsif RGSS::Input.trigger?(RGSS::Input::B)
        @choices_win.dispose
        @choices_win = nil
        hide_caption
        @pc = @menu_end || next_pc(@pc) if @py_task.nil?
        @menu_end = nil
        advance
      end
    end

    # Runs statements until one waits (say/menu) or the script ends.
    def step
      return if !@py_task.nil? && resume_python
      budget = STEP_BUDGET
      while !done?
        budget -= 1
        if budget < 0
          $stderr.puts "[RENPY] line #{@stmts[@pc].line_no}: #{STEP_BUDGET} statements without a say or menu; stopping"
          @pc = nil
          break
        end
        s = @stmts[@pc]
        @stmt_pc = @pc
        tl_id = s.tl.nil? ? nil : s.tl[0]
        unless s.tl.nil? || @tl_map.nil?
          # A translation of the group starting here: one say stands in for
          # it; a longer block is called and returns past the group.
          t = @tl_map[s.tl[0]]
          if t.is_a?(Integer)
            @call_stack.push(next_pc(@pc + s.tl[1] - 1))
            @call_scopes.push({})
            @pc = t
            next
          elsif !t.nil?
            @pc += s.tl[1] - 1
            s = t
          end
        end
        case s.kind
        when :say
          @said = [@pc, tl_id || group_tl(@pc)]
          text = Renpy.interpolate(s.text, @store)
          waits = true
          if s.who == "extend"
            extend_say(text)
          else
            waits = say_with(s, text)
          end
          @pc = next_pc(@pc)
          return if waits
        when :menu
          rows, after = collect_choices(@pc)
          if rows.empty?
            # No choice available: Ren'Py's menu returns and the script
            # continues past it.
            @pc = after
          else
            @menu_end = after
            record_interaction(nil, nil)
            force_autosave("autosave_on_choice") unless @rolling_back
            opts = statement_menu_options(s)
            show_caption(@pc, opts[0])
            show_choices(rows, opts)
            return
          end
        when :choice
          # Reached only by falling off the end of the previous choice's
          # body: continue past the whole menu.
          menu = @owner[@pc]
          @pc = menu.nil? ? next_pc(@pc) : leave(menu, block_end(menu))
        when :if
          @pc = run_if(@pc)
        when :elif, :else
          # Reached only by falling off the end of an earlier branch.
          @pc = leave(@pc, chain_end(@pc))
        when :while
          take = holds?(s.text)
          $stderr.puts "[RENPY-WHILE] line #{s.line_no}: #{s.text} -> #{take}"
          @pc = take ? next_pc(@pc) : leave(@pc, block_end(@pc))
        when :assign
          @pc = next_pc(@pc)
          # A call may wait for the player, itself or inside a game function.
          if s.who.include?("(") && !s.text.start_with?("preferences.")
            return if run_block_lines([[0, "#{s.text} = #{s.who}"]])
          else
            run_assign(s.text, s.who)
          end
        when :custom
          return if run_custom
        when :cds_end
          @pc = past_statement(s.who)
        when :cds_post
          return if run_post(s.who)
        when :cds_stop
          @pc = nil
        when :python_line
          if !s.text.end_with?(":")
            lines = [[0, s.text]]
            @py_pc = @pc
            @pc = next_pc(@pc)
          else
            # An init block already ran in init_store.
            lines = init_python?(s.text) ? [] : python_body(@pc)
            @py_pc = @pc
            @pc = leave(@pc, block_end(@pc))
          end
          return if run_block_lines(lines)
        when :jump, :jump_expr
          name = s.kind == :jump ? s.text : label_of(s.text)
          target = name.nil? ? nil : @project.labels[name]
          if target.nil?
            $stderr.puts "[RENPY] jump to unknown label #{name.inspect}" unless name.nil?
            @pc = next_pc(@pc)
          else
            @pc = target
          end
        when :call, :call_expr
          name = s.kind == :call ? s.text : label_of(s.text)
          target = name.nil? ? nil : @project.labels[name]
          if target.nil?
            $stderr.puts "[RENPY] call to unknown label #{name.inspect}" unless name.nil?
            @pc = next_pc(@pc)
          else
            @call_args = s.who.nil? ? nil : Renpy.call_values(s.who, @store)
            $stderr.puts "[RENPY-CALL] #{name}(#{s.who})" unless s.who.nil? && s.kind == :call
            @call_stack.push(next_pc(@pc))
            @call_scopes.push({})
            @pc = target
          end
        when :label
          @seen ||= Renpy.load_seen(@project.dir)
          Renpy.mark_seen(@project.dir, @seen, @pc)
          Renpy::PyLib.mark_label_seen(@pc)
          bind_params(s)
          @pc = next_pc(@pc)
        when :return
          @pc = @call_stack.pop
          restore_scope(@call_scopes.pop)
          if @pc.nil?
            @on_quit.call
            return
          end
        when :scene, :show, :hide
          snap_old if transition_ahead?(@pc)
          if s.kind == :scene
            layer = layer_named(s.text.to_s) || "master"
            clear_layer(layer)
            scene_clears_layer(layer)
            if s.who.nil? && layer == "master" && Renpy.show_at(s.text.to_s).empty?
              set_background(s.text)
            else
              # Placed by a transform: the first image of the emptied layer.
              blank_background if layer == "master"
              show_sprite(s.text, s.who) unless Renpy.show_parts(s.text.to_s)[0].empty?
            end
          elsif s.kind == :show
            show_sprite(s.text, s.who)
          else
            hide_sprite(s.text)
          end
          @pc = next_pc(@pc)
          clause = Renpy.with_clause(s.text)
          return if !clause.nil? && start_transition(clause)
        when :with
          @pc = next_pc(@pc)
          return if start_transition(s.text.to_s)
        when :nvl
          # who: `nvl show dissolve`'s own transition.
          snap_old if s.who.nil? ? transition_ahead?(@pc) : @trans_old.nil? && blend?(s.who)
          apply_nvl(s.text)
          @pc = next_pc(@pc)
          return if !s.who.nil? && start_transition(s.who)
        when :pause
          @pc = next_pc(@pc)
          t = s.text.to_s.strip
          hard = t.match?(/(\A|\s)hard\z/)
          t = t.sub(/\s*hard\z/, "") if hard
          return if run_pause(t, t.empty? ? "click" : t, hard)
        when :window
          # show keeps the empty window up between lines; hide and auto
          # drop it until the next line (a say always shows its window).
          $stderr.puts "[RENPY-WINDOW] #{s.text}"
          @window_mode = s.text.to_s
          if @window_mode == "show"
            show_empty_window
          else
            @say.visible = false
          end
          @pc = next_pc(@pc)
        when :play, :stop, :queue, :voice
          run_audio(s.kind, s.text.to_s, s.who)
          @pc = next_pc(@pc)
        when :call_screen
          @pc = next_pc(@pc)
          if call_screen(s.text, s.who)
            @waiting = true
            return
          end
        when :show_layer, :camera
          show_layer(s.kind, s.text.to_s, s.who)
          @pc = next_pc(@pc)
        when :show_screen
          show_screen(s.text, s.who)
          @pc = next_pc(@pc)
        when :hide_screen
          hide_screen(s.text)
          @pc = next_pc(@pc)
        when :define, :define_op, :default, :image, :transform
          @pc = next_pc(@pc)
        when :init_begin
          # Its block already ran in init_store.
          @pc = leave(@pc, block_end(@pc))
        else
          $stderr.puts "[RENPY] skipped: #{s.text}"
          @pc = next_pc(@pc)
        end
      end
      @on_quit.call if done?
    end

    # A `with` name as its blend; a `define`d name (define slow =
    # Dissolve(1.0)) resolves through its right-hand side.
    def transition_for(text)
      src = text.to_s.strip
      Renpy.transition_spec(src, @project.defines) || atl_transition(src) || python_transition(src)
    end

    def blend?(text)
      spec = transition_for(text)
      !spec.nil? && spec[:kind] != "none" && Renpy.transitions_on?(@store)
    end

    # Whether a blend will want the screen as it is before statement i
    # changes it: i's own `with` clause, or a `with` statement reached
    # through only more scene/show/hide/window lines. A clause cuts what
    # came before it (Ren'Py runs `with None` first), so it ends the scan.
    def transition_ahead?(i)
      return false unless @trans_old.nil?
      c = Renpy.with_clause(@stmts[i].text)
      return blend?(c) unless c.nil?
      j = i + 1
      while j < @stmts.size
        s = @stmts[j]
        return blend?(s.text) if s.kind == :with
        call = s.kind == :python_line ? Renpy.transition_call(s.text) : nil
        return blend?(call[1]) if !call.nil? && call[0] == "with_statement"
        return false unless %i[scene show hide window nvl].include?(s.kind)
        return false if s.kind != :window && !Renpy.with_clause(s.text).nil?
        j += 1
      end
      false
    end

    # snap_to_bitmap draws the current sprite tree, so this is the screen
    # before the change about to run; nil where the backend cannot capture.
    def snap_old
      @trans_old = layers_placed { RGSS::Graphics.snap_to_bitmap }
      @trans_pos = sprite_snapshot
    end

    # Starts the blend from the held (or, failing that, current) screen to
    # the new one; true when one is now running and the step must wait.
    def start_transition(text)
      name = text.to_s.strip
      run_transition(name, transition_for(name))
    end

    def run_transition(name, spec)
      spec = transition_pref(name, spec)
      old = @trans_old
      @trans_old = nil
      @trans_made = nil
      dissolve = !spec.nil? && spec[:kind] == "dissolve"
      # A Dissolve or Fade of the master layer alone ({"master": t},
      # renpy.transition(t, layer="master")): its stills sit in the image
      # viewport, under the say window and the screens, which cut at once.
      master = !spec.nil? && (spec[:layer] || @trans_layer) == "master"
      @trans_layer = nil
      total = spec.nil? ? 0 : Renpy.transition_total(spec)
      $stderr.puts "[RENPY-WITH] #{name}: #{spec[:approx]}" if !spec.nil? && spec.key?(:approx)
      if total <= 0
        @trans_pos = nil
        old.dispose unless old.nil?
        if spec.nil?
          $stderr.puts "[RENPY-WITH] #{name} (instant cut; not blended)"
        else
          $stderr.puts "[RENPY-WITH] #{spec[:kind] == 'none' ? 'none' : name + ' 0 frames'} (instant)"
        end
        return false
      end
      return start_motion(name, spec, old, total) unless dissolve || spec[:kind] == "fade"
      @trans_pos = nil
      old = RGSS::Graphics.snap_to_bitmap if old.nil?
      if old.nil?
        $stderr.puts "[RENPY-WITH] #{name}: no screen snapshot on this backend; instant cut"
        return false
      end
      top = master ? RGSS::Sprite.new(@viewport) : RGSS::Sprite.new
      top.bitmap = old
      top.z = TRANSITION_Z
      plate = nil
      unless dissolve
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        b = RGSS::Bitmap.new(w, h)
        b.fill_rect(0, 0, w, h, parse_color(spec[:color]))
        cover_with(b, spec[:widget]) unless spec[:widget].nil?
        plate = master ? RGSS::Sprite.new(@viewport) : RGSS::Sprite.new
        plate.bitmap = b
        plate.z = TRANSITION_Z + 1
      end
      unless spec[:rect].nil?
        x, y, rw, rh = spec[:rect]
        [top, plate].compact.each do |spr|
          spr.x = x
          spr.y = y
          spr.src_rect = RGSS::Rect.new(x, y, rw, rh)
        end
      end
      @trans = { spec: spec, frame: 0, total: total, top: top, plate: plate }
      draw_transition
      how = dissolve ? total.to_s : "#{spec[:out]}+#{spec[:hold]}+#{spec[:in]}"
      $stderr.puts "[RENPY-WITH] #{spec[:kind]} #{how} frames#{name == spec[:kind] ? '' : " (#{name})"}#{master ? ' on the master layer' : ''}"
      true
    end

    # One frame of the blend; confirm skips to its end, as a click does in
    # Ren'Py, and so does a held skip key (controls.rb).
    def update_transition
      t = @trans
      t[:frame] += 1
      skip = RGSS::Input.trigger?(RGSS::Input::C) || RGSS::Input.press?(RGSS::Input::CTRL)
      if skip || t[:frame] >= t[:total]
        $stderr.puts "[RENPY-WITH] #{skip ? 'skipped' : 'done'} at #{t[:frame]}/#{t[:total]}"
        finish_motion(t) if t[:motion]
        [t[:top], t[:plate]].each do |spr|
          next if spr.nil?
          spr.bitmap.dispose
          spr.dispose
        end
        @trans = nil
        return if next_phase(skip)
        # advance never calls step once done?, and step is what quits.
        done? ? @on_quit.call : advance
      else
        draw_transition
      end
    end

    # Dissolve fades the old still out; Fade covers it with the color plate,
    # holds, then drops the still and uncovers the new screen.
    def draw_transition
      t = @trans
      return draw_motion if t[:motion]
      f = t[:frame]
      sp = t[:spec]
      if sp[:kind] == "dissolve"
        t[:top].opacity = sp[:warp].nil? ? 255 - 255 * f / t[:total] : 255 - (255 * warp_progress(sp, f, t[:total])).round
        return
      end
      o = sp[:out]
      h = sp[:hold]
      if f < o
        t[:plate].opacity = 255 * f / o
      elsif f < o + h
        t[:plate].opacity = 255
      else
        # in > 0 here: with in == 0 the blend ends at frame o + h.
        t[:top].visible = false
        t[:plate].opacity = 255 - 255 * (f - o - h) / sp[:in]
      end
    end

    # `nvl show` enters the full-screen mode, `nvl hide` leaves it (and
    # drops the panel), `nvl clear` empties the accumulated page.
    def apply_nvl(op)
      case op
      when "show"
        @nvl_on = true
        @nvl.visible = true
      when "hide"
        @nvl_on = false
        @nvl.visible = false
        @nvl_lines = []
      when "clear"
        @nvl_lines = []
        @nvl.contents.clear
      end
      $stderr.puts "[RENPY-NVL] nvl #{op}"
    end

    # Choice rows under a menu: [caption, target_pc] per :choice whose `if`
    # condition holds, where the target is the first stmt after the choice
    # line; plus where control goes past the whole menu (for cancel).
    # Choices of a menu nested in a choice body belong to that menu.
    def collect_choices(menu_idx)
      rows = []
      after = block_end(menu_idx)
      i = menu_idx + 1
      while i < after
        s = @stmts[i]
        if s.kind == :choice && @owner[i] == menu_idx
          if s.who.nil? || holds?(s.who)
            rows.push([Renpy.interpolate(s.text, @store), i + 1])
          else
            $stderr.puts "[RENPY-CHOICE] hidden: #{s.text} (if #{s.who})"
          end
        end
        i += 1
      end
      [rows, leave(menu_idx, after)]
    end

    # The label a `jump/call expression` names, or nil after logging.
    def label_of(src)
      v = Renpy::Expr.value(src, @store)
      return v if v.is_a?(String)
      $stderr.puts "[RENPY] jump/call expression #{src}: #{Renpy::Expr.repr(v)} is not a label name"
      nil
    end

    # Binds the pending call arguments to label s's parameters (defaults
    # are evaluated now, as Ren'Py does), remembering what each name held
    # so the frame's return puts it back.
    def bind_params(s)
      args = @call_args
      @call_args = nil
      if s.who.nil?
        $stderr.puts "[RENPY] label #{s.text} takes no arguments; call arguments dropped" unless args.nil?
        return
      end
      pos, kw = args || [[], {}]
      pos = pos.dup
      kw = kw.dup
      bound = []
      # Past a bare * or *args, only a keyword sets a parameter; the names
      # before a / are only set by position.
      by_name = false
      params = Renpy.split_args(s.who)
      slash = params.index("/") || -1
      params.each_with_index do |p, i|
        next if p == "/"
        if p.start_with?("**")
          bound.push(bind_param(p[2..], kw))
          kw = {}
        elsif p.start_with?("*")
          by_name = true
          next if p == "*"
          bound.push(bind_param(p[1..], pos))
          pos = []
        elsif (m = p.match(/\A([A-Za-z_]\w*)\s*(?:=(.*))?\z/m))
          name = m[1]
          if !by_name && !pos.empty?
            v = pos.shift
          elsif kw.key?(name) && i > slash
            v = kw.delete(name)
          elsif !m[2].nil?
            v = Renpy::Expr.value(m[2], @store)
          else
            $stderr.puts "[RENPY] label #{s.text}: no value for parameter #{name}; None"
            v = nil
          end
          bound.push(bind_param(name, v))
        else
          $stderr.puts "[RENPY] label #{s.text}: parameter #{p} not read"
        end
      end
      $stderr.puts "[RENPY] label #{s.text}: unexpected arguments dropped" unless pos.empty? && kw.empty?
      $stderr.puts "[RENPY-LABEL] #{s.text}(#{bound.join(', ')})"
    end

    def bind_param(name, v)
      frame = @call_scopes.last
      frame[name] = @store.key?(name) ? [true, @store[name]] : [false, nil] unless frame.nil? || frame.key?(name)
      @store[name] = v
      @constants.delete(name)
      "#{name}=#{Renpy::Expr.repr(v)}"
    end

    def restore_scope(frame)
      return if frame.nil? || frame.empty?
      frame.each do |name, saved|
        if saved[0]
          @store[name] = saved[1]
        else
          @store.delete(name)
        end
      end
      $stderr.puts "[RENPY-LABEL] return restores #{frame.keys.join(', ')}"
      collect_gens("dropped")
    end

    # A say directly inside the menu, before its choices, shows with them
    # (Ren'Py's menu caption); it does not wait for a confirm of its own.
    # An NVL menu's caption goes on the NVL page.
    def show_caption(menu_idx, nvl = false)
      j = menu_idx + 1
      while j < @stmts.size && @stmts[j].indent > @stmts[menu_idx].indent && @stmts[j].kind != :choice
        s = @stmts[j]
        if s.kind == :say && @owner[j] == menu_idx
          s = translated_say(s)
          ch = speaker_of(s.who)
          ch = ch.merge(kind: "nvl") if nvl && ch[:kind] == "adv"
          show_say(ch, Renpy.interpolate(s.text, @store))
          @waiting = false
          $stderr.puts "[RENPY-MENU] caption: #{s.text}"
          return
        end
        j += 1
      end
    end

    def hide_caption
      @say.visible = false
      @side.visible = false unless @side.nil?
    end

    # The side image of a Character(image="tag") (side_image_for picks it by
    # the tag's attributes), at the say window's left above it.
    def draw_side(ch)
      tag = ch[:image]
      name = tag.nil? ? nil : side_image_for(tag)
      if name.nil?
        @side.visible = false unless @side.nil?
        return
      end
      if name != @side_name
        got = @side_bad[name] ? nil : image_bitmap(name, "side")
        if got.nil?
          @side_bad[name] = true
          @side.visible = false unless @side.nil?
          return
        end
        bmp = got[0]
        @side ||= RGSS::Sprite.new
        @side.z = TRANSITION_Z - 1
        @side.bitmap = bmp
        @side_name = name
        $stderr.puts "[RENPY-SIDE] #{tag} -> #{name}"
      end
      # The say screen's SideImage sits at the screen's left edge.
      @side.x = @say_geo.nil? ? @say.x : 0
      @side.y = RGSS::Graphics.height - @side.bitmap.height
      @side.visible = true
    end

    # [bitmap, save rel, spec] for an image name, or nil after logging. A
    # plain file saves as its path; anything else as "image:<name>",
    # rebuilt by load_rel.
    def image_bitmap(name, what)
      spec = Renpy.image_spec(@project, name)
      if spec.nil?
        $stderr.puts "[RENPY] #{what}: no image for #{name.inspect}"
        return nil
      end
      bad = Renpy.image_unsupported(spec)
      unless bad.nil?
        $stderr.puts "[RENPY] #{what}: #{name.inspect}: #{bad} not supported; not drawn"
        return nil
      end
      if spec[0] == :file
        rel = spec[1]
      else
        rel = "image:#{name}"
        $stderr.puts "[RENPY-IMAGE] #{name}: #{Renpy.describe_image(spec)}"
        ignored = spec[0] == :transform ? spec[3] : []
        $stderr.puts "[RENPY] #{what}: #{name.inspect}: Transform #{ignored.join(', ')} ignored" unless ignored.empty?
      end
      [build_image(spec, RGSS::Graphics.width, RGSS::Graphics.height), rel, spec]
    rescue StandardError => e
      $stderr.puts "[RENPY] #{what}: #{name.inspect} failed to load: #{e.message}"
      nil
    end

    # A saved image's [bitmap, spec]; spec only for a displayable object,
    # which is the one the save kept under its tag (note_widget), with its
    # attributes, when the image still makes one of that class.
    def restored_image(tag, rel)
      spec = rel.start_with?("image:") ? Renpy.image_spec(@project, rel[6..]) : nil
      return [load_rel(rel), nil] if spec.nil? || spec[0] != :python
      kept = (@store["_shown_widgets"] || {})[tag.inspect]
      if kept.is_a?(Renpy::PyInstance) && spec[1].is_a?(Renpy::PyInstance) && kept.cls.name == spec[1].cls.name
        spec = [:python, kept]
        $stderr.puts "[RENPY-RESTORE] #{tag}: the #{kept.cls.name} it showed, as saved"
      end
      [build_image(spec, RGSS::Graphics.width, RGSS::Graphics.height), spec]
    end

    def load_rel(rel)
      return RGSS::Bitmap.new(File.join(@project.dir, rel)) unless rel.start_with?("image:")
      got = image_bitmap(rel[6..], "restore")
      raise Renpy::Error, "#{rel} not rebuilt" if got.nil?
      got[0]
    end

    # Draws a Renpy.image_spec; a Solid fills the w x h area it is given
    # (the screen, or the enclosing Composite).
    def build_image(spec, w, h)
      case spec[0]
      when :file
        RGSS::Bitmap.new(File.join(@project.dir, spec[1]))
      when :solid
        w, h = Renpy.solid_box(spec, w, h)
        b = RGSS::Bitmap.new(w, h)
        b.fill_rect(0, 0, w, h, parse_color(spec[1]))
        b
      when :composite
        b = RGSS::Bitmap.new(spec[1], spec[2])
        spec[3].each do |x, y, child|
          c = build_image(child, spec[1], spec[2])
          b.blt(x, y, c, RGSS::Rect.new(0, 0, c.width, c.height))
          c.dispose
        end
        b
      when :scale
        resample(build_image(spec[1], w, h), spec[2], spec[3], 255)
      when :flip
        flip_image(build_image(spec[1], w, h), spec[2], spec[3])
      when :layers
        build_layers(spec, w, h)
      when :atl, :place
        build_image(spec[0] == :atl ? spec[3] : spec[1], w, h)
      when :movie
        movie_bitmap(spec, w, h)
      when :python
        widget_bitmap(spec[1], w, h)
      when :pattern
        pattern_bitmap(spec[1])
      else # :transform
        c = build_image(spec[1], w, h)
        pr = spec[2]
        c = crop_bitmap(c, pr["crop"]) unless pr["crop"].nil?
        unless pr["matrixcolor"].nil? && pr["blur"].to_f <= 0
          out = RGSS::Bitmap.new(c.width, c.height)
          recolour(out, c, [pr["matrixcolor"], pr["blur"].to_f, nil])
          c.dispose
          c = out
        end
        zx = (pr["zoom"] || 1.0) * (pr["xzoom"] || 1.0)
        zy = (pr["zoom"] || 1.0) * (pr["yzoom"] || 1.0)
        alpha = pr["alpha"] || 1.0
        alpha = 0.0 if alpha < 0
        alpha = 1.0 if alpha > 1
        if zx != 1.0 || zy != 1.0 || alpha < 1.0
          c = resample(c, (c.width * zx.abs).round, (c.height * zy.abs).round, (alpha * 255).round)
        end
        zx < 0 || zy < 0 ? flip_image(c, zx < 0, zy < 0) : c
      end
    end

    # src stretched to w x h at opacity, src disposed.
    def resample(src, w, h, opacity)
      w = 1 if w < 1
      h = 1 if h < 1
      out = src
      if w != src.width || h != src.height
        out = RenpyVN.scale_onto(RGSS::Bitmap.new(w, h), src, w, h, Renpy::Expr.truthy?(@store["config.nearest_neighbor"]))
        src.dispose
      end
      return out if opacity >= 255
      faded = RGSS::Bitmap.new(w, h)
      faded.blt(0, 0, out, RGSS::Rect.new(0, 0, w, h), opacity)
      out.dispose
      faded
    end

    # Mirrors src a column (row) at a time: Bitmap has no flipped blit.
    def flip_image(src, horiz, vert)
      w = src.width
      h = src.height
      if horiz
        out = RGSS::Bitmap.new(w, h)
        w.times { |x| out.blt(w - 1 - x, 0, src, RGSS::Rect.new(x, 0, 1, h)) }
        src.dispose
        src = out
      end
      if vert
        out = RGSS::Bitmap.new(w, h)
        h.times { |y| out.blt(0, h - 1 - y, src, RGSS::Rect.new(0, y, w, 1)) }
        src.dispose
        src = out
      end
      src
    end

    # [image name, tag] of a show or scene line. `expression SRC [as tag]`
    # shows what SRC gives: an image's name or file, or a displayable, whose
    # tag without `as` is the source itself.
    def shown_parts(desc)
      expr = Renpy.show_expression(desc)
      return Renpy.show_parts(desc) if expr.nil?
      src, tag = expr
      v = Renpy::Expr.value(src, @store)
      return ["", nil] if v.nil?
      name = v.is_a?(String) ? v : "expression #{src}"
      [name, tag || (v.is_a?(String) ? v.split[0] : src)]
    end

    # One of Ren'Py's own dissolve tiles (Renpy.pattern_level).
    def pattern_bitmap(kind)
      n = Renpy::TILE_SIZE
      b = RGSS::Bitmap.new(n, n)
      n.times do |x|
        (kind == "blinds" ? 1 : n).times do |y|
          v = Renpy.pattern_level(kind, x, y)
          b.fill_rect(x, y, 1, kind == "blinds" ? n : 1, RGSS::Color.new(v, v, v, 255))
        end
      end
      b
    end

    # A Fade's widget over its plate.
    def cover_with(b, src)
      spec = Renpy.displayable_spec(@project, src, 0)
      return $stderr.puts("[RENPY-WITH] Fade widget #{src}: not drawable") unless Renpy.image_unsupported(spec).nil?
      art = build_image(spec, b.width, b.height)
      b.blt(0, 0, art, RGSS::Rect.new(0, 0, art.width, art.height))
      art.dispose
    rescue StandardError => e
      $stderr.puts "[RENPY-WITH] Fade widget #{src} failed to load: #{e.message}"
    end

    # A shown Transform's own xalign/yalign place it when no `at` does.
    def place_by_image(tag, spr, spec)
      return unless spec[0] == :transform && @shown_at[tag] == "default"
      xa = spec[2]["xalign"]
      ya = spec[2]["yalign"]
      return if xa.nil? && ya.nil?
      b = spr.bitmap
      pw, ph = placed_size(tag, b)
      x = xa.nil? ? nil : ((RGSS::Graphics.width - pw) * xa + (pw - b.width) / 2.0).round
      y = ya.nil? ? nil : ((RGSS::Graphics.height - ph) * ya + (ph - b.height) / 2.0).round
      spr.x = x unless x.nil?
      spr.y = y unless y.nil?
      $stderr.puts "[RENPY-AT] #{tag} image align #{x.nil? ? 'x' : x},#{y.nil? ? 'y' : y}"
    end

    def set_background(desc)
      name, _tag = shown_parts(desc.to_s)
      if @project.transforms.key?("image #{name}")
        blank_background
        return show_sprite(desc)
      end
      $stderr.puts "[RENPY] scene: #{desc}"
      @widgets.delete(:bg) unless @widgets.nil?
      if name.empty?
        blank_background
        $stderr.puts "[RENPY] scene: cleared layer, no image"
        return
      end
      art, rel, spec = image_bitmap(name, "scene")
      return if art.nil?
      begin
        full = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
        if spec[0] == :python
          put_on_screen(full, spec[1], Renpy::PyLib.new_render(art.width, art.height, bitmap: art))
        else
          full.stretch_blt(RGSS::Rect.new(0, 0, full.width, full.height),
                           art, RGSS::Rect.new(0, 0, art.width, art.height))
        end
        @bg.bitmap = full
        note_widget(:bg, spec, @bg)
        @bg_rel = rel
        $stderr.puts "[RENPY-BG] #{name} -> #{rel}"
        Renpy::Seen.mark("images", name)
      rescue StandardError => e
        $stderr.puts "[RENPY] scene: #{rel.inspect} failed to load: #{e.class}"
      end
    end

    def blank_background
      return if @bg_rel.nil?
      @widgets.delete(:bg) unless @widgets.nil?
      @bg.bitmap = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
      @bg_rel = nil
    end

    # Layer displayables, one sprite per image tag: showing the same tag again
    # replaces it in place, like the real engine. Sprites sit above the
    # background in show order. A name that resolves to nothing (or whose art
    # fails to load) logs and leaves the layer alone.
    def show_sprite(desc, atl_key = nil)
      name, tag = shown_parts(desc.to_s)
      if name.empty?
        $stderr.puts "[RENPY] show: empty image name"
        return
      end
      key = layer_key(tag, desc.to_s)
      name = show_name(name, tag, key)
      tag = key
      return if name.nil?
      art, rel, spec = image_bitmap(name, "show")
      return if art.nil?
      begin
        spr = @shown[tag]
        shown = !spr.nil?
        was = shown ? spr.bitmap : nil
        drop_hiding(tag)
        # A re-show with no `at` or block keeps a running ATL going, as
        # Ren'Py keeps the transform's state across an image change.
        # An image's own ATL starts and ends with it.
        keep = @atl.key?(tag) && atl_key.nil? && Renpy.show_at(desc.to_s).empty? &&
               own_steps(rel).nil? && own_steps(@shown_rel[tag]).nil?
        if !shown || (!keep && hold_outgoing(tag, spr, @atl[tag], "replaced"))
          z = shown ? spr.z : layer_base(key_layer(tag)) + 10 + @shown.size
          spr = layer_sprite(tag)
          spr.z = z
          @shown[tag] = spr
        end
        layer_order(desc.to_s, spr, key_layer(tag))
        spr.bitmap = art
        note_shown(tag, name, rel, spec, spr)
        old_rel = @shown_rel[tag]
        @shown_rel[tag] = rel
        prev = @shown_at[tag]
        # A built-in position named inside an ATL transform or a show block
        # is where that ATL starts.
        base = Renpy.show_at(desc.to_s).take_while { |n| Renpy::TRANSFORMS.key?(n) }.last
        kept = keep || !shown ? [] : kept_state(prev, @atl[tag], was, own_steps(old_rel))
        @shown_at[tag] = pick_transform(desc.to_s, prev, atl_key)
        unless keep
          base.nil? ? @shown_from.delete(tag) : @shown_from[tag] = base
          kept.empty? ? @shown_kept.delete(tag) : @shown_kept[tag] = kept
        end
        $stderr.puts "[RENPY-SHOW] #{name} -> #{rel}"
        Renpy::Seen.mark("images", name)
        position_sprite(tag, spr, shown ? "replace" : "show") unless keep
        place_by_image(tag, spr, spec)
        place_widget(tag, spr, spec) unless keep
      rescue StandardError => e
        $stderr.puts "[RENPY] show: #{rel.inspect} failed to load: #{e.class}"
      end
    end

    # `zorder N` stacks the image by N (later shows above earlier ones of the
    # same N); `behind a, b` puts it just under the lowest of those tags.
    def layer_order(desc, spr, layer)
      words = desc.split
      cut = words.index { |w| Renpy::SHOW_PROPS.include?(w) }
      return if cut.nil?
      zi = words[cut..].index("zorder")
      zo = zi.nil? ? nil : words[cut + zi + 1].to_s
      if !zo.nil? && zo.match?(/\A-?\d+\z/)
        spr.z = layer_base(layer) + [10 + zo.to_i * 100 + @shown.size, 1].max
        $stderr.puts "[RENPY-SHOW] zorder #{zo}"
      end
      bi = words[cut..].index("behind")
      return if bi.nil?
      rest = words[(cut + bi + 1)..]
      stop = rest.index { |w| Renpy::SHOW_PROPS.include?(w) } || rest.size
      under = rest[0...stop].join(" ").split(",").map { |t| @shown[layer == "master" ? t.strip : "#{t.strip} onlayer #{layer}"] }.compact.map { |o| o.z }.min
      return if under.nil?
      spr.z = under - 1
      $stderr.puts "[RENPY-SHOW] behind #{rest[0...stop].join(' ')}"
    end

    # What a show leaves its tag under: the transforms of its `at` clause and
    # its ATL block, listed innermost first, else the last built-in one; with
    # neither, the tag's previous one, else default.
    def pick_transform(desc, prev, atl_key = nil)
      names = Renpy.show_at(desc)
      block = @project.transforms.key?(atl_key)
      return prev || "default" if names.empty? && !block
      known, unknown = names.partition { |n| transform_known?(n) }
      unknown.each { |n| $stderr.puts "[RENPY] at: unknown transform #{n.inspect}; not applied" }
      # The caller starts the first ATL one from a built-in one's place.
      moving = known.drop_while { |n| Renpy::TRANSFORMS.key?(n) }
      moving.push(atl_key) if block
      moving.empty? ? known.last || "default" : moving.join(", ")
    end

    # @shown_kept without what a save cannot hold.
    def kept_rows
      @shown_kept.map do |tag, layers|
        [tag, layers.map { |k| k.select { |p, v| Renpy.slot_var?("#{tag} transform #{p}", v) } }]
      end
    end

    # What the transforms a tag is shown under now hand to the next ones, the
    # outermost first (ATL#kept). own: the innermost is the image's, which
    # keeps its state to itself.
    def kept_state(at, player, bmp, own)
      if player.is_a?(Renpy::Nest)
        return own.nil? ? player.kept : player.kept[0...-1]
      end
      if own.nil? && !player.nil?
        return [player.kept(Renpy::Nest.around(nil, player, bmp.width, bmp.height))]
      end
      Renpy::TRANSFORMS.key?(at) ? [Renpy::ATL.kept_place(at, RGSS::Graphics.width, RGSS::Graphics.height)] : []
    end

    # player, new for tag, with what the tag's last transforms hand on, and
    # started from the built-in position named inside it.
    def start_kept(tag, player)
      layers = player.is_a?(Renpy::Nest) ? player.players : [player]
      own = !own_steps(@shown_rel[tag]).nil?
      if own && layers.size == 1
        layers[0].take(Renpy::ATL.kept_place(@shown_from[tag] || "default", RGSS::Graphics.width, RGSS::Graphics.height), true)
        return player
      end
      layers = layers[1..] if own
      (@shown_kept[tag] || []).each_with_index { |k, i| layers[-1 - i].take(k) if i < layers.size }
      from = @shown_from[tag]
      layers[0].take(Renpy::ATL.kept_place(from, RGSS::Graphics.width, RGSS::Graphics.height), true) if Renpy::TRANSFORMS.key?(from)
      player
    end

    # Moves the tag's sprite to where its (known) transform puts its bitmap,
    # or starts its ATL. Without a position of its own that is the top left
    # corner, or where the tag was: only a plain show is put at `default`.
    def position_sprite(tag, spr, event = "show")
      t = @shown_at[tag]
      b = spr.bitmap
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      @atl.delete(tag)
      drop_kids(spr)
      own = own_steps(@shown_rel[tag])
      # What the image before it turned the sprite by.
      spr.angle = 0 if (@turned || {})[tag].nil?
      # A built-in position leaves the rest as the transform before it set it.
      if !own.nil? || !Renpy::TRANSFORMS.key?(t) || (@shown_kept[tag] || []).any? { |k| !Renpy::ATL.only_place?(k) }
        label = t.include?(":") ? "#{tag} (show block)" : "#{tag} #{t}"
        names = @project.transforms.key?(t) ? [t] : Renpy.transform_names(t)
        unless own.nil?
          names = [own] + (t == "default" ? [] : names)
          $stderr.puts "[RENPY-ANIM] #{own[6..]}: #{@project.transforms[own].count { |i| i[0] == :child }} frames"
        end
        if names.size > 1
          player = start_kept(tag, nest_player(tag, names, w, h, b, event))
          player.base_rotate(@turned[tag][0], @turned[tag][1]) unless (@turned || {})[tag].nil?
          @atl[tag] = player
          apply_atl(spr, player.advance(0.0))
          $stderr.puts "[RENPY-AT] #{tag} #{t} #{spr.x},#{spr.y}"
          return
        end
        player = start_kept(tag, Renpy::ATL.new(layer_instrs(names[0]), label, w, h, b.width, b.height, "topleft", event))
        player.base_rotate(@turned[tag][0], @turned[tag][1]) unless (@turned || {})[tag].nil?
        @atl[tag] = player
        apply_atl(spr, player.advance(0.0))
        x, y = player.sprite
        $stderr.puts "[RENPY-AT] #{tag} #{label.split(' ', 2)[1]} #{x},#{y}"
        return
      end
      spr.zoom_x = 1.0
      spr.zoom_y = 1.0
      spr.opacity = 255
      x, y = place_turned(tag, t, b, w, h)
      spr.x = x
      spr.y = y
      $stderr.puts "[RENPY-AT] #{tag} #{t} #{x},#{y}"
    end

    def apply_atl(spr, player)
      return apply_nest(spr, player) if player.is_a?(Renpy::Nest)
      x, y, opacity, _, turned = player.sprite
      # The backend scales a sprite about its centre (RGSS._ignore_sprite_origin),
      # and player.sprite gives an unturned image's zoomed box.
      if turned.nil? && !spr.bitmap.nil?
        w, h = player.picture
        x += ((player.zoom_x - 1.0) * w / 2).round
        y += ((player.zoom_y - 1.0) * h / 2).round
      end
      spr.x = x
      spr.y = y
      spr.opacity = opacity
      spr.zoom_x = player.zoom_x
      spr.zoom_y = player.zoom_y
      spr.mirror = player.mirror?
      blend_sprite(spr, player)
      apply_atl_extra(spr, player)
    end

    def hide_sprite(desc)
      _, tag = Renpy.show_parts(desc.to_s)
      tag = layer_key(tag, desc.to_s)
      spr = @shown.delete(tag)
      @shown_rel.delete(tag)
      @shown_at.delete(tag)
      @shown_from.delete(tag)
      @shown_kept.delete(tag)
      player = @atl.delete(tag)
      forget_tag(tag)
      if spr.nil?
        $stderr.puts "[RENPY] hide: nothing showing for #{tag.inspect}"
      elsif hold_outgoing(tag, spr, player, "hide")
        $stderr.puts "[RENPY-HIDE] #{tag} (on hide plays first)"
      else
        spr.dispose
        $stderr.puts "[RENPY-HIDE] #{tag}"
      end
    end

    def drop_shown(key)
      spr = @shown.delete(key)
      drop_kids(spr)
      [@shown_rel, @shown_at, @shown_from, @shown_kept, @atl].each { |h| h.delete(key) }
      forget_tag(key)
      spr.dispose
    end

    def clear_shown
      @shown.each_value { |s| s.dispose }
      @shown = {}
      @shown_rel = {}
      @shown_at = {}
      @shown_from = {}
      @shown_kept = {}
      @atl = {}
      forget_scene
    end
  end
end
