# Player controls over runtime.rb's PlayScene: rollback, the history
# (backlog) window, skip and auto-forward. Keys are RGSS buttons, since
# RGSS::Input has no wheel or raw keycodes: L (Q/PageUp) rolls back, R
# (W/PageDown) opens the history, holding CTRL skips, A (the C key) toggles
# auto-forward.
module Renpy
  # Ren'Py's auto-forward defaults (config.afm_characters/afm_bonus and the
  # afm_time preference, in seconds): a line waits (chars + bonus) / chars *
  # time, so 15s per 250 characters plus a fixed 1.5s.
  AFM_CHARACTERS = 250
  AFM_BONUS = 25
  AFM_TIME = 15

  # Frames (60 a second) auto-forward waits on a line; tags and markers do
  # not count as characters.
  def self.auto_forward_frames(text)
    chars = 0
    expand_text(text.to_s).each { |seg| chars += seg[0].size if seg[1].is_a?(Hash) }
    (chars + AFM_BONUS) * AFM_TIME * 60 / AFM_CHARACTERS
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
  class PlayScene
    # Ren'Py keeps 128 rollback steps by default; 64 bounds the store reprs.
    ROLLBACK_MAX = 64
    # config.history_length.
    HISTORY_MAX = 250
    # A held skip confirms every this many frames, so lines still flash by.
    SKIP_FRAMES = 2
    HISTORY_Z = 300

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
      init_audio
    end

    # Called at every say and menu before it shows: the state to come back
    # to is the one that produced this interaction. Same fields as
    # save_state's slot (parse_save's shape), held in memory; vars are deep
    # copies ("live"), not dump text, so objects, functions and shared
    # references survive and later mutation leaves the snapshot alone.
    def record_interaction(ch, raw, extending = false)
      vars = []
      memo = {}
      @store.each { |name, v| vars.push([name, Renpy::Python.snapshot(v, memo)]) unless @constants[name] }
      @rollback.push({ "pc" => @pc, "call" => @call_stack.dup, "bg" => @bg_rel, "shown" => @shown_rel.to_a,
                       "at" => @shown_at.to_a, "vars" => vars, "live" => true, "nvl" => @nvl_lines.dup, "nvl_on" => @nvl_on,
                       "last_say" => @last_say, "history" => @history_count, "scope" => scope_entries,
                       "music" => @music, "screens" => @screens_shown.keys })
      @rollback.shift while @rollback.size > ROLLBACK_MAX
      @auto_wait = nil
      return if ch.nil?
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
      if @history_win
        update_history
        return true
      end
      return false unless @waiting || @choices_win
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
      # Skips every line, seen or not (Ren'Py's default skips seen text only).
      if RGSS::Input.press?(RGSS::Input::CTRL) || @skip_on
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
      @auto_wait = Renpy.auto_forward_frames(@auto_text) if @auto_wait.nil?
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
      @waiting = false
      @say.visible = false
      @center.visible = false
      @side.visible = false unless @side.nil?
      @say_pages = nil
      @say_stages = nil
      @say_wait = nil
      @reveal_page = nil
      unless @choices_win.nil?
        @choices_win.dispose
        @choices_win = nil
      end
      @menu_end = nil
      # A python block paused at a wait is not resumed past the rollback.
      @py_task = nil
      clear_shown
      if st["bg"] == @bg_rel
        # Unchanged: keep the stretched bitmap instead of reloading it.
        st = st.dup
        st["bg"] = nil
      elsif st["bg"].nil?
        @bg.bitmap = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
        @bg_rel = nil
      end
      (@history_count - st["history"]).times { @history.pop unless @history.empty? }
      @history_count = st["history"]
      @nvl_lines = st["nvl"].dup
      @nvl_on = st["nvl_on"]
      @nvl.visible = false
      @last_say = st["last_say"]
      # The store is rebuilt the way loading a slot does: defines and init
      # python, then the snapshot's vars over them.
      init_store
      restore_state(st)
      restore_music(st["music"])
      restore_screens(st["screens"])
      @screens_shown.each_value { |v| v.refresh(@store) }
      $stderr.puts "[RENPY-ROLLBACK] pc=#{@pc} steps=#{@rollback.size}"
      advance
    end

    def restore_music(m)
      return if m == @music
      if m.nil?
        RGSS::Audio.bgm_stop
        @playlist = nil
      else
        # A playlist comes back as its one track then playing.
        @playlist = [m[0]]
        @music_vol = m[1]
        start_track(0)
      end
      @music_queue = []
      @music = m
      $stderr.puts "[RENPY-ROLLBACK] music #{m.nil? ? 'stopped' : m[0]}"
    end

    # Shown screens back to the snapshot's names; a re-shown screen starts
    # over from the restored store.
    def restore_screens(names)
      (@screens_shown.keys - names).each { |name| hide_screen(name) }
      (names - @screens_shown.keys).each { |name| show_screen(name) }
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
      pref = @store["preferences.text_cps"]
      pref = @store["config.default_text_cps"] unless pref.is_a?(Numeric)
      pref.is_a?(Numeric) ? pref.to_f : 0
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
      if RGSS::Input.trigger?(RGSS::Input::B) || RGSS::Input.trigger?(RGSS::Input::R)
        @history_win.dispose
        @history_win = nil
        $stderr.puts "[RENPY-HISTORY] closed"
      elsif (RGSS::Input.trigger?(RGSS::Input::UP) || RGSS::Input.repeat?(RGSS::Input::UP)) && @history_top > 0
        @history_top -= 1
        draw_history
      elsif (RGSS::Input.trigger?(RGSS::Input::DOWN) || RGSS::Input.repeat?(RGSS::Input::DOWN)) &&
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
        used += history_layout(c, @history[i - 1])[1].size * ROW_H + 2
        break if used > history_avail
        i -= 1
      end
      [i, @history.size - 1].min
    end

    def draw_history
      c = @history_win.contents
      c.clear
      white = RGSS::Color.new(255, 255, 255, 255)
      y = 8
      i = @history_top
      while i < @history.size
        name, color, _text = @history[i]
        x, rows = history_layout(c, @history[i])
        # The first entry always draws, clipped if it is taller than the page.
        break if i > @history_top && y + rows.size * ROW_H > history_avail + 8
        unless name.nil? || name.empty?
          c.font.color = color.nil? ? white : parse_color(color)
          c.draw_text(8, y, c.width - 16, ROW_H, name)
        end
        draw_rows(c, x, y, c.width - 8 - x, rows)
        y += rows.size * ROW_H + 2
        i += 1
      end
      $stderr.puts "[RENPY-HISTORY] lines #{@history_top + 1}-#{i} of #{@history.size}"
    end
  end
end
