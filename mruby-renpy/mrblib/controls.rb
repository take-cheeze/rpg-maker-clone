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
    end

    # Called at every say and menu before it shows: the state to come back
    # to is the one that produced this interaction. Same fields as
    # save_state's slot (parse_save's shape), held in memory.
    def record_interaction(ch, raw, extending = false)
      vars = []
      @store.each { |name, v| vars.push([name, Renpy::Expr.repr(v)]) unless @constants[name] }
      @rollback.push({ "pc" => @pc, "call" => @call_stack.dup, "bg" => @bg_rel, "shown" => @shown_rel.to_a,
                       "at" => @shown_at.to_a, "vars" => vars, "nvl" => @nvl_lines.dup, "nvl_on" => @nvl_on,
                       "last_say" => @last_say, "history" => @history_count })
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
      if RGSS::Input.press?(RGSS::Input::CTRL)
        @skip_wait -= 1
        if @skip_wait <= 0
          @skip_wait = SKIP_FRAMES
          $stderr.puts "[RENPY-SKIP] pc=#{@pc}"
          confirm_say
        end
        return true
      end
      # A fresh hold confirms on its first frame.
      @skip_wait = 0
      return false unless @auto
      @auto_wait = Renpy.auto_forward_frames(@auto_text) if @auto_wait.nil?
      @auto_wait -= 1
      return false if @auto_wait > 0
      @auto_wait = nil
      confirm_say
      true
    end

    # Restores the interaction before the current one and shows it again;
    # its replay re-records it. Rolling forward is not kept. Audio and shown
    # screens stay as they are.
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
      unless @choices_win.nil?
        @choices_win.dispose
        @choices_win = nil
      end
      @menu_end = nil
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
      @screens_shown.each_value { |v| v.refresh(@store) }
      $stderr.puts "[RENPY-ROLLBACK] pc=#{@pc} steps=#{@rollback.size}"
      advance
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
