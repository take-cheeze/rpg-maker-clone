# Player controls over runtime.rb's PlayScene: rollback, the history
# (backlog) window, skip and auto-forward, and renpy.input's text entry.
# Keys are RGSS buttons, since RGSS::Input has no raw keycodes: L (Q/PageUp)
# or the wheel up rolls back, the wheel down advances, R (W/PageDown) opens
# the history, holding CTRL skips, A (the C key) toggles auto-forward.
module Renpy
  # Ren'Py's auto-forward defaults (config.afm_characters/afm_bonus and the
  # afm_time preference, in seconds): a line waits (chars + bonus) / chars *
  # time, so 15s per 250 characters plus a fixed 1.5s.
  AFM_CHARACTERS = 250
  AFM_BONUS = 25
  AFM_TIME = 15

  # A python call running MainMenu or Quit -- `MainMenu(...)()`,
  # `renpy.run(Quit(...))` -- as [name, argument sources], else nil.
  def self.menu_action_call(text)
    m = text.match(/\A(MainMenu|Quit)\((.*)\)\(\)\z/m) || text.match(/\Arenpy\.run\(\s*(MainMenu|Quit)\((.*)\)\s*\)\z/m)
    m.nil? ? nil : [m[1], split_args(m[2])]
  end

  # Frames (60 a second) auto-forward waits on a line at afm_time seconds;
  # tags and markers do not count as characters.
  def self.auto_forward_frames(text, time = AFM_TIME)
    chars = 0
    expand_text(text.to_s).each { |seg| chars += seg[0].size if seg[1].is_a?(Hash) }
    ((chars + AFM_BONUS) * time * 60 / AFM_CHARACTERS).to_i
  end

  # A run's characters per second: {cps=N} replaces the base speed,
  # {cps=*N} scales it; 0 is instant (Ren'Py's text_cps default).
  def self.run_cps(st, base)
    cps = st[:cps].nil? ? base : st[:cps]
    st[:cps_mult].nil? ? cps : cps * st[:cps_mult]
  end

  # A page's rows cut to what `frames` of typing reveals: [rows, chars
  # shown, done]. Runs whose :tw is `stage` cost 60 / :tw_cps frames a
  # character; the rest are free but still appear in order.
  def self.reveal_rows(rows, stage, frames)
    out = []
    t = 0.0
    n = 0
    rows.each do |row|
      cut = []
      out.push(cut)
      row.each do |str, st|
        if st[:tw] == stage
          per = 60.0 / st[:tw_cps]
          k = ((frames - t) / per).floor
          if k < str.size
            cut.push([str[0, k], st]) if k > 0
            return [out, n + k, false]
          end
          t += per * str.size
        end
        cut.push([str, st])
        n += str.size
      end
    end
    [out, n, true]
  end
end

