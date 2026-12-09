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
      # The open preferences screen; the shown line's seen-before flag and
      # the seen-lines table (read at the first line).
      @prefs = nil
      @line_seen = false
      @seen = nil
      # renpy.input's open entry: [prompt, Renpy::TextEntry, window].
      @text_input = nil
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
      @store.each do |name, v|
        vars.push([name, Renpy::Python.snapshot(v, memo)]) unless @constants[name] || Renpy.unrolled?(name)
      end
      @rollback.push({ "pc" => @pc, "call" => @call_stack.dup, "bg" => @bg_rel, "shown" => @shown_rel.to_a,
                       "at" => @shown_at.to_a, "vars" => vars, "live" => true, "nvl" => @nvl_lines.dup, "nvl_on" => @nvl_on,
                       "last_say" => @last_say, "history" => @history_count, "scope" => scope_entries,
                       "music" => music_state, "voice" => @voice_next, "screens" => @screens_shown.keys })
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
      kept = Renpy.unrolled_entries(@store)
      init_store
      restore_state(st)
      kept.each { |name, v| @store[name] = v }
      # The line's pending voice plays again as it is re-shown.
      @voice_next = st["voice"]
      restore_screens(st["screens"])
      @screens_shown.each_value { |v| v.refresh(@store) }
      $stderr.puts "[RENPY-ROLLBACK] pc=#{@pc} steps=#{@rollback.size}"
      advance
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
        used += history_layout(c, @history[i - 1])[1].size * ROW_H + 2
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
    # nothing, so it keeps the default and its run stays fixed.
    def open_text_input(prompt, entry)
      return false if @probe
      w = RGSS::Graphics.width * 2 / 3
      h = ROW_H * 2 + 40
      win = RenpyVN.text_window((RGSS::Graphics.width - w) / 2, (RGSS::Graphics.height - h) / 2, w, h)
      win.z = HISTORY_Z
      @text_input = [prompt, entry, win]
      $stderr.puts "[RENPY-INPUT] #{prompt.inspect}: typing, default #{entry.text.inspect}"
      draw_text_input
      true
    end

    def update_text_input
      _prompt, entry, win = @text_input
      return unless entry.feed(RGSS::Input.text)
      unless entry.done?
        draw_text_input
        return
      end
      win.dispose
      @text_input = nil
      $stderr.puts "[RENPY-INPUT] entered #{entry.text.inspect}"
      advance
    end

    def draw_text_input
      prompt, entry, win = @text_input
      c = win.contents
      c.clear
      c.font.color = RGSS::Color.new(255, 255, 255, 255)
      c.draw_text(4, 4, c.width - 8, ROW_H, prompt)
      c.draw_text(4, 4 + ROW_H, c.width - 8, ROW_H, "#{entry.text}_")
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

# ---- Preferences: the player's settings, kept in persistent data so they
# outlive the run and are left alone by rollback and save slots.
module Renpy
  PREF_KEY = "persistent._preferences.".freeze
  # Ren'Py's preference bars: text speed 0..200 cps with the top meaning
  # instant (max_is_zero), auto-forward time 0..40 s, volumes 0..1.
  TEXT_CPS_RANGE = 200
  AFM_RANGE = 40
  PREF_VOLUMES = { "music volume" => "music", "sound volume" => "sfx", "voice volume" => "voice" }.freeze
  # Preference(name, value) names this backend runs.
  PREF_NAMES = (["display", "skip", "after choices", "text speed", "auto-forward time", "auto-forward"] +
                PREF_VOLUMES.keys).freeze
  # preferences.<field> a script assignment keeps as the player's.
  PREF_FIELDS = %w[text_cps afm_time fullscreen skip_unseen skip_after_choices].freeze

  # Store names that rollback carries over instead of restoring.
  def self.unrolled?(name)
    name.start_with?(PREF_KEY)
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
    channel == "music" || channel == "voice" ? channel : "sfx"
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

  # Preference(name, value) as [field, new value]; nil when this backend
  # does not run it. Bars pass numbers, buttons the mode words.
  def self.preference_target(store, name, value)
    case name
    when "display"
      return nil unless %w[window fullscreen toggle].include?(value)
      ["fullscreen", value == "toggle" ? !Expr.truthy?(pref(store, "fullscreen", false)) : value == "fullscreen"]
    when "skip"
      return nil unless %w[seen all toggle].include?(value)
      ["skip_unseen", value == "toggle" ? !Expr.truthy?(pref(store, "skip_unseen", false)) : value == "all"]
    when "after choices"
      return nil unless %w[stop skip toggle].include?(value)
      ["skip_after_choices", value == "toggle" ? !Expr.truthy?(pref(store, "skip_after_choices", false)) : value == "skip"]
    when "text speed"
      value.is_a?(Numeric) ? ["text_cps", value.to_i] : nil
    when "auto-forward time"
      value.is_a?(Numeric) ? ["afm_time", value] : nil
    else
      mixer = PREF_VOLUMES[name]
      mixer.nil? || !value.is_a?(Numeric) ? nil : ["volume:#{mixer}", value]
    end
  end

  # Runs Preference(name, value) on the player's settings: the mixer whose
  # volume changed, true, or false (logged) when it is not run here.
  def self.apply_preference(store, dir, name, value)
    t = preference_target(store, name, value)
    if t.nil?
      $stderr.puts "[RENPY-PREFS] Preference(#{name.inspect}, #{Expr.repr(value)}): not supported; ignored"
      return false
    end
    field, v = t
    if field.start_with?("volume:")
      mixer = field[7, field.size - 7]
      set_pref_volume(store, dir, mixer, v)
      return mixer
    end
    if field == "fullscreen" && v
      $stderr.puts "[RENPY-PREFS] display fullscreen: this display has no fullscreen mode; stays windowed"
      v = false
    end
    set_pref(store, dir, field, v)
    true
  end

  # A Preference button is selected while its value is the current one; a
  # toggle while the setting is on.
  def self.preference_selected?(store, name, value)
    t = preference_target(store, name, value)
    return false if t.nil? || t[0].start_with?("volume:")
    cur = pref(store, t[0])
    return Expr.truthy?(cur) if value == "toggle"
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
      mixer = PREF_VOLUMES[name]
      mixer.nil? ? nil : { value: pref_volume(store, mixer), range: 1.0, step: 0.1, max_is_zero: false }
    end
  end