class RenpyVN
  # This frame's caret keys for a text entry (Renpy::TextEntry#key). Up and
  # Down only move within a multiline entry, so elsewhere they keep focus.
  def self.caret_keys(multiline)
    out = []
    ctrl = RGSS::Input.press?(RGSS::Input::CTRL)
    out.push(ctrl ? :word_left : :left) if RGSS::Input.trigger?(RGSS::Input::LEFT) || RGSS::Input.repeat?(RGSS::Input::LEFT)
    out.push(ctrl ? :word_right : :right) if RGSS::Input.trigger?(RGSS::Input::RIGHT) || RGSS::Input.repeat?(RGSS::Input::RIGHT)
    out.push(:home) if RGSS::Input.trigger?(RGSS::Input::HOME)
    out.push(:end) if RGSS::Input.trigger?(RGSS::Input::END_KEY)
    out.push(:delete) if RGSS::Input.trigger?(RGSS::Input::DELETE) || RGSS::Input.repeat?(RGSS::Input::DELETE)
    return out unless multiline
    out.push(:up) if RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)
    out.push(:down) if RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)
    out
  end

  # Whether a text entry's caret shows t frames after its last edit, as
  # Ren'Py's CaretBlink: on for one config.input_caret_blink period (1.0 s;
  # False keeps it steady), then off and on each half period.
  def self.caret_shown?(store, t)
    blink = store["config.input_caret_blink"]
    blink = 1.0 if blink.nil? || blink == true
    return true unless blink.is_a?(Numeric) && blink > 0
    half = (blink / 2.0 / Renpy::ATL::FRAME).round
    half = 1 if half < 1
    t < 2 * half || (t / half) % 2 == 1
  end

  class PlayScene
    # Ren'Py keeps 128 rollback steps by default; 64 bounds the store reprs.
    ROLLBACK_MAX = 64
    # config.history_length.
    HISTORY_MAX = 250
    # A held skip confirms every this many frames, so lines still flash by.
    SKIP_FRAMES = 2
    HISTORY_Z = 300
    # Rows a multiline renpy.input box shows.
    TEXT_INPUT_ROWS = 4

    private

    def init_controls
      @rollback = []
      # [name, color, text] per shown line; @history_count counts every line
      # ever added, so a rollback can drop the right ones after trimming.
      @history = []
      @history_count = 0
      @history_win = nil
      @history_top = 0
      @auto = false
      @auto_wait = nil
      @auto_text = ""
      @skip_wait = 0
      # The page being typed out (nil: none), frames spent on it and the
      # character count last drawn.
      @reveal_page = nil
      @reveal_t = 0
      @reveal_n = 0
      # Where the typed text draws: :say, :nvl (the page's last line) or
      # :center.
      @reveal_mode = :say
      # The open preferences screen; the shown line's seen-before flag and
      # the seen-lines table (read at the first line).
      @prefs = nil
      @line_seen = false
      @seen = nil
      # renpy.input's open entry: [prompt, Renpy::TextEntry, window].
      @text_input = nil
      # The open yes/no prompt (ask_confirm) and the ctc shown (sync_ctc).
      @confirm = nil
      @ctc_key = nil
      @ctc_view = nil
      @ctc_spr = nil
      @shown_page = nil
      # Generators outliving their block, rechecked as values drop.
      @py_heap = Renpy::PyHeap.new(lambda { py_roots })
      init_audio
    end

    # Every Python value the scene holds: the store (persistent fields
    # included) and, outside it, the screens' parameters and scopes, a
    # pending call's arguments, the label scopes calls saved and the
    # rollback snapshots.
    def py_roots
      views = [@screen_call, @choice_view] + @screens_shown.values + (@overlays || [])
      [@store, views.compact.map { |v| v.py_roots }, @call_args, @call_scopes, @rollback.map { |r| r["vars"] }]
    end

    # Closes the generators nothing reaches any more (why: logged).
    def collect_gens(why)
      @py_heap.collect([], why)
    end

    # Deep copies of the variables a rollback or save brings back.
    def live_vars
      vars = []
      memo = {}
      @store.each do |name, v|
        vars.push([name, Renpy::Python.snapshot(v, memo)]) unless @constants[name] || Renpy.unrolled?(name)
      end
      vars
    end

    # Called at every say and menu before it shows: the state to come back
    # to is the one that produced this interaction. Same fields as
    # save_state's slot (parse_save's shape), held in memory; vars are deep
    # copies ("live"), not dump text, so objects, functions and shared
    # references survive and later mutation leaves the snapshot alone.
    def record_interaction(ch, raw, extending = false)
      vars = live_vars
      @rollback.push({ "pc" => @pc, "call" => @call_stack.dup, "bg" => @bg_rel, "shown" => @shown_rel.to_a,
                       "z" => @shown.transform_values(&:z),
                       "at" => @shown_at.to_a, "from" => @shown_from.to_a, "kept" => @shown_kept.to_a, "vars" => vars, "live" => true, "nvl" => @nvl_lines.dup, "nvl_on" => @nvl_on,
                       "last_say" => @last_say, "history" => @history_count, "scope" => scope_entries,
                       "music" => music_state, "chans" => channel_state, "voice" => @voice_next, "screens" => screen_state,
                       "layers" => layer_rows })
      @rollback.shift while @rollback.size > ROLLBACK_MAX
      @auto_wait = nil
      return if ch.nil?
      @seen = Renpy.load_seen(@project.dir) if @seen.nil?
      @line_seen = Renpy.mark_seen(@project.dir, @seen, @pc)
      text = "#{ch[:what_prefix]}#{raw}#{ch[:what_suffix]}"
      @auto_text = text
      # An extend line replaces the line it continues, as Ren'Py's history does.
      if extending && !@history.empty?
        @history[@history.size - 1] = [ch[:name], ch[:color], text]
        return
      end
      @history.push([ch[:name], ch[:color], text])
      @history_count += 1
      @history.shift while @history.size > HISTORY_MAX
    end

    # True when a control took this frame's input. Runs only at a say or a
    # menu; transitions, the save picker and called screens come first.
    def update_controls
      unless @prefs.nil?
        update_prefs
        return true
      end
      if @history_win
        update_history
        return true
      end
      return false unless @waiting || @choices_win
      return true if update_wheel
      if RGSS::Input.trigger?(RGSS::Input::L)
        roll_back
        return true
      elsif RGSS::Input.trigger?(RGSS::Input::R)
        open_history
        return true
      elsif RGSS::Input.trigger?(RGSS::Input::A)
        @auto = !@auto
        @auto_wait = nil
        $stderr.puts "[RENPY-AUTO] #{@auto ? 'on' : 'off'}"
        return true
      end
      return false unless @waiting
      return true if rollback_side_click
      auto_click_ends
      if (RGSS::Input.press?(RGSS::Input::CTRL) || @skip_on) && skip_stops?
        @skip_on = false
      elsif RGSS::Input.press?(RGSS::Input::CTRL) || @skip_on
        @skip_wait -= 1
        if @skip_wait <= 0
          @skip_wait = SKIP_FRAMES
          $stderr.puts "[RENPY-SKIP] pc=#{@pc}"
          # Skipping shows text at once; a {nw} line may already have moved on.
          finish_reveal
          confirm_say if @waiting
        end
        return true
      end
      # A fresh hold confirms on its first frame.
      @skip_wait = 0
      # Auto-forward's timer starts once the line is typed out.
      return false if !@auto || revealing?
      return false if voice_holds_auto?
      @auto_wait = Renpy.auto_forward_frames(@auto_text, Renpy.pref_afm_time(@store)) if @auto_wait.nil?
      @auto_wait -= 1
      return false if @auto_wait > 0
      @auto_wait = nil
      confirm_say
      true
    end

    # Restores the interaction before the current one and shows it again;
    # its replay re-records it. Rolling forward is not kept. Sound effects
    # are not replayed.
    def roll_back
      if @rollback.size < 2
        $stderr.puts "[RENPY-ROLLBACK] nothing earlier to roll back to"
        return
      end
      @rollback.pop
      st = @rollback.pop
      drop_line
      drop_python("rollback")
      clear_shown
      if st["bg"] == @bg_rel
        # Unchanged: keep the stretched bitmap instead of reloading it.
        st = st.dup
        st["bg"] = nil
      elsif st["bg"].nil?
        blank_background
      end
      (@history_count - st["history"]).times { @history.pop unless @history.empty? }
      @history_count = st["history"]
      @nvl_lines = st["nvl"].dup
      @nvl_on = st["nvl_on"]
      @nvl.visible = false
      @last_say = st["last_say"]
      # The store is rebuilt the way loading a slot does: defines and init
      # python, then the snapshot's vars over them.
      kept = Renpy.unrolled_entries(@store)
      init_store
      restore_state(st)
      kept.each { |name, v| @store[name] = v }
      # The line's pending voice plays again as it is re-shown.
      @voice_next = st["voice"]
      restore_screens(st["screens"])
      @screens_shown.each_value { |v| v.refresh(@store) }
      $stderr.puts "[RENPY-ROLLBACK] pc=#{@pc} steps=#{@rollback.size}"
      @rolling_back = true
      advance
      @rolling_back = false
    end

    # The shown screens as [name, positional, keyword] rows; a notice is
    # gone by the time it would come back.
    def screen_state
      @screens_shown.keys.reject { |n| n == "notify" }.map { |n| [n] + ((@screen_args || {})[n] || [[], {}]) }
    end

    # Shown screens back to such rows; a re-shown screen starts over from
    # the restored store.
    def restore_screens(rows)
      names = rows.map { |r| r[0] }
      (@screens_shown.keys - names).each { |name| hide_screen(name) }
      rows.each { |name, pos, kw| show_screen(name, nil, [pos, kw]) unless @screens_shown.key?(name) }
    end

    # Label-parameter scopes (bind_params) as [frame, name, repr] rows; a
    # nil repr is a name the call found unset. Saves and rollback share it.
    def scope_entries(refs = nil)
      out = []
      @call_scopes.each_with_index do |frame, i|
        frame.each do |name, saved|
          if !saved[0]
            out.push([i, name, nil])
          elsif Renpy.slot_var?(name, saved[1])
            out.push([i, name, Renpy::Expr.dump(saved[1], refs)])
          else
            $stderr.puts "[RENPY] scope #{name}: a function value is not kept; return leaves it bound"
          end
        end
      end
      out
    end

    # One empty scope per call frame (what an older save gets), then the
    # rows that state kept.
    def restore_scopes(rows, memo = {})
      @call_scopes = @call_stack.map { {} }
      rows.each do |i, name, repr|
        frame = @call_scopes[i]
        if frame.nil?
          $stderr.puts "[RENPY] scope #{name}: frame #{i} past the call stack; dropped"
          next
        end
        frame[name] = repr.nil? ? [false, nil] : [true, Renpy::Expr.load(repr, @store, memo)]
      end
    end

    # Typewriter text: a say's base speed is the speaker's what_slow_cps,
    # else preferences.text_cps, else config.default_text_cps, else instant.
    def text_cps(ch)
      return ch[:slow_cps] unless ch[:slow_cps].nil?
      Renpy.pref_text_cps(@store).to_f
    end

    # A stage's runs tagged with their speed for reveal_rows; runs before
    # {fast} and instant ones stay as they are.
    def type_runs(runs)
      base = text_cps(@say_ch)
      runs.map do |r|
        cps = r[1][:fast] ? 0 : Renpy.run_cps(r[1], base)
        next r unless cps > 0
        st = r[1].dup
        st[:tw] = @say_stage
        st[:tw_cps] = cps
        [r[0], st]
      end
    end

    def revealing?
      !@reveal_page.nil?
    end

    # Draws a say page, typed out over the next frames when it holds runs
    # of the current stage with a speed.
    def begin_reveal(page)
      @reveal_page = page
      @shown_page = page
      @reveal_t = 0
      @reveal_n = -1
      draw_reveal
      $stderr.puts "[RENPY-CPS] typing stage #{@say_stage}" if revealing?
    end

    def tick_reveal
      @reveal_t += 1
      draw_reveal
    end

    # Typed rows drawn where the line shows.
    def draw_reveal_rows(rows, log)
      case @reveal_mode
      when :nvl then redraw_nvl(rows, log)
      when :center then draw_centered(rows)
      else draw_say_page(rows, log)
      end
    end

    def draw_reveal
      rows, n, done = Renpy.reveal_rows(@reveal_page, @say_stage, @reveal_t)
      draw_reveal_rows(rows, @reveal_t == 0) if n != @reveal_n
      @reveal_n = n
      return unless done
      $stderr.puts "[RENPY-CPS] typed in #{@reveal_t} frames" if @reveal_t > 0
      reveal_done
    end

    # Shows the rest of the page at once; false when nothing was typing.
    def finish_reveal
      return false unless revealing?
      draw_reveal_rows(@reveal_page, false)
      $stderr.puts "[RENPY-CPS] shown at once at frame #{@reveal_t}"
      reveal_done
      true
    end

    def reveal_done
      @reveal_page = nil
      finish_say(true) if @waiting && nowait_due?
    end

    CTC_Z = 160

    # The click-to-continue indicator follows the line each frame: up once
    # the shown page or stage is typed out and waits for a click, gone
    # otherwise. The game's `screen ctc` (Ren'Py shows it whenever it
    # exists) takes the Character's ctc as its argument.
    def sync_ctc
      key = ctc_wanted
      return if key == @ctc_key
      hide_ctc
      @ctc_key = key
      return if key.nil?
      kind = key[0]
      spec = ctc_spec(@say_ch || {}, kind)
      sc = @project.screens["ctc"]
      if !sc.nil?
        args = spec.nil? || spec[0] != :image ? [] : [spec[1]]
        @ctc_view = ScreenView.new(@project, sc, @store, false, [args, {}])
        @ctc_view.z = CTC_Z
        @ctc_view.refresh(@store)
        $stderr.puts "[RENPY-CTC] #{kind}: the game's ctc screen#{args.empty? ? '' : " (#{args[0]})"}"
      elsif !spec.nil?
        show_ctc_sprite(spec, kind)
      end
    end

    # [kind, stage, page, line] while a fully shown line waits for a click,
    # else nil. kind: :last at the line's end, :timed at a {w=N}/{p=N},
    # :pause at any other stop.
    def ctc_wanted
      return nil if !@waiting || revealing? || @say_stages.nil? || !@choices_win.nil? || !@screen_call.nil?
      return nil if @pausing || !@picker.nil? || !@text_input.nil? || !@confirm.nil?
      wait = @say_stages[@say_stage][1]
      more_pages = !@say_pages.nil? && @say_page + 1 < @say_pages.size
      kind = if more_pages || @say_stage + 1 < @say_stages.size
               wait.is_a?(Array) && !wait[1].nil? && !more_pages ? :timed : :pause
             else
               :last
             end
      [kind, @say_stage, @say_page, @last_say.object_id]
    end

    # Ren'Py's pick: ctc at the end, ctc_timedpause (else ctc_pause) at a
    # timed stop, ctc_pause at a click stop.
    def ctc_spec(ch, kind)
      case kind
      when :last then ch[:ctc]
      when :timed then ch[:ctc_timedpause] || ch[:ctc_pause]
      else ch[:ctc_pause]
      end
    end

    def hide_ctc
      @ctc_view.dispose unless @ctc_view.nil?
      @ctc_view = nil
      @ctc_spr.visible = false unless @ctc_spr.nil?
    end

    # The indicator as a sprite: an image, or Text("...") drawn in the
    # dialogue font. ctc_position "fixed" sits it at the window's bottom
    # right; "nestled" right after the text, on a new row when the row is
    # full; "nestled-close" stays on the last row.
    def show_ctc_sprite(spec, kind)
      b = ctc_bitmap(spec)
      return if b.nil?
      @ctc_spr ||= RGSS::Sprite.new(@viewport)
      @ctc_spr.bitmap = b
      @ctc_spr.z = CTC_Z
      pos = @say_ch[:ctc_position] || "nestled"
      unless %w[nestled nestled-close fixed].include?(pos)
        $stderr.puts "[RENPY-CTC] ctc_position #{pos.inspect}: not supported; nestled"
        pos = "nestled"
      end
      x, y = pos == "fixed" || @reveal_mode != :say ? ctc_fixed_at(b) : ctc_nestled_at(b, pos == "nestled-close")
      @ctc_spr.x = x
      @ctc_spr.y = y
      @ctc_spr.visible = true
      $stderr.puts "[RENPY-CTC] #{kind} #{spec[0]} #{spec[1].inspect} #{pos} at #{x},#{y}"
    end

    def ctc_bitmap(spec)
      @ctc_bitmaps ||= {}
      return @ctc_bitmaps[spec] if @ctc_bitmaps.key?(spec)
      if spec[0] == :text
        probe = RGSS::Bitmap.new(1, 1)
        apply_style(probe.font, {}, say_what_color(@say_ch))
        sz = probe.text_size(spec[1])
        b = RGSS::Bitmap.new([sz.width, 1].max, row_h)
        apply_style(b.font, {}, say_what_color(@say_ch))
        b.draw_text(0, 0, b.width, b.height, spec[1])
        probe.dispose
      else
        got = image_bitmap(spec[1], "ctc")
        b = got.nil? ? nil : got[0]
      end
      @ctc_bitmaps[spec] = b
    end

    # Bottom right inside the say window (the screen's, off the say window).
    def ctc_fixed_at(b)
      if @reveal_mode == :say
        [@say.x + @say.width - 16 - b.width, @say.y + @say.height - 16 - b.height]
      else
        [RGSS::Graphics.width - 16 - b.width, RGSS::Graphics.height - 16 - b.height]
      end
    end

    # Just past the last character of the shown page.
    def ctc_nestled_at(b, close)
      page = @shown_page || []
      ox, oy, w, align = say_text_origin
      rh = row_h
      row = page.empty? ? [] : page.last
      c = @say.contents
      rw = 0
      row.each do |run|
        apply_style(c.font, run[1], say_what_color(@say_ch))
        rw += c.text_size(run[0]).width
      end
      cx = ox + (align == 1 ? (w - rw) / 2 : (align == 2 ? w - rw : 0)) + rw
      cy = oy + [page.size - 1, 0].max * rh
      if !close && rw + b.width > w
        cx = ox
        cy += rh
      end
      [@say.x + 16 + cx, @say.y + 16 + cy + (rh - b.height) / 2]
    end

    # Where draw_say_page puts the dialogue rows in the window contents:
    # [x, y, width, align].
    def say_text_origin
      unless @say_geo.nil?
        wx, wy, wit = @say_geo[:what]
        return [wx, wy, wit.w, @say_geo[:align] || 0]
      end
      who = @say_ch[:name]
      [8, who.nil? || who.empty? ? 8 : 8 + row_h + 2, @say.contents.width - 16, 0]
    end

    # ---- Yes/no confirm (Ren'Py's layout.yesno_screen): the game's
    # `screen confirm(message, yes_action, no_action)`, else a built-in box.

    # Whether an action's confirm= (args: its argument sources) asks;
    # MainMenu and Quit ask by default in a game.
    def action_confirm?(args, scope)
      (args || []).each do |a|
        m = a.match(/\Aconfirm\s*=\s*(.*)\z/m)
        next if m.nil?
        v = Renpy::Expr.value(m[1], scope)
        return v.nil? || Renpy::Expr.truthy?(v)
      end
      true
    end

    # Asks layout.<what>; on_yes / on_no run on the answer. Returns whether
    # the prompt is up (the headless probe answers No at once).
    def ask_confirm(what, on_yes, on_no = nil)
      msg = Renpy::Expr.to_str(Renpy::Expr.lookup("layout.#{what}", @store))
      $stderr.puts "[RENPY-CONFIRM] layout.#{what}: #{msg.inspect}"
      ask_message(msg, on_yes, on_no)
    end

    def ask_message(msg, on_yes, on_no = nil)
      $stderr.puts "[RENPY-CONFIRM] prompt: #{msg.inspect}"
      if @probe
        # Not on_no: the caller goes on as if no prompt had been up.
        shown = @project.screens.key?("confirm") ? "the game's confirm screen" : "the built-in prompt"
        $stderr.puts "[RENPY-CONFIRM] probe answers No (#{shown})"
        return false
      end
      view = confirm_screen_view(msg)
      @confirm = { view: view, yes: on_yes, no: on_no, msg: msg, pick: 1, win: nil }
      draw_confirm if view.nil?
      true
    end

    def confirm_screen_view(msg)
      sc = @project.screens["confirm"]
      return nil if sc.nil?
      probs = Renpy.screen_problems(sc, @project.screens)
      unless probs.empty?
        $stderr.puts "[RENPY-CONFIRM] confirm screen not drawable (#{probs.join(', ')}); built-in prompt"
        return nil
      end
      kw = { "message" => msg, "yes_action" => Renpy::ScreenAction.new("Return(True)"),
             "no_action" => Renpy::ScreenAction.new("Return(False)") }
      view = ScreenView.new(@project, sc, @store, true, [[], kw], lambda { |src| PlayScene.runs?(src) })
      view.z = HISTORY_Z + 10
      view.refresh(@store)
      $stderr.puts "[RENPY-CONFIRM] the game's confirm screen"
      view
    end

    # The built-in prompt: the message, then Yes and No; the cursor starts
    # on No so a stray confirm does not leave the game.
    def draw_confirm
      c = @confirm
      lines = c[:msg].split("\n")
      if c[:win].nil?
        w = RGSS::Graphics.width * 2 / 3
        h = ROW_H * (lines.size + 1) + 48
        c[:win] = RenpyVN.text_window((RGSS::Graphics.width - w) / 2, (RGSS::Graphics.height - h) / 2, w, h)
        c[:win].z = HISTORY_Z + 10
      end
      b = c[:win].contents
      b.clear
      b.font.color = RGSS::Color.new(255, 255, 255, 255)
      lines.each_with_index { |l, i| b.draw_text(0, i * ROW_H, b.width, ROW_H, l, 1) }
      y = lines.size * ROW_H + 8
      half = b.width / 2
      b.fill_rect(c[:pick] * half + 8, y, half - 16, ROW_H, RGSS::Color.new(80, 80, 160, 200))
      b.draw_text(0, y, half, ROW_H, "Yes", 1)
      b.draw_text(half, y, half, ROW_H, "No", 1)
    end

    def update_confirm
      c = @confirm
      ans = nil
      if c[:view].nil?
        if RGSS::Input.trigger?(RGSS::Input::LEFT) || RGSS::Input.trigger?(RGSS::Input::RIGHT) ||
           RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.trigger?(RGSS::Input::DOWN)
          c[:pick] = 1 - c[:pick]
          draw_confirm
        elsif RGSS::Input.trigger?(RGSS::Input::C)
          ans = c[:pick] == 0
        elsif RGSS::Input.trigger?(RGSS::Input::B)
          ans = false
        end
      else
        it = c[:view].update
        if !it.nil? && !it.action.nil?
          name, args = Renpy.screen_actions(it.action).last
          ans = name == "Return" && !args.nil? && !args.empty? && Renpy::Expr.truthy?(Renpy::Expr.value(args[0], it.scope))
        elsif RGSS::Input.trigger?(RGSS::Input::B)
          ans = false
        end
      end
      return if ans.nil?
      c[:view].dispose unless c[:view].nil?
      c[:win].dispose unless c[:win].nil?
      @confirm = nil
      $stderr.puts "[RENPY-CONFIRM] #{ans ? 'Yes' : 'No'}"
      act = ans ? c[:yes] : c[:no]
      act.call unless act.nil?
    end

    # MainMenu(): back to the title, after a Yes when it confirms.
    def main_menu_action(args, scope)
      leave = lambda do
        drop_python("MainMenu()")
        leave_to_menu("MainMenu()")
      end
      force_autosave("autosave_on_quit")
      if action_confirm?(args, scope)
        ask_confirm("MAIN_MENU", leave)
      else
        leave.call
      end
    end

    # MainMenu(...)() / Quit(...)() / renpy.run(either) in a python block:
    # the block waits on the prompt and goes on past a No. True while it
    # waits.
    def python_menu_action(act, text, scope)
      name, args = act
      quit = name == "Quit"
      unless action_confirm?(args, scope)
        exit if quit
        @py_leave = [:restart, text]
        return true
      end
      yes = lambda do
        exit if quit
        drop_python(text)
        leave_to_menu(text)
      end
      no = lambda do
        @py_result = false
        advance
      end
      ask_confirm(quit ? "QUIT" : "MAIN_MENU", yes, no)
    end

    # Quit(): the run ends, after a Yes when it confirms.
    def quit_action(args, scope)
      force_autosave("autosave_on_quit")
      if action_confirm?(args, scope)
        ask_confirm("QUIT", lambda { exit })
      else
        exit
      end
    end

    # The last stage is shown, ends in {nw} and is typed out.
    def nowait_due?
      !revealing? && !@say_stages.nil? && @say_stage + 1 == @say_stages.size && @say_stages[@say_stage][1] == :nowait
    end

    def open_history
      if @history.empty?
        $stderr.puts "[RENPY-HISTORY] empty"
        return
      end
      @history_win = RenpyVN.text_window(0, 0, RGSS::Graphics.width, RGSS::Graphics.height)
      @history_win.z = HISTORY_Z
      @history_top = history_last_top
      draw_history
    end

    def update_history
      wheel = RGSS::Input.scroll_y
      if RGSS::Input.trigger?(RGSS::Input::B) || RGSS::Input.trigger?(RGSS::Input::R)
        @history_win.dispose
        @history_win = nil
        $stderr.puts "[RENPY-HISTORY] closed"
      elsif (RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP) || wheel > 0) &&
            @history_top > 0
        @history_top -= 1
        draw_history
      elsif (RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN) || wheel < 0) &&
            @history_top < history_last_top
        @history_top += 1
        draw_history
      end
    end

    # [x, rows] of one entry: the text wrapped beside its speaker's name.
    def history_layout(c, entry)
      name = entry[0]
      x = 8
      x += c.text_size(name + "  ").width unless name.nil? || name.empty?
      [x, layout_tagged(c, c.width - 8 - x, entry[2], false)]
    end

    def history_avail
      RGSS::Graphics.height - 40
    end

    # The first entry of the page that ends on the newest line.
    def history_last_top
      c = @history_win.contents
      used = 0
      i = @history.size
      while i > 0
        used += history_layout(c, @history[i - 1])[1].size * row_h + 2
        break if used > history_avail
        i -= 1
      end
      [i, @history.size - 1].min
    end

    # Ren'Py's wheel at a say or menu: a shown screen's mousewheel viewport
    # under the pointer scrolls first, else up rolls back and down advances
    # a say (there is no roll forward to replay). True when it took the frame.
    def update_wheel
      dy = RGSS::Input.scroll_y
      return false if dy.zero?
      return true if @screens_shown.values.any? { |v| v.wheel(dy) }
      if dy > 0
        $stderr.puts "[RENPY-WHEEL] up: rollback"
        roll_back
      elsif @waiting
        $stderr.puts "[RENPY-WHEEL] down: advance"
        confirm_say
      else
        return false
      end
      true
    end

    # renpy.input's entry box over the scene; true when it opened and the
    # python block waits for Enter. The headless choice probe types
    # nothing, so it keeps the default and its run stays fixed. with_none:
    # the `with None` that follows the input (input_with_none).
    def open_text_input(prompt, entry, pixel_width = nil, with_none = true)
      sc = input_screen(entry)
      if @probe || !RGSS::Input.text_host?
        $stderr.puts "[RENPY-INPUT] no text entry here; screen #{sc.name} not shown" unless sc.nil?
        input_with_none(with_none)
        return false
      end
      autosave_at_input
      return open_input_screen(sc, prompt, entry, with_none) unless sc.nil?
      x, y, w, h = text_input_rect(entry)
      win = RenpyVN.text_window(x, y, w, h)
      win.z = HISTORY_Z
      @text_input = [prompt, entry, win, with_none]
      entry.fit!(lambda { |s| text_input_fits?(s, pixel_width) }) unless pixel_width.nil?
      @caret_t = 0
      $stderr.puts "[RENPY-INPUT] #{prompt.inspect}: typing, default #{entry.text.inspect}"
      $stderr.puts "[RENPY-INPUT] #{Renpy::TextEntry::KEYS_NOTE}"
      draw_text_input
      true
    end

    # renpy.input's screen: screen= when given, else the game's `input`;
    # nil (the built-in box) when the game has neither or cannot draw it.
    def input_screen(entry)
      name = entry.screen || "input"
      sc = @project.screens[name]
      if sc.nil?
        $stderr.puts "[RENPY-INPUT] screen=#{name.inspect}: no such screen; the built-in entry box stands in" unless entry.screen.nil?
        return nil
      end
      probs = Renpy.screen_problems(sc, @project.screens)
      unless probs.empty?
        $stderr.puts "[RENPY-INPUT] screen #{name}: not drawable (#{probs.join(', ')}); the built-in entry box stands in"
        return nil
      end
      $stderr.puts "[RENPY-INPUT] screen #{name}: the game's input screen"
      sc
    end

    # The input screen, modal, given prompt=; its value-less inputs start
    # at the default and Enter's Return(text) is what renpy.input returns.
    def open_input_screen(sc, prompt, entry, with_none)
      view = ScreenView.new(@project, sc, @store, true, [[], { "prompt" => prompt }], lambda { |src| PlayScene.runs?(src) })
      view.z = HISTORY_Z
      view.seed_inputs(entry.text)
      @text_input = [prompt, entry, nil, with_none, view]
      $stderr.puts "[RENPY-INPUT] #{prompt.inspect}: typing in screen #{sc.name}, default #{entry.text.inspect}"
      true
    end

    def update_input_screen
      _prompt, entry, _win, with_none, view = @text_input
      it = view.update
      return if it.nil? || it.action.nil?
      name, args = Renpy.screen_actions(it.action).last
      unless name == "Return" && !args.nil? && !args.empty?
        run_screen_item(it, view)
        view.refresh(@store)
        return
      end
      entry.text = Renpy::Expr.to_str(Renpy::Expr.value(args[0], it.scope))
      view.dispose
      @text_input = nil
      $stderr.puts "[RENPY-INPUT] entered #{entry.text.inspect}"
      input_with_none(with_none)
      advance
    end

    def update_text_input
      return update_input_screen unless @text_input[4].nil?
      _prompt, entry, win = @text_input
      moved = false
      RenpyVN.caret_keys(entry.multiline?).each { |k| moved = true if entry.key(k) }
      typed = entry.feed(RGSS::Input.text, RGSS::Input.press?(RGSS::Input::SHIFT))
      if (moved || typed) && !entry.done?
        @caret_t = 0
        draw_text_input
        return
      end
      unless typed
        @caret_t += 1
        draw_text_input if RenpyVN.caret_shown?(@store, @caret_t) != RenpyVN.caret_shown?(@store, @caret_t - 1)
        return
      end
      win.dispose
      with_none = @text_input[3]
      @text_input = nil
      $stderr.puts "[RENPY-INPUT] entered #{entry.text.inspect}"
      input_with_none(with_none)
      advance
    end

    # Ren'Py's `with None` after renpy.input: the screen held for a coming
    # transition is let go, so the next `with` starts from the scene as the
    # input left it. Without it the held screen stays for that `with`.
    def input_with_none(with_none)
      if with_none == false
        $stderr.puts "[RENPY-INPUT] with_none=False: no with None; #{@trans_old.nil? ? 'no screen held' : 'the held screen waits for the next with'}"
        return
      end
      $stderr.puts "[RENPY-INPUT] with None after the input"
      start_transition("None")
    end

    # renpy.input's box, centered, its rows at the text preferences.
    def text_input_rect(entry)
      w = RGSS::Graphics.width * 2 / 3
      h = row_h * (entry.multiline? ? TEXT_INPUT_ROWS + 1 : 2) + 40
      [(RGSS::Graphics.width - w) / 2, (RGSS::Graphics.height - h) / 2, w, h]
    end

    # The pixel_width test, at the font the box draws in.
    def text_input_fits?(s, pixel_width)
      c = @text_input[2].contents
      c.font.size = (RGSS::Font.default_size * Renpy.font_scale(@store)).round
      s.split("\n").all? { |l| c.text_size(l).width <= pixel_width }
    end

    def restyle_text_input
      return if @text_input.nil?
      win = @text_input[2]
      x, y, w, h = text_input_rect(@text_input[1])
      old = win.contents
      win.x = x
      win.y = y
      win.height = h
      win.contents = RGSS::Bitmap.new(w - 32, h - 32)
      old.dispose
      draw_text_input
    end

    def draw_text_input
      prompt, entry, win = @text_input
      c = win.contents
      c.clear
      rh = row_h
      white = RGSS::Color.new(255, 255, 255, 255)
      c.font.color = white
      c.font.size = (RGSS::Font.default_size * Renpy.font_scale(@store)).round
      c.draw_text(4, 4, c.width - 8, rh, prompt)
      rows = entry.shown.split("\n", -1)
      rows.each_with_index { |l, k| c.draw_text(4, 4 + rh * (k + 1), c.width - 8, rh, l) }
      before = entry.shown_before.split("\n", -1)
      before = [""] if before.empty?
      return unless RenpyVN.caret_shown?(@store, @caret_t)
      x = 4 + c.text_size(before.last).width
      c.fill_rect(x, 4 + rh * before.size + 4, 2, rh - 8, white)
    end

    def draw_history
      c = @history_win.contents
      c.clear
      white = RGSS::Color.new(255, 255, 255, 255)
      rh = row_h
      y = 8
      i = @history_top
      while i < @history.size
        name, color, _text = @history[i]
        x, rows = history_layout(c, @history[i])
        # The first entry always draws, clipped if it is taller than the page.
        break if i > @history_top && y + rows.size * rh > history_avail + 8
        unless name.nil? || name.empty?
          c.font.color = color.nil? ? white : parse_color(color)
          c.draw_text(8, y, c.width - 16, rh, name)
        end
        draw_rows(c, x, y, c.width - 8 - x, rows)
        y += rows.size * rh + 2
        i += 1
      end
      $stderr.puts "[RENPY-HISTORY] lines #{@history_top + 1}-#{i} of #{@history.size}"
    end
  end
end

# ---- Preferences: the player's settings, kept in persistent data so they
# outlive the run and are left alone by rollback and save slots.
module Renpy
  PREF_KEY = "persistent._preferences.".freeze
  # Ren'Py's preference bars: text speed 0..200 cps with the top meaning
  # instant (max_is_zero), auto-forward time 0..40 s, volumes 0..1.
  TEXT_CPS_RANGE = 200
  AFM_RANGE = 40
  PREF_VOLUMES = { "music volume" => "music", "sound volume" => "sfx", "voice volume" => "voice" }.freeze
  # Mixers a volume or mute preference names; "all" stands for each.
  PREF_MIXERS = %w[music sfx voice main].freeze
  ENABLE_WORDS = { "enable" => true, "disable" => false }.freeze
  SHOW_WORDS = { "show" => true, "hide" => false }.freeze
  BOOL_WORDS = { true => true, false => false }.freeze
  # Preferences picked by word, as 00preferences.rpy spells them: name =>
  # [field, {word => value}, toggle's on value, its off value].
  PREF_CHOICES = {
    "display" => ["fullscreen", { "fullscreen" => true, "window" => false, "any window" => false }, true, false],
    "transitions" => ["transitions", { "all" => 2, "some" => 1, "none" => 0 }, 2, 0],
    "skip" => ["skip_unseen", { "all" => true, "all messages" => true, "seen" => false, "seen messages" => false },
               true, false],
    "after choices" => ["skip_after_choices", { "skip" => true, "keep" => true, "keep skipping" => true,
                                                "stop" => false, "stop skipping" => false }, true, false],
    "auto-forward after click" => ["afm_after_click", ENABLE_WORDS, true, false],
    "wait for voice" => ["wait_voice", ENABLE_WORDS, true, false],
    "voice sustain" => ["voice_sustain", ENABLE_WORDS, true, false],
    "self voicing" => ["self_voicing", ENABLE_WORDS, true, false],
    # self_voicing holds which voicing is on, as in Ren'Py.
    "clipboard voicing" => ["self_voicing", { "enable" => "clipboard", "disable" => false }, "clipboard", false],
    "debug voicing" => ["self_voicing", { "enable" => "debug", "disable" => false }, "debug", false],
    "emphasize audio" => ["emphasize_audio", ENABLE_WORDS, true, false],
    "show empty window" => ["show_empty_window", SHOW_WORDS, true, false],
    "high contrast text" => ["high_contrast", ENABLE_WORDS, true, false],
    "video sprites" => ["video_sprites", SHOW_WORDS, true, false],
    "automatic move" => ["mouse_move", ENABLE_WORDS, true, false],
    "system cursor" => ["system_cursor", ENABLE_WORDS, true, false],
    "audio when minimized" => ["audio_when_minimized", ENABLE_WORDS, true, false],
    "audio when unfocused" => ["audio_when_unfocused", ENABLE_WORDS, true, false],
    "web cache preload" => ["web_cache_preload", ENABLE_WORDS, true, false],
    "voice after game menu" => ["voice_after_game_menu", ENABLE_WORDS, true, false],
    "restore window position" => ["restore_window_position", ENABLE_WORDS, true, false],
    "gl powersave" => ["gl_powersave", { true => true, false => false, "auto" => "auto" }, nil, nil],
    "gl tearing" => ["gl_tearing", BOOL_WORDS, true, false],
    "font transform" => ["font_transform", { nil => nil, "opendyslexic" => "opendyslexic",
                                             "dejavusans" => "dejavusans" }, nil, nil],
    "rollback side" => ["desktop_rollback_side", { "left" => "left", "right" => "right", "disable" => "disable" },
                        nil, nil]
  }.freeze
  # Ren'Py's defaults for the fields above that do not start off.
  PREF_DEFAULTS = { "transitions" => 2, "wait_voice" => true, "desktop_rollback_side" => "disable",
                    "show_empty_window" => true, "video_sprites" => true, "mouse_move" => true,
                    "audio_when_minimized" => true, "audio_when_unfocused" => true,
                    "voice_after_game_menu" => true, "restore_window_position" => true }.freeze
  # Number preferences beyond text speed and auto-forward: name => [field,
  # lowest, highest, default] (font size and spacing are scales around 1.0).
  PREF_NUMBERS = { "self voicing volume drop" => ["self_voicing_volume_drop", 0.0, 1.0, 0.5],
                   "font size" => ["font_size", 0.5, 1.5, 1.0],
                   "font line spacing" => ["font_line_spacing", 0.5, 1.5, 1.0] }.freeze
  # Kept settings with no effect on this display, and why (logged on set).
  PREF_NOTES = { "mouse_move" => "the pointer is never moved here", "system_cursor" => "the cursor is the host's",
                 "audio_when_minimized" => "no focus or minimize events here",
                 "audio_when_unfocused" => "no focus or minimize events here",
                 "web_cache_preload" => "nothing is preloaded here", "restore_window_position" => "no window to place",
                 "gl_powersave" => "the renderer is the engine's", "gl_tearing" => "the renderer is the engine's",
                 "gl_framerate" => "the frame rate is the engine's", "font_transform" => "no accessibility fonts here",
                 "self_voicing_volume_drop" => "no text-to-speech here", "video_sprites" => "no movie sprites here",
                 "voice_after_game_menu" => "the voice stops with the line, not the menu" }.freeze
  # Ren'Py's config.emphasize_audio_volume: other channels while a voice plays.
  EMPHASIZE_VOLUME = 0.8
  # Preference(name, value) names this backend runs besides the mixer ones
  # (pref_mixer); "auto-forward" and "begin skipping" act on the running
  # game only.
  PREF_NAMES = (PREF_CHOICES.keys + PREF_NUMBERS.keys +
                ["text speed", "auto-forward time", "auto-forward", "begin skipping", "gl framerate"] +
                PREF_VOLUMES.keys).freeze
  # preferences.<field> a script assignment keeps as the player's.
  PREF_FIELDS = %w[text_cps afm_time fullscreen skip_unseen skip_after_choices transitions afm_after_click
                   wait_voice voice_sustain self_voicing desktop_rollback_side emphasize_audio show_empty_window
                   high_contrast video_sprites mouse_move system_cursor audio_when_minimized audio_when_unfocused
                   web_cache_preload voice_after_game_menu restore_window_position gl_powersave gl_tearing
                   gl_framerate font_transform self_voicing_volume_drop font_size font_line_spacing].freeze

  # Store names that rollback carries over instead of restoring: the
  # player's settings, voice mutes included.
  def self.unrolled?(name)
    name.start_with?(PREF_KEY) || name == "persistent._voice_mute"
  end

  def self.unrolled_entries(store)
    out = []
    store.each { |name, v| out.push([name, v]) if unrolled?(name) }
    out
  end

  # The player's value, else the game's `preferences.name`, else fallback.
  def self.pref(store, name, fallback = nil)
    v = store[PREF_KEY + name]
    v = store["preferences.#{name}"] if v.nil?
    v.nil? ? fallback : v
  end

  # Characters per second (0: instant); config.default_text_cps is the
  # game's default.
  def self.pref_text_cps(store)
    v = pref(store, "text_cps")
    v = store["config.default_text_cps"] unless v.is_a?(Numeric)
    v.is_a?(Numeric) ? v : 0
  end

  def self.pref_afm_time(store)
    v = pref(store, "afm_time")
    v = store["config.default_afm_time"] unless v.is_a?(Numeric)
    v.is_a?(Numeric) ? v : AFM_TIME
  end

  # A channel's mixer, as Ren'Py groups them.
  def self.mixer_of(channel)
    info = channel_info(channel)
    info.nil? ? "sfx" : info[0]
  end

  # A mixer's volume, 0..1 (_preferences.volumes).
  def self.pref_volume(store, mixer)
    vols = store[PREF_KEY + "volumes"]
    v = vols.is_a?(Hash) ? vols[mixer] : nil
    v.is_a?(Numeric) ? v.to_f : 1.0
  end

  # Stores the player's value and writes the persistent file at once, so a
  # change survives a quit before the next save.
  def self.set_pref(store, dir, name, v)
    store[PREF_KEY + name] = v
    $stderr.puts "[RENPY-PREFS] #{name} = #{Expr.repr(v)}"
    save_persistent(dir, store)
  # StandardError: this mruby build defines no SystemCallError (CI).
  rescue StandardError => e
    $stderr.puts "[RENPY-PREFS] #{name} not saved: #{e.message}"
  end

  # The language to run: config.language forces one, else the player's
  # choice (None included), else config.default_language. nil: the game's own.
  def self.stored_language(store)
    forced = store["config.language"]
    return forced if forced.is_a?(String)
    return pref(store, "language") if pref(store, "language_chosen") == true
    first = store["config.default_language"]
    first.is_a?(String) ? first : nil
  end

  # Shows lang's strings from here on and runs its `translate x python`.
  def self.use_language(project, store, lang)
    key = lang || "None"
    known = lang.nil? || project.languages.include?(lang)
    $stderr.puts "[RENPY-LANG] #{key}#{known ? '' : ' (no translate block names it)'}" unless lang.nil? && language.nil?
    set_language(lang, project.tl_strings[key], project.languages)
    (project.tl_python[key] || []).each { |lines| Python.run(lines, store) }
    project.language_styles(key)
  end

  # The player's pick, kept in save/persistent.
  # True when the language's styles changed the game's.
  def self.choose_language(project, store, lang)
    store[PREF_KEY + "language_chosen"] = true
    set_pref(store, project.dir, "language", lang)
    use_language(project, store, lang)
  end

  # Language("french") / renpy.change_language(None): the language named.
  def self.language_arg(args, scope)
    v = args.empty? ? nil : Expr.value(args[0], scope)
    v.is_a?(String) ? v : nil
  end

  def self.set_pref_volume(store, dir, mixer, v)
    vols = store[PREF_KEY + "volumes"]
    vols = vols.is_a?(Hash) ? vols.dup : {}
    v = v.to_f
    v = 0.0 if v < 0
    v = 1.0 if v > 1
    vols[mixer] = (v * 100).round / 100.0
    set_pref(store, dir, "volumes", vols)
  end

  # Whether the say at pc was shown before; marks it shown.
  # Says ever shown, as save/seen's statement indices (Ren'Py's
  # persistent._seen_ever); kept out of the store so rollback and slots
  # leave it alone. An edited script shifts the indices.
  def self.seen_path(dir)
    "#{dir}/save/seen"
  end

  def self.load_seen(dir)
    seen = {}
    path = seen_path(dir)
    return seen unless File.exist?(path)
    File.open(path, "r") { |f| f.read }.split("\n").each { |l| seen[l.to_i] = true unless l.empty? }
    seen
  rescue StandardError => e
    $stderr.puts "[RENPY-SKIP] seen lines not read: #{e.message}"
    seen
  end

  # Whether the say at pc was shown before; marks it shown, appending a new
  # one to save/seen.
  def self.mark_seen(dir, seen, pc)
    return true if seen[pc]
    seen[pc] = true
    Dir.mkdir("#{dir}/save") unless File.directory?("#{dir}/save")
    File.open(seen_path(dir), "a") { |f| f.write("#{pc}\n") }
    false
  rescue StandardError => e
    $stderr.puts "[RENPY-SKIP] seen line not kept: #{e.message}"
    false
  end

  # Whether Preference(name, ...) is one this backend runs.
  def self.pref_name?(name)
    return false unless name.is_a?(String)
    PREF_NAMES.include?(name) || !pref_mixer(name, "volume").nil? || !pref_mixer(name, "mute").nil?
  end

  # The mixer a "music volume" / "mixer voice mute"-style name sets
  # ("sound" is sfx, "all" every mixer); nil for any other name.
  def self.pref_mixer(name, suffix)
    n = name.to_s.split(" ")
    m = n.size == 3 && n[0] == "mixer" ? n[1] : (n.size == 2 ? n[0] : nil)
    return nil if m.nil? || n[n.size - 1] != suffix
    m = "sfx" if m == "sound"
    PREF_MIXERS.include?(m) || m == "all" ? m : nil
  end

  def self.pref_muted?(store, mixer)
    m = store[PREF_KEY + "mute"]
    m.is_a?(Hash) && Expr.truthy?(m[mixer])
  end

  # Every mixer that mixer names is muted.
  def self.mixers_muted?(store, mixer)
    (mixer == "all" ? PREF_MIXERS : [mixer]).all? { |x| pref_muted?(store, x) }
  end

  # What a mixer plays at, 0..1: its volume times main's, 0 while either
  # is muted.
  def self.mixer_gain(store, mixer)
    return 0.0 if pref_muted?(store, mixer) || pref_muted?(store, "main")
    pref_volume(store, mixer) * pref_volume(store, "main")
  end

  def self.set_pref_mute(store, dir, mixers, on)
    m = store[PREF_KEY + "mute"]
    m = m.is_a?(Hash) ? m.dup : {}
    mixers.each { |x| m[x] = on }
    set_pref(store, dir, "mute", m)
  end

  # Whether a PREF_CHOICES field holds its toggle's on value.
  def self.pref_on?(store, field, on)
    cur = pref(store, field, PREF_DEFAULTS[field])
    on == true ? Expr.truthy?(cur) : cur == on
  end

  # The "transitions" preference at none cuts every blend.
  def self.transitions_on?(store)
    Expr.truthy?(pref(store, "transitions", 2))
  end

  # Preference(name, value) as [field, new value] ("volume:<mixer>" and
  # "mute:<mixer>" for the mixers); nil when this backend does not run it.
  # Bars pass numbers, buttons the words.
  def self.preference_target(store, name, value)
    c = PREF_CHOICES[name]
    unless c.nil?
      field, words, on, off = c
      return words.key?(value) ? [field, words[value]] : nil unless value == "toggle"
      return on.nil? ? nil : [field, pref_on?(store, field, on) ? off : on]
    end
    return value.is_a?(Numeric) ? ["text_cps", value.to_i] : nil if name == "text speed"
    return value.is_a?(Numeric) ? ["afm_time", value] : nil if name == "auto-forward time"
    return value.nil? || value.is_a?(Numeric) ? ["gl_framerate", value] : nil if name == "gl framerate"
    n = PREF_NUMBERS[name]
    unless n.nil?
      return nil unless value.is_a?(Numeric)
      v = value < n[1] ? n[1] : value
      v = n[2] if v > n[2]
      return [n[0], (v * 100).round / 100.0]
    end
    mixer = pref_mixer(name, "volume")
    return value.is_a?(Numeric) ? ["volume:#{mixer}", value] : nil unless mixer.nil?
    mixer = pref_mixer(name, "mute")
    return nil if mixer.nil? || !(ENABLE_WORDS.key?(value) || value == "toggle")
    ["mute:#{mixer}", value == "toggle" ? !mixers_muted?(store, mixer) : ENABLE_WORDS[value]]
  end

  # Runs Preference(name, value) on the player's settings: the mixer whose
  # level changed ("main" for all of them), true, or false (logged) when it
  # is not run here.
  def self.apply_preference(store, dir, name, value)
    t = preference_target(store, name, value)
    if t.nil?
      $stderr.puts "[RENPY-PREFS] Preference(#{name.inspect}, #{Expr.repr(value)}): not supported; ignored"
      return false
    end
    field, v = t
    if field.start_with?("volume:") || field.start_with?("mute:")
      mixer = field[field.index(":") + 1, field.size]
      list = mixer == "all" ? PREF_MIXERS : [mixer]
      if field.start_with?("mute:")
        set_pref_mute(store, dir, list, v)
      else
        list.each { |x| set_pref_volume(store, dir, x, v) }
      end
      return mixer == "all" ? "main" : mixer
    end
    set_pref(store, dir, field, pref_note(field, v))
    true
  end

  # Settings kept that this backend cannot act on, logged.
  def self.pref_note(field, v)
    if field == "fullscreen" && v
      $stderr.puts "[RENPY-PREFS] display fullscreen: this display has no fullscreen mode; stays windowed"
      return false
    end
    if field == "self_voicing" && v
      $stderr.puts(if v == "debug"
                     "[RENPY-PREFS] debug voicing: the spoken text is each [RENPY-DIALOGUE] line"
                   elsif v == "clipboard"
                     "[RENPY-PREFS] clipboard voicing: no clipboard here; kept, not copied"
                   else
                     "[RENPY-PREFS] self voicing: no text-to-speech here; kept, not spoken"
                   end)
    end
    if field == "font_size" || field == "font_line_spacing"
      $stderr.puts "[RENPY-PREFS] #{field}: dialogue, history, menus, screens and the input box follow it"
    end
    why = PREF_NOTES[field]
    $stderr.puts "[RENPY-PREFS] #{field}: #{why}; kept" unless why.nil?
    v
  end

  # "show empty window" off: `window show` leaves no empty window up.
  def self.empty_window?(store)
    Expr.truthy?(pref(store, "show_empty_window", true))
  end

  # The "font size" preference: the scale on every text size here.
  def self.font_scale(store)
    v = pref(store, "font_size", 1.0)
    v.is_a?(Numeric) && v > 0 ? v.to_f : 1.0
  end

  # A text row of row_h pixels at 1.0, scaled by "font size" and "font line
  # spacing" (Ren'Py scales the line height with both).
  def self.scaled_row(store, row_h)
    v = pref(store, "font_line_spacing", 1.0)
    v = 1.0 unless v.is_a?(Numeric) && v > 0
    h = (row_h * font_scale(store) * v).round
    h < 8 ? 8 : h
  end

  # "high contrast text": dialogue in plain white, its colors dropped.
  def self.high_contrast?(store)
    Expr.truthy?(pref(store, "high_contrast", false))
  end

  # Other channels' gain while a voice plays ("emphasize audio" on, else 1).
  def self.emphasize_gain(store)
    return 1.0 unless Expr.truthy?(pref(store, "emphasize_audio", false))
    v = store["config.emphasize_audio_volume"]
    v.is_a?(Numeric) ? v.to_f : EMPHASIZE_VOLUME
  end

  # A Preference button is selected while its value is the current one; a
  # toggle while the setting is on.
  def self.preference_selected?(store, name, value)
    t = preference_target(store, name, value)
    return false if t.nil? || t[0].start_with?("volume:")
    if t[0].start_with?("mute:")
      muted = mixers_muted?(store, t[0][5, t[0].size])
      return value == "disable" ? !muted : muted
    end
    return pref_on?(store, t[0], PREF_CHOICES[name][2]) if value == "toggle"
    cur = pref(store, t[0], PREF_DEFAULTS[t[0]])
    t[1] == true || t[1] == false ? Expr.truthy?(cur) == t[1] : cur == t[1]
  end

  # A preference bar's spec fields: value, range, step and whether its top
  # stores 0; nil for a name with no bar.
  def self.pref_bar(name, store)
    case name
    when "text speed"
      cps = pref_text_cps(store)
      { value: cps <= 0 || cps > TEXT_CPS_RANGE ? TEXT_CPS_RANGE : cps, range: TEXT_CPS_RANGE, step: 10, max_is_zero: true }
    when "auto-forward time"
      { value: pref_afm_time(store), range: AFM_RANGE, step: 2, max_is_zero: false }
    else
      n = PREF_NUMBERS[name]
      unless n.nil?
        v = pref(store, n[0], n[3])
        v = n[3] unless v.is_a?(Numeric)
        return { value: v - n[1], range: n[2] - n[1], step: 0.1, max_is_zero: false, offset: n[1] }
      end
      mixer = pref_mixer(name, "volume")
      mixer.nil? || mixer == "all" ? nil : { value: pref_volume(store, mixer), range: 1.0, step: 0.1, max_is_zero: false }
    end
  end