end

class RenpyVN
  # The preferences screen: the game's `screen preferences` when the subset
  # draws it and it changes a preference here, else a built-in one. Modal;
  # Return() or cancel closes it.
  class PrefsMenu
    ACTIONS = %w[Preference Return Hide SetVariable ToggleVariable SetScreenVariable ToggleScreenVariable
                 NullAction].freeze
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
        name != "Preference" || Renpy::PREF_NAMES.include?(Renpy.literal_of(args[0].to_s))
      end
    end

    def self.builtin_screen
      @builtin ||= Renpy::Script.parse(BUILTIN, "<preferences>").screens["preferences"]
    end

    # checked: action source -> selected?; on_change(name, value) applies
    # one Preference action.
    def initialize(project, store, checked, on_change)
      @project = project
      @store = store
      @on_change = on_change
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
      it = @view.update
      if it.nil? || it.action.nil?
        return it.nil? && RGSS::Input.trigger?(RGSS::Input::B) ? close : nil
      end
      done = false
      Renpy.screen_actions(it.action).each do |name, args|
        case name
        when "Preference"
          v = args.size > 1 ? Renpy::Expr.value(args[1], it.scope) : nil
          @on_change.call(Renpy.literal_of(args[0].to_s), v)
        when "Return", "Hide"
          done = true
        when "NullAction"
          nil
        else
          RenpyVN.screen_set(name, args, it.scope, @store, @view)
        end
      end
      return close if done
      @view.refresh(@store)
      nil
    end

    def dispose
      @view.dispose
    end

    private

    def close
      @view.dispose
      $stderr.puts "[RENPY-PREFS] closed"
      :close
    end

    def make_view(sc, checked)
      v = ScreenView.new(@project, sc, @store, true, nil, lambda { |src| PrefsMenu.runs?(src) })
      v.z = Z
      v.checked = checked
      v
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
      Renpy.screen_actions(it.action).any? { |name, _a| name == "Preference" }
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

    def open_preferences
      return unless @prefs.nil?
      @prefs = PrefsMenu.new(@project, @store, lambda { |src| action_checked?(src) },
                             lambda { |name, v| change_preference(name, v) })
    end

    def update_prefs
      return if @prefs.update.nil?
      @prefs = nil
      @overlays.each { |v| v.refresh(@store) }
    end

    # Whether a button's action shows as selected: a toggle that is on, or a
    # Preference at its current value.
    def action_checked?(src)
      Renpy.screen_actions(src).any? do |name, args|
        next false if args.nil?
        case name
        when "Skip" then @skip_on == true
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
      if name == "auto-forward"
        @auto = value == "toggle" ? !@auto : value == "enable"
        @auto_wait = nil
        $stderr.puts "[RENPY-AUTO] #{@auto ? 'on' : 'off'}"
        return true
      end
      r = Renpy.apply_preference(@store, @project.dir, name, value)
      @auto_wait = nil
      follow_music_volume if r == "music"
      r != false
    end

    # The playing track at the music mixer's new volume.
    def follow_music_volume
      return if @music.nil?
      @music_vol = audio_volume("music", @music_rel)
      RGSS::Audio.bgm_volume(@music_vol)
      @music = [@music[0], @music_vol]
    end

    # preferences.set_volume(mixer, volume) / set_mixer from a script line.
    def run_pref_volume_call(arg_src)
      pos, kw = Renpy.screen_arg_values(arg_src, @store)
      mixer = pos[0] || kw["mixer"]
      v = pos[1] || kw["volume"]
      if !mixer.is_a?(String) || !v.is_a?(Numeric)
        $stderr.puts "[RENPY-PREFS] set_volume(#{arg_src}): needs a mixer name and a number"
        return
      end
      mixer = "sfx" if mixer == "sound"
      Renpy.set_pref_volume(@store, @project.dir, mixer, v)
      follow_music_volume if mixer == "music"
    end

    # A script's `preferences.field = v` becomes the player's value, as the
    # preferences object is persistent in Ren'Py.
    def pref_assigned(name)
      field = name["preferences.".size, name.size]
      Renpy.set_pref(@store, @project.dir, field, @store[name]) if Renpy::PREF_FIELDS.include?(field)
    end
  end
end