end

class RenpyVN
  # A game menu screen (about, help ..), or the preferences one: the game's
  # when the subset draws it and it changes a preference here, else a
  # built-in one. Modal; Return() or cancel closes it, ShowMenu() goes to
  # another.
  class PrefsMenu
    ACTIONS = (%w[Preference Return NullAction Language ShowMenu] + ScreensOver::ACTIONS + Renpy::Action::DATA + Renpy::VOICE_ACTIONS).freeze
    Z = 250
    # Return leads, so the cursor starts on it and a confirm leaves as
    # cancel does.
    BUILTIN = "screen preferences():
    frame:
        xalign 0.5
        yalign 0.5
        has vbox
        spacing 4
        textbutton _(\"Return\") action Return()
        text _(\"Preferences\") size 28
        hbox:
            spacing 12
            text _(\"Display\")
            textbutton _(\"Window\") action Preference(\"display\", \"window\")
            textbutton _(\"Fullscreen\") action Preference(\"display\", \"fullscreen\")
        hbox:
            spacing 12
            text _(\"Skip\")
            textbutton _(\"Unseen Text\") action Preference(\"skip\", \"toggle\")
            textbutton _(\"After Choices\") action Preference(\"after choices\", \"toggle\")
        text _(\"Text Speed\")
        bar value Preference(\"text speed\")
        text _(\"Auto-Forward Time\")
        bar value Preference(\"auto-forward time\")
        text _(\"Music Volume\")
        bar value Preference(\"music volume\")
        text _(\"Sound Volume\")
        bar value Preference(\"sound volume\")
        text _(\"Voice Volume\")
        bar value Preference(\"voice volume\")
".freeze

    def self.runs?(src)
      Renpy.screen_actions(src).all? do |name, args|
        next false if args.nil? || !ACTIONS.include?(name)
        next Renpy.menu_screen?(Renpy.show_menu_screen(args)) if name == "ShowMenu"
        name != "Preference" || Renpy.pref_name?(Renpy.literal_of(args[0].to_s))
      end
    end

    def self.builtin_screen
      @builtin ||= Renpy::Script.parse(BUILTIN, "<preferences>").screens["preferences"]
    end

    # checked: action source -> selected?; on_change(name, value) applies
    # one Preference action; on_voice(name, args, scope) a voice action (nil:
    # the title's, Renpy.title_voice_action), and MainMenu and Quit, which
    # close it first.
    def initialize(project, store, checked, on_change, on_voice = nil, name = "preferences")
      @gallery = nil
      @project = project
      @store = store
      @on_change = on_change
      @on_voice = on_voice
      @checked = checked
      @over = ScreensOver.new(project, store, lambda { |src| runs?(src) }, checked, Z + 1)
      open(name)
    end

    # What a load from the title does with its slot.
    attr_writer :on_load

    # What a Replay() picked in it does, nil where there is none.
    attr_writer :on_replay

    def refresh
      @view.refresh(@store)
    end

    def open(name)
      Renpy::PyLib.menu_name = name
      if name != "preferences"
        @view = make_view(@project.screens[name], @checked)
        $stderr.puts "[RENPY-SCREEN] menu screen #{name}"
        return
      end
      checked = @checked
      @view = game_view(checked)
      from = "the game's screen"
      if @view.nil?
        @view = make_view(PrefsMenu.builtin_screen, checked)
        from = "built-in screen"
      end
      $stderr.puts "[RENPY-PREFS] open (#{from})"
    end

    # :close once the screen ends, else nil.
    def update
      unless @gallery.nil?
        @gallery = nil unless @gallery.update.nil?
        return nil
      end
      it = @over.update(@view)
      if it.nil? || it.action.nil?
        return nil if @over.input?
        return it.nil? && RGSS::Input.trigger?(RGSS::Input::B) ? close : nil
      end
      done = false
      Renpy.screen_actions(it.action).each do |name, args|
        case name
        when "Preference"
          v = args.size > 1 ? Renpy::Expr.value(args[1], it.scope) : nil
          @on_change.call(Renpy.literal_of(args[0].to_s), v)
        when "Language"
          @on_change.call("language", Renpy.language_arg(args, it.scope))
        when "Return"
          done = true
        when *ScreensOver::ACTIONS
          # Hide() of the menu's own screen closes it.
          own = name == "Hide" && (args.empty? ? !@over.input? : Renpy::Expr.value(args[0], it.scope) == @view.name)
          own ? done = true : @over.run(name, args, it.scope)
        when "NullAction"
          nil
        when "ShowMenu"
          @over.dispose
          @view.dispose
          open(Renpy.show_menu_screen(args))
          return nil
        when "MainMenu", "Quit"
          close
          @on_voice.call(name, args, it.scope)
          return :close
        when "SetVoiceMute", "ToggleVoiceMute", "VoiceReplay", "PlayCharacterVoice"
          if @on_voice.nil?
            Renpy.title_voice_action(@project, @store, name, args, it.scope)
          else
            @on_voice.call(name, args, it.scope)
          end
        when *Renpy::Action::DATA
          Renpy::Action.run(name, args, it.scope, @store, @view.locals)
        else
          r = Renpy::PyLib.run_action(name, args, it.scope)
          done = true if !r.nil? && r[0] == :return
          if !r.nil? && r[0] == :load
            close
            @on_load.call(r[1])
            return :close
          end
          if !r.nil? && r[0] == :replay && !@on_replay.nil?
            close
            @on_replay.call(r[1])
            return :close
          end
          @gallery = GalleryShow.new(@project, @store, r[1]) if !r.nil? && r[0] == :gallery
        end
      end
      return close if done
      @over.refresh
      @view.refresh(@store)
      nil
    end

    def dispose
      @over.dispose
      @view.dispose
    end

    private

    def close
      @over.dispose
      @view.dispose
      Renpy::PyLib.menu_name = nil
      $stderr.puts "[RENPY-PREFS] closed"
      :close
    end

    def make_view(sc, checked)
      v = ScreenView.new(@project, sc, @store, true, nil, lambda { |src| runs?(src) })
      v.z = Z
      v.checked = checked
      v.refresh(@store)
      v
    end

    def runs?(src)
      name, args = Renpy.screen_actions(src)[0]
      return !@on_voice.nil? && !args.nil? if name == "MainMenu" || name == "Quit"
      PrefsMenu.runs?(src)
    end

    # The game's screen, or nil (logged) when it is missing, not drawable
    # or has no preference this backend changes.
    def game_view(checked)
      sc = @project.screens["preferences"]
      return nil if sc.nil?
      probs = Renpy.screen_problems(sc, @project.screens)
      unless probs.empty?
        $stderr.puts "[RENPY-PREFS] preferences: not drawable (#{probs.join(', ')}); built-in screen"
        return nil
      end
      v = make_view(sc, checked)
      return v if v.active.any? { |i| pref_item?(v.items[i]) }
      $stderr.puts "[RENPY-PREFS] preferences: no preference it can change here; built-in screen"
      v.dispose
      nil
    end

    def pref_item?(it)
      return !it.extra[:pref].nil? if it.kind == :bar
      Renpy.screen_actions(it.action).any? { |name, _a| name == "Preference" || name == "Language" }
    end
  end

  class PlayScene
    private

    # Skipping stops at a line not seen before unless the player skips
    # unseen text too (logged once a line).
    def skip_stops?
      return false if @line_seen || Renpy::Expr.truthy?(Renpy.pref(@store, "skip_unseen", false))
      $stderr.puts "[RENPY-SKIP] stops at unseen text pc=#{@pc}" if @skip_stop != @pc
      @skip_stop = @pc
      true
    end

    # Starts with the stored language; a save or rollback does not hold it.
    def init_language
      lang = Renpy.stored_language(@store)
      Renpy.use_language(@project, @store, lang)
      @tl_map = @project.tl_index[lang || "None"]
    end

    # Language() / renpy.change_language(): later lines and the screens
    # shown read in lang; the line on screen stays as it was said.
    def set_language(lang)
      restyled = Renpy.choose_language(@project, @store, lang)
      @tl_map = @project.tl_index[lang || "None"]
      apply_say_screen if restyled
      ([@screen_call] + @screens_shown.values + (@overlays || [])).each { |v| v.refresh(@store) unless v.nil? }
      resay
    end

    # The line on screen again, in the language just chosen. @said: its
    # [statement index, translation identifier]. A line inside a called
    # translation block, or replaced by one, stays as it was said.
    def resay
      at, id = @said
      return if at.nil? || at >= @project.tl_regions || !@py_task.nil? || @choices_win || @pc != next_pc(at)
      return unless @say.visible && !@say_ch.nil?
      s = @stmts[at]
      t = id.nil? || @tl_map.nil? ? nil : @tl_map[id]
      return if t.is_a?(Integer) || s.kind != :say || s.who == "extend"
      s = t unless t.nil?
      @rollback.pop
      after = @pc
      @pc = at
      show_say(speaker_of(s.who), Renpy.interpolate(s.text, @store), true)
      @pc = after
      $stderr.puts "[RENPY-LANG] the line on screen said again"
    end

    # The identifier of the group the say at i ends: its voice lines hold it.
    def group_tl(i)
      j = i - 1
      j -= 1 while j >= 0 && @stmts[j].kind == :voice && @stmts[j].tl.nil?
      return nil if j < 0 || j == i - 1 && @stmts[j].kind != :voice
      tl = @stmts[j].tl
      !tl.nil? && j + tl[1] > i ? tl[0] : nil
    end

    # The say a translation puts in s's place; s without one.
    def translated_say(s)
      return s if s.tl.nil? || @tl_map.nil?
      t = @tl_map[s.tl[0]]
      t.is_a?(Renpy::Stmt) ? t : s
    end

    def open_preferences(name = "preferences")
      return unless @prefs.nil?
      take_screenshot
      @prefs = PrefsMenu.new(@project, @store, lambda { |src| action_checked?(src) },
                             lambda { |pref, v| change_preference(pref, v) },
                             lambda { |act, args, scope| menu_screen_action(act, args, scope) }, name)
      @prefs.on_load = lambda { |slot| load_over(slot) }
    end

    def menu_screen_action(act, args, scope)
      case act
      when "MainMenu" then main_menu_action(args, scope)
      when "Quit" then quit_action(args, scope)
      else run_voice_action(act, args, scope)
      end
    end

    def update_prefs
      return if @prefs.update.nil?
      @prefs = nil
      @shot.dispose unless @shot.nil?
      @shot = nil
      @overlays.each { |v| v.refresh(@store) }
    end

    # Whether a button's action shows as selected: a toggle that is on, or a
    # Preference at its current value.
    def action_checked?(src)
      Renpy.screen_actions(src).any? do |name, args|
        next false if args.nil?
        case name
        when "Skip" then @skip_on == true
        when "Show", "ShowTransient", "ToggleScreen" then @screens_shown.key?(Renpy.literal_of(args[0].to_s))
        when "Language" then Renpy.language == Renpy.language_arg(args, @store)
        when "SetVoiceMute", "ToggleVoiceMute" then Renpy.voice_action_selected?(@store, name, args)
        when "Preference"
          pname = Renpy.literal_of(args[0].to_s)
          if pname == "auto-forward"
            @auto
          else
            v = args.size > 1 ? Renpy::Expr.value(args[1], @store) : nil
            Renpy.preference_selected?(@store, pname, v)
          end
        else false
        end
      end
    end

    # One Preference(name, value): auto-forward is this run's, the rest the
    # player's persistent settings, applied to text, skip and audio at once.
    def change_preference(name, value)
      if name == "language"
        set_language(value)
        return true
      end
      if name == "auto-forward"
        @auto = value == "toggle" ? !@auto : value == "enable"
        @auto_wait = nil
        $stderr.puts "[RENPY-AUTO] #{@auto ? 'on' : 'off'}"
        return true
      end
      if name == "begin skipping"
        @skip_on = true
        $stderr.puts "[RENPY-SKIP] on (Preference \"begin skipping\")"
        return true
      end
      look = text_look_key
      r = Renpy.apply_preference(@store, @project.dir, name, value)
      @auto_wait = nil
      follow_music_volume if r == "music" || r == "main"
      restyle_text(look)
      r != false
    end

    # [font scale, row height]: what "font size" and "font line spacing"
    # move.
    def text_look_key
      [Renpy.font_scale(@store), row_h]
    end

    # Ren'Py redraws text as soon as either preference changes: the say
    # screen is laid out again, the line on screen re-wrapped (still typing
    # on), and the menu, screens and input box follow. look: the key before.
    def restyle_text(look)
      return if look == text_look_key
      unless @say_geo.nil?
        geo = say_screen_window(@say_geo[:sc])
        apply_say_geo(geo) if geo.is_a?(Hash)
      end
      redraw_line
      redraw_menu
      ([@screen_call] + @screens_shown.values + (@overlays || [])).each { |v| v.refresh(@store) unless v.nil? }
      restyle_text_input
      $stderr.puts "[RENPY-TEXT] font size #{Renpy.font_scale(@store)}, rows #{row_h} px: redrawn now"
    end

    # The shown line at the current preferences, on the page it was on.
    def redraw_line
      return if @say_ch.nil?
      if @reveal_mode == :nvl
        return unless @nvl.visible && !@nvl_lines.empty?
        return redraw_nvl(nil, false) unless revealing?
        page = nvl_layout(@nvl.contents, @nvl_lines.last, false)[1]
      elsif @reveal_mode == :center
        return unless @center.visible
        page = wrap_runs(@center.bitmap, @center.bitmap.width - 16, @say_shown)
      else
        return unless @say.visible
        page = say_line_page
      end
      return draw_reveal_rows(page, false) unless revealing?
      @reveal_page = page
      @reveal_n = -1
    end

    # show_say's sizing and reveal_stage's paging over again.
    def say_line_page
      all = []
      @say_stages.each { |st| all.concat(st[0]) } unless @say_stages.nil?
      all = @say_shown if all.empty?
      rh = row_h
      color = say_what_color(@say_ch)
      if @say_geo.nil?
        who = @say_ch[:name]
        top = who.nil? || who.empty? ? 8 : rh + 10
        @say_cap = (RGSS::Graphics.height / 2 - 32 - top - 8) / rh
        @say_cap = 1 if @say_cap < 1
        first = Renpy.paginate(wrap_runs(@say.contents, say_wrap_w, all, color), @say_cap)[0]
        resize_say([@say_h, 32 + top + first.size * rh + 8].max)
      else
        @say_cap = @say_geo[:text_h] / rh
        @say_cap = 1 if @say_cap < 1
      end
      pages = Renpy.paginate(wrap_runs(@say.contents, say_wrap_w, @say_shown, color), @say_cap)
      @say_pages = pages.size > 1 ? pages : nil
      @say_page = pages.size - 1 if @say_page >= pages.size
      pages[@say_page]
    end

    # An open menu at the current preferences: the built-in window resized,
    # the game's choice screen laid out again.
    def redraw_menu
      return if @choices_win.nil?
      if !@choice_view.nil? && @choices_win.equal?(@choice_view)
        @choice_view.refresh(@store)
      else
        old = @choices_win
        w = RGSS::Graphics.width
        @choices_win = if @choice_nvl
                         nvl_choices_window(@choice_rows.size)
                       else
                         RenpyVN.text_window(w / 2 - 200, 120, 400, @choice_rows.size * row_h + 40)
                       end
        old.dispose
      end
      refresh_choices
    end

    # With "rollback side" left or right, a click in that side's
    # config.rollback_side_size of the screen at a line rolls back.
    def rollback_side_click
      side = Renpy.pref(@store, "desktop_rollback_side", "disable")
      return false unless Pointer.click? && (side == "left" || side == "right")
      size = @store["config.rollback_side_size"]
      size = 0.2 unless size.is_a?(Numeric)
      w = RGSS::Graphics.width
      edge = (w * size).to_i
      return false unless side == "left" ? Pointer.x < edge : Pointer.x >= w - edge
      $stderr.puts "[RENPY-ROLLBACK] click on the #{side} side"
      roll_back
      true
    end

    # A click that advances ends auto-forward unless "auto-forward after
    # click" is on, as in Ren'Py.
    def auto_click_ends
      return unless @auto && (RGSS::Input.trigger?(RGSS::Input::C) || Pointer.click?)
      return if Renpy::Expr.truthy?(Renpy.pref(@store, "afm_after_click", false))
      @auto = false
      @auto_wait = nil
      $stderr.puts "[RENPY-AUTO] off (a click ends it)"
    end

    # "wait for voice" (on by default): auto-forward's timer holds while a
    # voice plays.
    def voice_holds_auto?
      @voice_on && Renpy::Expr.truthy?(Renpy.pref(@store, "wait_voice", true))
    end

    # The "transitions" preference at none turns a blend into a cut.
    def transition_pref(name, spec)
      return spec if spec.nil? || spec[:kind] == "none" || Renpy.transitions_on?(@store)
      $stderr.puts "[RENPY-WITH] #{name}: skipped (transitions preference none)"
      { kind: "none" }
    end

    # The playing track at the music mixer's new volume.
    def follow_music_volume
      return if @playlist.nil?
      @music_vol = audio_volume("music", @music_rel)
      RGSS::Audio.bgm_volume(@music_vol)
    end

    # preferences.set_volume(mixer, volume) / set_mixer from a script line.
    def run_pref_volume_call(arg_src, scope = @store)
      pos, kw = Renpy.screen_arg_values(arg_src, scope)
      mixer = pos[0] || kw["mixer"]
      v = pos[1] || kw["volume"]
      if !mixer.is_a?(String) || !v.is_a?(Numeric)
        $stderr.puts "[RENPY-PREFS] set_volume(#{arg_src}): needs a mixer name and a number"
        return
      end
      mixer = "sfx" if mixer == "sound"
      Renpy.set_pref_volume(@store, @project.dir, mixer, v)
      follow_music_volume if mixer == "music" || mixer == "main"
    end

    # A script's `preferences.field = v` becomes the player's value, as the
    # preferences object is persistent in Ren'Py.
    def pref_assigned(name)
      field = name["preferences.".size, name.size]
      Renpy.set_pref(@store, @project.dir, field, @store[name]) if Renpy::PREF_FIELDS.include?(field)
    end
  end

  class MenuScene
    private

    # The built-in title's Preferences, on the store a title screen sees.
    def open_preferences
      store = Renpy.title_store(@project)
      @prefs = PrefsMenu.new(@project, store, lambda { |src| ScreenMenuScene.checked?(store, src) },
                             lambda { |n, v| Renpy.title_change(@project, store, n, v) })
    end
  end
end
