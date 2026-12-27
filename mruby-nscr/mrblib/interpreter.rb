# The NScripter command interpreter: runs a NScr::Script until it has to wait
# (a click, a choice, a delay, an effect) and queues what the screen and the
# audio should do in #ops, which the runtime shell drains. It draws nothing
# itself, so it runs headless.
module NScr
  class Interpreter
    # Statements one #run may execute before it yields the frame.
    STEP_BUDGET = 100_000

    SPACE = 0x20
    TAB = 0x09
    BANG = 0x21
    QUOTE = 0x22
    HASH = 0x23
    DOLLAR = 0x24
    PERCENT = 0x25
    AMP = 0x26
    PIPE = 0x7c
    LPAREN = 0x28
    RPAREN = 0x29
    STAR = 0x2a
    PLUS = 0x2b
    COMMA = 0x2c
    MINUS = 0x2d
    SLASH = 0x2f
    COLON = 0x3a
    SEMI = 0x3b
    LT = 0x3c
    EQ = 0x3d
    GT = 0x3e
    QUESTION = 0x3f
    AT = 0x40
    LBRACKET = 0x5b
    BACKSLASH = 0x5c
    RBRACKET = 0x5d
    UNDERSCORE = 0x5f
    CARET = 0x5e
    BACKQUOTE = 0x60
    TILDE = 0x7e

    ZENKAKU_DIGITS = %w[０ １ ２ ３ ４ ５ ６ ７ ８ ９].freeze

    # Settings and features that change nothing this interpreter models; their
    # arguments are skipped.
    NOOPS = %w[
      abssetcursor arc autoclick automode autosaveoff autosaveon bdown btndown
      btnnowindowerase clickvoice defaultfont defbgmvol defmp3vol defsevol
      defvoicevol deletemenu dsound effectblank effectcut erasetextbtn filelog
      getskipoff globalon h_indentstr h_ligate h_rendering insertmenu intlimit
      kidokumode kidokuskip killmenu labellog language linepage linkcolor
      lookbackbutton lookbackcolor lookbackflush lookbackvoice maxkaisoupage
      menu_full menu_window menuselectcolor menuselectvoice menusetwindow
      mode_ext mode_saya mode_wave_demo mousecursor nsa nsadir ofscpy play
      playonce r_trap repaint resetmenu roff rubyoff rubyon savedir saveoff
      saveon savepoint selectcolor selectvoice setcursor shadedistance spfont
      textspeeddefault versionstr windowback windoweffect
    ].freeze

    GLOBALS_FILE = "nscr_global.sav".freeze
    DEFAULT_RMENU = [%w[スキップ skip], %w[セーブ save], %w[ロード load], %w[回想 lookback],
                     %w[ウィンドウ消去 windowerase], %w[リセット reset]].freeze

    # rmenu: [label, kind] rows of the right-click menu. save_names: the
    # titles of the save and load screens and the word before a slot's number.
    attr_reader :ops, :script, :unsupported, :errors, :rmenu, :save_names, :save_slots, :store
    # skipping: whether the player is skipping, for `isskip`.
    attr_accessor :clock_ms, :skipping
    # What the player holds and points at, for isdown and getmousepos.
    attr_accessor :mouse_down, :mouse_x, :mouse_y
    # For a button wait: its time limit in ms or nil, the keys it answers to
    # besides the usual ones (getenter, getcursor, ..), whether it is a
    # textbtnwait, and whether the wheel, Esc and Space count.
    attr_reader :button_ms, :button_keys, :text_buttons, :wheel, :esc_space
    # For a bexec: whether it answers to the cursor keys, and whether a
    # sprite's transparent part is no button.
    attr_reader :bcursor, :btrans
    # The input the last button wait ended on, for checkkey, until the player
    # lets go of it (#release_key): scripts loop on it to wait for that.
    attr_reader :last_key

    # Auto mode: whether the player has it on, how long it shows a page in ms
    # (negative: for each character), and the characters shown at the last
    # click wait.
    attr_accessor :auto
    attr_reader :auto_ms, :said_chars
    # The game's plugin DLLs (Plugins); the runtime gives it a host.
    attr_accessor :plugins
    # What getret answers next.
    attr_writer :ret_int

    LOG_PAGES = 50
    AUTO_MS = 3_000
    # File types read without the plugin that a script declares for them.
    PLUGIN_TYPES = %w[png jpg jpeg bmp spb wav ogg mp3 mid nbz].freeze

    # dir: the game directory `fchk` looks files up in, or nil.
    def initialize(script, dir = nil)
      @script = script
      @lines = script.lines
      @dir = dir
      @ops = []
      @nums = {}
      @strs = {}
      @arrays = {}
      @numalias = {}
      @stralias = {}
      @subs = {}
      @effects = {}
      @noops = {}
      NOOPS.each { |name| @noops[name] = true }
      @unsupported = {}
      @errors = []
      @stack = []
      @label_log = {}
      @clickstr = {}
      @clickstr_lines = 0
      @clock_ms = 0
      @timer_base = 0
      @ended = false
      @in_text = false
      @pending = []
      @text_log = ""
      @after_click = nil
      @fresh_page = false
      @select = nil
      @spbtns = {}
      @exbtn_default = nil
      @btn_image = nil
      @btns = {}
      @button_target = nil
      @bsp = {}
      @bdef = []
      @bcursor = false
      @btrans = false
      @bexec_ms = nil
      @bexec_target = nil
      @bexec_hover = nil
      @bexec_applied = false
      @textgosub = nil
      @csel = []
      @loadgosub = nil
      @pretextgosub = nil
      @tag = nil
      # a `.utf` script is Ponscripter's: `^` marks text, `~...~` styles it
      @ponscripter = script.sources.any? do |path|
        lower = path.downcase
        lower.end_with?(".utf") || lower.end_with?("pscript.dat")
      end
      @windows = {}
      @fonts = {}
      @fontstyle = nil
      reset_style
      @text_wait = nil
      @skipping = false
      @reported = {}
      @auto = false
      @auto_ms = AUTO_MS
      @said_chars = 0
      @ret_int = 0
      @ret_str = ""
      @dlls = nil
      @unknown_dlls = {}
      @plugins = Plugins.new
      @scene_monocro = nil
      @scene_nega = 0
      @mouse_down = false
      @mouse_x = 0
      @mouse_y = 0
      @button_ms = nil
      @button_keys = {}
      @text_buttons = false
      @button_since = 0
      @button_took = 0
      @last_key = ""
      @wheel = false
      @esc_space = false
      @field_target = nil
      @dialog_target = nil
      @dialog_yes = false
      # what `luasub` and `luacall` name (lua.rb)
      @lua = nil
      @lua_host = nil
      @lua_subs = {}
      @lua_calls = {}
      # what `dwaveload` and NSOggLoad put on a channel
      @sounds = {}
      @lua_fiber = nil
      # what NSCALL_close interrupted, while it runs
      @lua_closing = nil
      @lua_function = nil
      @lua_from = nil
      @lua_after = false
      @lua_moved = false
      @lua_jump = false
      @lua_inside = false
      @lua_nowait = false
      @lua_stop = false
      @lua_tagged = false
      @lua_text_from = nil
      @lua_animating = false
      @lua_animated = 0
      @lua_interval = 15
      @lua_frame = -1
      @lua_polled = 0
      @lua_splines = {}
      # NSDDLL's [dll, function] pairs, and whether Lua has drawn by itself
      @lua_procs = []
      @lua_drew = false
      # callbacks for when the stopped function is gone
      @lua_due = []
      @statement_pos = 0
      @log = []
      @save_note = ""
      @trap = nil
      @rmenu = DEFAULT_RMENU
      @rmode = true
      @save_names = %w[セーブ ロード しおり]
      @save_slots = 9
      @store = nil
      @globals_dirty = false
      @page = []
      @held = nil
      @scene_bg = nil
      @scene_ld = {}
      @scene_sprites = {}
      @scene_sprites2 = {}
      @scene_bgm = nil
      @scene_wave = nil
      @scene_window = nil
      # ms, for each BGM start and stop to come
      @bgm_fade_in = 0
      @bgm_fade_out = 0
      @scene_transmode = nil
      @scene_underline = nil
      @color = "#ffffff"
      @tx = 0
      @ty = 0
      default_window
      start = script.labels["define"]
      load_line(start.nil? ? 0 : start)
    end

    def num(no)
      @nums[no] || 0
    end

    def str(no)
      @strs[no] || ""
    end

    # Height of the text font, for the screen that draws the characters.
    def font_height
      @fh
    end

    def ended?
      @ended
    end

    # 1-based line of the statement being run, for messages.
    def line_no
      @line + 1
    end

    # Runs until something has to wait. Returns the wait:
    #   [:click, text]     a click; `text` is what was shown since the last wait
    #                      (an `lrclick` adds true: a right click ends it)
    #   [:select, rows]    a choice; rows are [x, y, text]; answer with #choose
    #   [:button, pairs, picture, areas]  a button; pairs are [sprite, button]
    #                      and areas [button, x, y, w, h, sx, sy] of `picture`
    #                      (btndef / btn); answer with #press
    #   [:bexec, sprites]  a bexec button; report the sprite under the pointer
    #                      with #bexec_hover and answer with #bexec_answer
    #   [:dialog, text, title, ok]  a yes / no (ok: OK / Cancel; :ok: OK) box;
    #                      answer with #answer_dialog
    #   [:textfield, text, title, rect, font, limit]  typing over `text` in
    #                      rect [x1, y1, x2, y2] (nil: a box of its own, with
    #                      the title), at most `limit` characters unless 0;
    #                      answer with #answer_text
    #   [:system, kind]    a `systemcall` screen: "save", "load", "lookback", ..
    #   [:delay, ms, skippable]
    #   [:effect]          the [:effect, ...] op just queued has to finish; with
    #                      a true after it, a click ends it
    #   [:yield]           the step budget ran out; call again next frame
    #   [:end]
    # Every wait but :select, :button, :bexec, :dialog, :textfield, :yield and :end is answered with #resume.
    def run
      budget = STEP_BUDGET
      while budget > 0
        if @ended
          flush_globals
          return [:end]
        end
        unless @held.nil?
          flush_globals
          return @held
        end
        budget -= 1
        unless @lua_fiber.nil?
          wait = lua_step
          return wait if !wait.nil? && wait[0] == :yield
          @held = wait unless wait.nil?
          next
        end
        # a loadgame leaves the wait it restored in @held
        begin
          wait = @in_text ? run_text : step
        rescue Error => e
          raise Error, "line #{@line + 1}: #{e.message}"
        end
        @held = wait unless wait.nil?
      end
      [:yield]
    end

    def resume
      @held = nil
      if @after_click == :newpage
        new_page
        @fresh_page = true
      end
      @after_click = nil
    end

    # Answers a [:select] wait with the index of the row picked.
    def choose(index)
      sel = @select
      raise Error, "no choice is waiting" if sel.nil?
      raise Error, "choice #{index} of #{sel[1].size}" if index < 0 || index >= sel[1].size
      @select = nil
      @held = nil
      new_page
      case sel[0]
      when "selnum"
        assign(sel[2], index)
      when "selgosub"
        @stack << [:gosub, @line, @pos, nil, nil]
        jump_label(sel[1][index][1])
      else
        jump_label(sel[1][index][1])
      end
    end

    # Answers a [:button] wait: a button's number, 0 for a click on none of
    # them, -1 for a right click.
    # `key` is the input's name for checkkey.
    def press(value, key = "")
      raise Error, "no button wait" if @button_target.nil?
      button_done(key)
      assign(@button_target, value)
      @button_target = nil
      @held = nil
    end

    # While a [:bexec] wait lasts: the button sprite under the pointer, or
    # nil. Queues the ops its buttons' commands ask for.
    def bexec_hover(no)
      return if @bexec_applied && @bexec_hover == no
      @bexec_applied = true
      @bexec_hover = no
      @bdef.each { |cmd| bexec_run(cmd) } if no.nil?
      @bsp.each do |sprite, cmds|
        if cmds.nil?
          set_cell(sprite, sprite == no ? 1 : 0)
        else
          bexec_run(sprite == no ? cmds[1] : cmds[0])
        end
      end
    end

    # Answers a [:bexec] wait: "S<n>" with the sprite clicked, or a key's
    # name such as "RCLICK".
    def bexec_answer(result, sprite = nil)
      raise Error, "no bexec wait" if @bexec_target.nil?
      button_done(result)
      cmds = sprite.nil? ? nil : @bsp[sprite]
      bexec_run(cmds[2]) unless cmds.nil?
      assign(@bexec_target[0], result)
      assign(@bexec_target[1], sprite.nil? ? -1 : sprite) unless @bexec_target[1].nil?
      @bexec_target = nil
      @held = nil
    end

    # Whether the script's own click wait (`textgosub`) is running.
    def text_waiting?
      @stack.any? { |f| f[0] == :gosub && f[6] }
    end

    def release_key
      @last_key = ""
    end

    def answer_dialog(yes)
      @dialog_yes = yes
      assign(@dialog_target, yes ? 1 : 0) unless @dialog_target.nil?
      @dialog_target = nil
      @held = nil
    end

    # What was typed for `textfield` or `input`.
    def answer_text(text)
      raise Error, "no text field" if @field_target.nil?
      assign(@field_target, text)
      @field_target = nil
      @held = nil
    end

    # Whether a click during a delay or an effect jumps away (`trap`).
    # `trap2` catches clicks only while the player is skipping.
    def trap?(skipping = false)
      !@trap.nil? || (skipping && !@trap2.nil?)
    end

    def spring_trap(skipping = false)
      label = skipping && !@trap2.nil? ? @trap2 : @trap
      @trap = nil
      @trap2 = nil
      @after_click = nil
      @in_text = false
      @pending.clear
      @held = nil
      jump_label(label)
    end

    # Whether a right click opens the menu (`rmode 0` turns it off).
    def menu?
      @rmode
    end

    # Where saves are kept: an object with read(name) and write(name, data).
    # The variables from the script's global border up come from it at once.
    def store=(store)
      @store = store
      data = store.read(GLOBALS_FILE)
      return if data.nil?
      globals = Save.load(data)
      globals[:nums].each { |no, v| @nums[no] = v }
      globals[:strs].each { |no, v| @strs[no] = v }
    rescue Error => e
      report("#{GLOBALS_FILE}: #{e.message}")
    end

    def reset!
      @held = nil
      @select = nil
      @button_target = nil
      @bexec_target = nil
      @text_wait = nil
      @in_text = false
      @pending.clear
      cmd_reset
    end

    def self.slot_file(slot)
      "nscr_save#{slot}.sav"
    end

    # Saves the game as it stands, a wait in progress included.
    def save_slot(slot)
      raise Error, "saves have nowhere to go" if @store.nil?
      lua_notify("savepoint")
      lua_notify("save", slot)
      @store.write(Interpreter.slot_file(slot), Save.dump(snapshot))
      flush_globals
    end

    # A slot's save as stored, or nil.
    def slot_data(slot)
      data = @store.nil? ? nil : @store.read(Interpreter.slot_file(slot))
      data.nil? ? nil : Save.load(data)
    rescue Error => e
      report("slot #{slot}: #{e.message}")
      nil
    end

    def slot?(slot)
      !@store.nil? && !@store.read(Interpreter.slot_file(slot)).nil?
    end

    # When a slot was saved and the first words of its page, or nil without a
    # save.
    def slot_title(slot)
      save = slot_data(slot)
      return nil if save.nil?
      # saves made before slots had a time
      return save[:title] if save[:time].nil?
      _year, month, day, hour, min = save[:time]
      "#{month}/#{day} #{hour}:#{min.to_s.rjust(2, "0")}　#{save[:title]}"
    end

    # Goes back to a save: #run then rebuilds the screen and gives the wait the
    # save was made in.
    def load_slot(slot)
      data = @store.nil? ? nil : @store.read(Interpreter.slot_file(slot))
      raise Error, "slot #{slot} has no save" if data.nil?
      restore(Save.load(data))
      lua_notify("load", slot)
    end

    private

    # NScripter's own window for 640x480, scaled to the script's screen.
    def default_window
      w = @script.width
      @win_x = 8 * w / 640
      @win_y = 16 * w / 640
      @cols = 23
      @rows = 16
      @fw = 26 * w / 640
      @fh = @fw
      @sx = 0
      @sy = 2 * w / 640
    end


    # ---- cursor ----------------------------------------------------------

    def load_line(i)
      @line = i
      @src = i < @lines.size ? @lines[i] : ""
      @len = @src.bytesize
      @pos = 0
      @lua_tagged = false
    end

    def next_line
      load_line(@line + 1)
    end

    def peek
      @pos < @len ? @src.getbyte(@pos) : nil
    end

    def skip_ws
      while @pos < @len
        b = @src.getbyte(@pos)
        break unless b == SPACE || b == TAB
        @pos += 1
      end
    end

    def digit?(b)
      !b.nil? && b >= 0x30 && b <= 0x39
    end

    def alpha?(b)
      !b.nil? && ((b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a))
    end

    def ident_start?(b)
      alpha?(b) || b == UNDERSCORE
    end

    def hex?(b)
      digit?(b) || (!b.nil? && ((b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)))
    end

    def read_ident
      from = @pos
      @pos += 1 while @pos < @len && Script.ident_byte?(@src.getbyte(@pos))
      @src.byteslice(from, @pos - from).downcase
    end

    def read_int
      v = 0
      while digit?(peek)
        v = v * 10 + (peek - 0x30)
        @pos += 1
      end
      v
    end

    # True when the word (lower case) is next and is not the start of a longer
    # identifier.
    def word_at?(word)
      n = word.bytesize
      return false if @pos + n > @len
      return false unless @src.byteslice(@pos, n).downcase == word
      after = @pos + n < @len ? @src.getbyte(@pos + n) : nil
      after.nil? || !Script.ident_byte?(after)
    end

    def expect(byte, what)
      skip_ws
      raise Error, "#{what} expected" unless peek == byte
      @pos += 1
    end

    def comma?
      skip_ws
      return false unless peek == COMMA
      @pos += 1
      true
    end

    def comma!
      raise Error, "`,` expected" unless comma?
    end

    # To the `:` that ends the statement, or the end of the line.
    def skip_statement
      quoted = false
      while @pos < @len
        b = @src.getbyte(@pos)
        if b == QUOTE
          quoted = !quoted
        elsif !quoted && (b == COLON || b == SEMI)
          @pos = @len if b == SEMI
          return
        end
        @pos += 1
      end
    end

    def jump_to(line, pos)
      @lua_jump = true
      load_line(line)
      @pos = pos
      @jumped = true
    end

    def jump_label(name)
      line = @script.labels[name]
      raise Error, "no label *#{name}" if line.nil?
      @label_log[name] = true
      jump_to(line, 0)
    end

    def label_arg
      skip_ws
      raise Error, "label expected" unless peek == STAR
      @pos += 1
      name = read_ident
      raise Error, "label name expected" if name.empty?
      name
    end

    # ---- expressions -----------------------------------------------------

    def num_expr
      v = num_term
      loop do
        skip_ws
        b = peek
        if b == PLUS
          @pos += 1
          v += num_term
        elsif b == MINUS
          @pos += 1
          v -= num_term
        else
          break
        end
      end
      v
    end

    def num_term
      v = num_factor
      loop do
        skip_ws
        if peek == STAR
          @pos += 1
          v *= num_factor
        elsif peek == SLASH
          @pos += 1
          v = Interpreter.div(v, num_factor)
        elsif word_at?("mod")
          @pos += 3
          v = Interpreter.rem(v, num_factor)
        else
          break
        end
      end
      v
    end

    # NScripter divides like C: toward zero.
    def self.div(a, b)
      raise Error, "division by zero" if b == 0
      q = a.abs / b.abs
      (a < 0) == (b < 0) ? q : -q
    end

    def self.rem(a, b)
      a - div(a, b) * b
    end

    def num_factor
      skip_ws
      b = peek
      if b == MINUS
        @pos += 1
        return -num_factor
      end
      if b == LPAREN
        @pos += 1
        v = num_expr
        expect(RPAREN, "`)`")
        return v
      end
      return read_int if digit?(b)
      if b == PERCENT
        @pos += 1
        return num(var_no)
      end
      if b == QUESTION
        @pos += 1
        ref = array_ref
        return array_get(ref[0], ref[1])
      end
      if ident_start?(b)
        name = read_ident
        raise Error, "#{name}: not a numalias" unless @numalias.key?(name)
        return @numalias[name]
      end
      raise Error, "number expected"
    end

    # The variable number after a `%`, `$` or `?`.
    def var_no
      b = peek
      return read_int if digit?(b)
      if b == PERCENT
        @pos += 1
        return num(var_no)
      end
      if b == LPAREN
        @pos += 1
        v = num_expr
        expect(RPAREN, "`)`")
        return v
      end
      if ident_start?(b)
        name = read_ident
        raise Error, "#{name}: not a numalias" unless @numalias.key?(name)
        return @numalias[name]
      end
      raise Error, "variable number expected"
    end

    # [number, indexes] of the array element after a `?`.
    def array_ref
      no = var_no
      idx = []
      while peek == LBRACKET
        @pos += 1
        idx << num_expr
        expect(RBRACKET, "`]`")
      end
      [no, idx]
    end

    def array_slot(no, idx)
      arr = @arrays[no]
      raise Error, "?#{no}: not dimensioned" if arr.nil?
      dims = arr[0]
      raise Error, "?#{no}: #{idx.size} of #{dims.size} indexes" unless idx.size == dims.size
      slot = 0
      idx.each_with_index do |v, i|
        raise Error, "?#{no}: index #{v} out of 0..#{dims[i] - 1}" if v < 0 || v >= dims[i]
        slot = slot * dims[i] + v
      end
      slot
    end

    def array_get(no, idx)
      # first, as it is what refuses an array that was never dimensioned
      slot = array_slot(no, idx)
      @arrays[no][1][slot]
    end

    def str_expr
      s = str_term
      loop do
        skip_ws
        break unless peek == PLUS
        @pos += 1
        s += str_term
      end
      s
    end

    def str_term
      skip_ws
      b = peek
      if b == QUOTE || b == BACKQUOTE
        @pos += 1
        from = @pos
        @pos += 1 while @pos < @len && @src.getbyte(@pos) != b
        s = @src.byteslice(from, @pos - from)
        @pos += 1 if @pos < @len
        # ONScripter-EN's mark for single-byte text, not part of it
        s = s.byteslice(1, s.bytesize - 1) if b == QUOTE && s.getbyte(0) == BACKQUOTE
        return s
      end
      if b == CARET && @ponscripter
        @pos += 1
        from = @pos
        @pos += 1 while @pos < @len && @src.getbyte(@pos) != CARET
        s = @src.byteslice(from, @pos - from)
        @pos += 1 if @pos < @len
        return untagged(s)
      end
      if b == DOLLAR
        @pos += 1
        return str(var_no)
      end
      if b == HASH
        raise Error, "colour expected" unless hex6_at?(@pos + 1)
        s = @src.byteslice(@pos, 7)
        @pos += 7
        return s
      end
      if ident_start?(b)
        name = read_ident
        raise Error, "#{name}: not a stralias" unless @stralias.key?(name)
        return @stralias[name]
      end
      raise Error, "string expected"
    end

    def hex6_at?(pos)
      return false if pos + 6 > @len
      6.times do |i|
        return false unless hex?(@src.getbyte(pos + i))
      end
      true
    end

    # True when a string, not a number, starts here.
    def str_next?
      skip_ws
      b = peek
      return true if b == QUOTE || b == DOLLAR || b == BACKQUOTE
      return false unless ident_start?(b)
      from = @pos
      name = read_ident
      @pos = from
      @stralias.key?(name) && !@numalias.key?(name)
    end

    # A variable to assign: [:num, no], [:str, no] or [:arr, no, indexes].
    def var_target
      skip_ws
      b = peek
      @pos += 1
      return [:num, var_no] if b == PERCENT
      return [:str, var_no] if b == DOLLAR
      if b == QUESTION
        ref = array_ref
        return [:arr, ref[0], ref[1]]
      end
      @pos -= 1
      raise Error, "variable expected"
    end

    def assign(target, value)
      case target[0]
      when :num
        @nums[target[1]] = value
        @globals_dirty = true if target[1] >= @script.global_border
      when :str
        @strs[target[1]] = value
        @globals_dirty = true if target[1] >= @script.global_border
      else
        @arrays[target[1]][1][array_slot(target[1], target[2])] = value
      end
    end

    def value_of(target)
      case target[0]
      when :num
        num(target[1])
      when :str
        str(target[1])
      else
        array_get(target[1], target[2])
      end
    end

    # Terms joined by `&` / `&&` and `|` / `||`, taken left to right. Every
    # term is read, so the statement after the condition starts in one place.
    def condition
      result = cond_term
      loop do
        skip_ws
        joiner = peek
        break unless joiner == AMP || joiner == PIPE
        @pos += 1
        @pos += 1 if peek == joiner
        term = cond_term
        result = joiner == AMP ? result && term : result || term
      end
      result
    end

    # a loose file; one packed in an archive is not seen
    def file?(name)
      !@dir.nil? && !NScr.find_file(@dir, name).nil?
    end

    def cond_term
      skip_ws
      if word_at?("fchk")
        @pos += 4
        name = str_expr
        return file?(name)
      end
      if word_at?("lchk")
        @pos += 4
        return @label_log.key?(label_arg)
      end
      if str_next?
        a = str_expr
        op = cmp_op
        return Interpreter.compare(op, a <=> str_expr)
      end
      a = num_expr
      op = cmp_op
      Interpreter.compare(op, a <=> num_expr)
    end

    def cmp_op
      skip_ws
      b = peek
      c = @pos + 1 < @len ? @src.getbyte(@pos + 1) : nil
      if (b == GT || b == LT || b == EQ || b == BANG) && c == EQ
        @pos += 2
        return b == EQ ? "==" : (b == GT ? ">=" : (b == LT ? "<=" : "!="))
      end
      if b == LT && c == GT
        @pos += 2
        return "!="
      end
      if b == GT || b == LT || b == EQ
        @pos += 1
        return b == EQ ? "==" : (b == GT ? ">" : "<")
      end
      raise Error, "comparison expected"
    end

    def self.compare(op, order)
      case op
      when "=="
        order == 0
      when "!="
        order != 0
      when ">"
        order > 0
      when "<"
        order < 0
      when ">="
        order >= 0
      else
        order <= 0
      end
    end

    # ---- statements ------------------------------------------------------

    def step
      if @line >= @lines.size
        @ended = true
        return nil
      end
      skip_ws
      b = peek
      if b.nil? || b == SEMI || b == STAR
        next_line
        return nil
      end
      if b == COLON || b == TILDE
        @pos += 1
        return nil
      end
      @statement_pos = @pos
      return command(read_ident) if ident_start?(b) && !@lua_tagged
      @suppress_newline = false
      return nil if !@lua_calls.empty? && lua_takes_text?
      unless @pretextgosub.nil? || @lua_calls.key?("tag")
        read_tag if b == LBRACKET
        @stack << [:gosub, @line, @pos, nil, nil, nil, true]
        jump_label(@pretextgosub)
        return nil
      end
      @in_text = true
      unless @fontstyle.nil?
        @slot = 0
        apply_tags(@fontstyle)
      end
      nil
    end

    # `[...]` before a line under pretextgosub is its tag, for gettag.
    def read_tag
      close = @pos + 1
      close += 1 while close < @len && @src.getbyte(close) != RBRACKET
      return if close >= @len
      @tag = @src.byteslice(@pos + 1, close - @pos - 1)
      @pos = close + 1
    end

    # gettag var,...: the parts of the tag between slashes, in turn.
    def cmd_gettag
      parts = @tag.nil? ? [] : @tag.split("/", -1)
      i = 0
      loop do
        target = var_target
        part = parts[i] || ""
        assign(target, target[0] == :str ? part : part.to_i)
        i += 1
        break unless comma?
      end
    end

    # allsphide leaves each sprite's own shown flag for allspresume.
    def hide_all_sprites(hidden)
      @scene_sprites.each do |no, sprite|
        @ops << [:vsp, no, !hidden] if sprite[4]
      end
    end

    # `_name` is the built-in command even where a defsub took its name.
    def command(name)
      @jumped = false
      wait = if name.size > 1 && name.start_with?("_")
               dispatch(name[1, name.size - 1])
             elsif @lua_subs.key?(name)
               @jumped = lua_start("NSCOM_" + name, [], [@line, @statement_pos], true)
               nil
             elsif @subs.key?(name)
               call_sub(name)
             else
               dispatch(name)
             end
      skip_statement unless @jumped
      wait
    rescue Error => e
      report("#{name}: #{e.message}")
      skip_statement
      nil
    end

    # Each message once: a script loops over its mistakes.
    def report(message)
      text = "line #{line_no}: #{message}"
      return if @reported.key?(text)
      @reported[text] = true
      @errors << text
      $stderr.puts "[NSCR] #{text}"
    end

    def dispatch(name)
      case name
      when "mov"
        target = var_target
        comma!
        assign(target, target[0] == :str ? str_expr : num_expr)
      when "add"
        target = var_target
        comma!
        assign(target, value_of(target) + (target[0] == :str ? str_expr : num_expr))
      when "sub"
        arith(name)
      when "mul"
        arith(name)
      when "div"
        arith(name)
      when "mod"
        arith(name)
      when "inc"
        target = var_target
        assign(target, value_of(target) + 1)
      when "dec"
        target = var_target
        assign(target, value_of(target) - 1)
      when "rnd"
        target = var_target
        comma!
        n = num_expr
        assign(target, n > 0 ? rand(n) : 0)
      when "rnd2"
        target = var_target
        comma!
        lo = num_expr
        comma!
        hi = num_expr
        assign(target, hi >= lo ? lo + rand(hi - lo + 1) : lo)
      when "itoa"
        target = var_target
        comma!
        assign(target, num_expr.to_s)
      when "atoi"
        target = var_target
        comma!
        assign(target, str_expr.to_i)
      when "len"
        target = var_target
        comma!
        assign(target, NScr.sjis_width(str_expr))
      when "mid"
        target = var_target
        comma!
        s = str_expr
        comma!
        from = num_expr
        comma!
        assign(target, NScr.sjis_slice(s, from, num_expr))
      when "cmp"
        target = var_target
        comma!
        a = str_expr
        comma!
        assign(target, a <=> str_expr)
      when "dim"
        cmd_dim
      when "movl"
        cmd_movl
      when "numalias"
        skip_ws
        alias_name = read_ident
        comma!
        @numalias[alias_name] = num_expr
        # how a script asks whether Ponscripter is running it
        assign([:num, @numalias[alias_name]], 1) if @ponscripter && alias_name.downcase == "ponscripter"
      when "stralias"
        skip_ws
        alias_name = read_ident
        comma!
        @stralias[alias_name] = str_expr
      when "defsub"
        skip_ws
        @subs[read_ident] = true
      when "luasub"
        skip_ws
        @lua_subs[read_ident] = true
      when "luacall"
        skip_ws
        kind = read_ident
        raise Error, "no callback #{kind}" unless LUA_CALLBACKS.include?(kind)
        @lua_calls[kind] = true
        @ops << [:hold_close] if kind == "close" || kind == "end"
      when "getparam"
        cmd_getparam
      when "effect"
        no = num_expr
        comma!
        builtin = num_expr
        ms = comma? ? num_expr : 0
        mask = comma? ? str_expr : nil
        @effects[no] = [builtin, ms, mask]
      when "game"
        lua_notify("reset")
        jump_label("start")
      when "goto"
        jump_label(label_arg)
      when "gosub"
        name = label_arg
        skip_statement
        @stack << [:gosub, @line, @pos, nil, nil]
        jump_label(name)
      when "return"
        cmd_return
      when "jumpf"
        cmd_jumpf
      when "jumpb"
        cmd_jumpb
      when "skip"
        n = num_expr
        jump_to(@line + n, 0)
      when "tablegoto"
        cmd_tablegoto
      when "if"
        cmd_if(false)
      when "notif"
        cmd_if(true)
      when "for"
        cmd_for
      when "next"
        cmd_next
      when "break"
        cmd_break
      when "end"
        @ended = true
      when "reset"
        cmd_reset
      when "br", "br2" # br2's line height, a percentage, is not used
        newline_text
      when "textclear"
        new_page
      when "click"
        skip_statement
        @jumped = true
        return click_wait(nil)
      when "wait"
        return delay_wait(false)
      when "delay"
        return delay_wait(true)
      when "resettimer"
        @timer_base = @clock_ms
      when "gettimer"
        assign(var_target, @clock_ms - @timer_base)
      when "setwindow", "setwindow3"
        cmd_setwindow
      when "lrclick"
        skip_statement
        @jumped = true
        # a right click ends it too, and makes this 0
        @ret_int = 1
        return click_wait(nil) + [true]
      when "isdown"
        assign(var_target, @mouse_down ? 1 : 0)
      when "getmousepos"
        target = var_target
        comma!
        assign(target, @mouse_x)
        assign(var_target, @mouse_y)
      when "btntime", "btntime2"
        @button_ms = num_expr
        num_expr if comma?
      when "btime"
        @bexec_ms = num_expr
        num_expr if comma?
      when "getbtntimer"
        assign(var_target, @button_took)
      when "usewheel"
        @wheel = true
      when "useescspc"
        @esc_space = true
      when "getenter", "getmclick", "getcursor", "getfunction", "getpage", "gettab", "getinsert", "getzxc"
        @button_keys[name] = true
      when "skipoff"
        @skipping = false
        @auto = false
        @ops << [:skipoff]
      when "itoa2"
        target = var_target
        comma!
        assign(target, Interpreter.wide_number(num_expr))
      when "automode_time"
        @auto_ms = num_expr
      when "spi", "soundpressplgin"
        declare_plugin(str_expr)
      when "exec_dll"
        exec_dll(str_expr)
      when "setlayer"
        cmd_setlayer
      when "layermessage"
        cmd_layermessage
      when "getret"
        target = var_target
        assign(target, target[0] == :str ? @ret_str : @ret_int)
      when "monocro"
        cmd_monocro
      when "nega"
        @scene_nega = num_expr
        @ops << [:nega, @scene_nega]
      when "blt"
        v = numbers(8)
        if @btn_image.nil?
          report("blt: no btndef picture")
        else
          @ops << [:blt, @btn_image, v]
        end
      when "isfull"
        assign(var_target, 0)
      when "texthide"
        @ops << [:textshow, false]
      when "textshow"
        @ops << [:textshow, true]
      when "yesnobox", "okcancelbox"
        return cmd_dialog(name == "okcancelbox")
      when "textfield"
        return cmd_textfield
      when "input"
        return cmd_input
      when "savetime"
        cmd_savetime
      when "getsavestr"
        target = var_target
        comma!
        save = slot_data(num_expr)
        assign(target, save.nil? ? "" : save[:note] || "")
      when "checkpage"
        target = var_target
        comma!
        assign(target, log_page(num_expr).nil? ? 0 : 1)
      when "getlog"
        target = var_target
        comma!
        assign(target, log_page(num_expr) || "")
      when "getlogtext"
        target = var_target
        comma!
        assign(target, (log_page(num_expr) || "").delete("\n"))
      when "gettaglog"
        # pages carry no tags here
        target = var_target
        comma!
        num_expr
        assign(target, "")
      when "getscreenshot"
        w = num_expr
        comma!
        @ops << [:screenshot, w, num_expr]
      when "savescreenshot", "savescreenshot2"
        @ops << [:savescreenshot, str_expr]
      when "deletescreenshot"
        @ops << [:screenshot, 0, 0]
      when "strsp", "strsph"
        cmd_strsp(name == "strsp")
      when "logsp", "logsp2"
        cmd_logsp(name == "logsp2")
      when "bar"
        cmd_bar
      when "prnum"
        cmd_prnum
      when "barclear"
        clear_own(BAR_SPRITES)
      when "prnumclear"
        clear_own(NUMBER_SPRITES)
      when "locate"
        x = num_expr
        comma!
        @ty = num_expr
        @tx = @ponscripter ? x * (@fw + @sx) : x * 2
        @dy = 0
      when "texton"
        @ops << [:texton]
      when "textoff"
        @ops << [:textoff]
      when "clickstr"
        cmd_clickstr
      when "caption"
        @ops << [:caption, str_expr]
      when "transmode"
        skip_ws
        @scene_transmode = read_ident
        @ops << [:transmode, @scene_transmode]
      when "humanz"
        num_expr
      when "underline"
        @scene_underline = num_expr
        @ops << [:underline, @scene_underline]
      when "bg"
        return cmd_bg
      when "ld"
        return cmd_ld
      when "cl"
        return cmd_cl
      when "print"
        return effect_wait(effect_arg)
      when "select"
        return cmd_select(name)
      when "selgosub"
        return cmd_select(name)
      when "selnum"
        return cmd_select(name)
      when "bgm"
        play_bgm(true)
      when "mp3loop"
        play_bgm(true)
      when "mp3"
        play_bgm(false)
      when "bgmonce"
        play_bgm(false)
      when "bgmstop"
        stop_bgm
      when "mp3stop"
        stop_bgm
      when "playstop"
        stop_bgm(0)
      when "bgmdownmode"
        @ops << [:bgmdownmode, num_expr != 0]
      when "loopbgm"
        intro = str_expr
        comma!
        @ops << [:loopbgm, intro, str_expr]
      when "loopbgmstop"
        @ops << [:loopbgm_stop]
      when "bgmfadein"
        @bgm_fade_in = num_expr
      when "mp3fadein"
        @bgm_fade_in = num_expr
      when "bgmfadeout"
        @bgm_fade_out = num_expr
      when "mp3fadeout"
        @bgm_fade_out = num_expr
      when "wave"
        play_wave(false)
      when "waveloop"
        play_wave(true)
      when "wavestop"
        stop_wave
      when "dwave"
        cmd_dwave(false)
      when "dwaveloop"
        cmd_dwave(true)
      when "dwavestop"
        skip_ws
        b = peek
        @ops << [:se_stop, b.nil? || b == COLON || b == SEMI ? -1 : sound_channel]
      when "dwaveload"
        channel = sound_channel
        comma!
        @sounds[channel] = str_expr
      when "dwaveplay"
        play_loaded(sound_channel, false)
      when "dwaveplayloop"
        play_loaded(sound_channel, true)
      when "chvol"
        channel = sound_channel
        comma!
        @ops << [:channel_volume, channel, num_expr]
      when "stop"
        # the dwave channels play on
        stop_bgm
        stop_wave
      when "lsp"
        cmd_lsp(true)
      when "lsph"
        cmd_lsp(false)
      when "csp"
        no = num_expr
        if no < 0
          @scene_sprites.clear
        else
          @scene_sprites.delete(no)
        end
        @ops << [:csp, no]
      when "vsp"
        no = num_expr
        comma!
        show_sprite(no, num_expr != 0)
      when "lsp2", "lsph2"
        cmd_lsp2(0, name == "lsp2")
      when "lsp2add"
        cmd_lsp2(1, true)
      when "lsp2sub"
        cmd_lsp2(2, true)
      when "csp2"
        no = num_expr
        if no < 0
          @scene_sprites2.clear
        else
          @scene_sprites2.delete(no)
        end
        @ops << [:csp2, no]
      when "vsp2"
        no = num_expr
        comma!
        shown = num_expr != 0
        sprite = @scene_sprites2[no]
        sprite[8] = shown unless sprite.nil?
        @ops << [:vsp2, no, shown]
      when "msp2"
        cmd_msp2(true)
      when "amsp2"
        cmd_msp2(false)
      when "mosaicout", "mosaicin"
        return cmd_mosaic(name == "mosaicin")
      when "mousemode"
        @ops << [:pointer, num_expr != 0]
      when "labelexist"
        target = var_target
        comma!
        assign(target, @script.labels.key?(label_arg) ? 1 : 0)
      when "msp"
        cmd_msp(true)
      when "amsp"
        cmd_msp(false)
      when "cell"
        no = num_expr
        comma!
        set_cell(no, num_expr)
      when "spbtn"
        no = num_expr
        comma!
        @spbtns[no] = num_expr
      when "exbtn"
        no = num_expr
        comma!
        @spbtns[no] = num_expr
        comma!
        str_expr
      when "exbtn_d"
        @exbtn_default = str_expr
      when "btndef"
        cmd_btndef
      when "btn"
        cmd_btn
      when "btnwait"
        return cmd_btnwait
      when "btnwait2"
        return cmd_btnwait
      when "trap"
        @trap = trap_target
      when "lr_trap"
        @trap = trap_target
      when "trap2"
        @trap2 = trap_target
      when "lr_trap2"
        @trap2 = trap_target
      when "bclear"
        @bsp = {}
        @bdef = []
        @bcursor = false
        @btrans = false
        @bexec_ms = nil
      when "bcursor"
        @bcursor = true
      when "btrans"
        @btrans = true
      when "bdef"
        @bdef << str_expr
      when "bsp"
        cmd_bsp
      when "bexec"
        return cmd_bexec
      when "textbtnwait"
        wait = cmd_btnwait
        @text_buttons = true
        return wait
      when "selectbtnwait"
        return cmd_btnwait
      when "textgosub"
        @textgosub = label_arg
      when "loadgosub"
        @loadgosub = label_arg
      when "defaultspeed"
        # slow, normal, fast: milliseconds a character; normal is the one used
        num_expr
        comma!
        @ops << [:defaultspeed, num_expr]
      when "textspeed"
        @ops << [:textspeed, num_expr]
      when "pretextgosub"
        @pretextgosub = label_arg
      when "nextcsel"
        assign(var_target, next_csel? ? 1 : 0)
      when "csel"
        return cmd_select("csel")
      when "getcselnum"
        assign(var_target, @csel.size)
      when "getcselstr"
        target = var_target
        comma!
        assign(target, csel_choice(num_expr)[0])
      when "cselbtn"
        cmd_cselbtn
      when "cselgoto"
        choice = csel_choice(num_expr)
        @csel.size.times do |i|
          next if @scene_sprites.delete(OWN_SPRITES + i).nil?
          @spbtns.delete(OWN_SPRITES + i)
          @ops << [:csp, OWN_SPRITES + i]
        end
        @csel = []
        new_page
        jump_label(choice[1])
      when "texec", "texec2"
        if @text_wait == :newpage
          new_page
          @fresh_page = true
        end
        @text_wait = nil
      when "ispage"
        assign(var_target, @text_wait == :newpage ? 1 : 0)
      when "getcursorpos"
        target = var_target
        comma!
        assign(target, char_x)
        assign(var_target, char_y)
      when "gettext"
        text = ""
        @page.each { |ch| text += ch[2] }
        assign(var_target, text)
      when "isskip"
        assign(var_target, @skipping ? 1 : (@auto ? 2 : 0))
      when "checkkey"
        target = var_target
        comma!
        assign(target, str_expr == @last_key ? 1 : 0)
      when "quake", "quakex", "quakey"
        return cmd_quake(name)
      when "bgmvol"
        @ops << [:volume, :bgm, num_expr]
      when "mp3vol"
        @ops << [:volume, :bgm, num_expr]
      when "sevol"
        @ops << [:volume, :se, num_expr]
      when "voicevol"
        @ops << [:volume, :voice, num_expr]
      when "rmenu"
        cmd_rmenu
      when "rmode"
        @rmode = num_expr != 0
      when "savename"
        names = [str_expr]
        comma!
        names << str_expr
        comma!
        names << str_expr
        @save_names = names
      when "savenumber"
        @save_slots = num_expr
      when "savegame", "savegame2"
        slot = num_expr
        @save_note = ""
        @save_note = str_expr if name == "savegame2" && comma?
        skip_statement
        @jumped = true
        begin
          save_slot(slot)
        rescue Error => e
          report("savegame: #{e.message}")
        end
      when "loadgame"
        load_slot(num_expr)
      when "savefileexist"
        target = var_target
        comma!
        assign(target, slot?(num_expr) ? 1 : 0)
      when "fileexist"
        target = var_target
        comma!
        assign(target, file?(str_expr) ? 1 : 0)
      when "spstr"
        apply_exbtn(str_expr)
      when "setwindow2"
        back = str_expr
        unless @scene_window.nil?
          @scene_window[4] = back
          @ops << @scene_window
        end
      when "h_mapfont"
        slot = num_expr
        comma!
        @fonts[slot] = str_expr
        skip_statement
        @jumped = true
      when "h_fontstyle"
        @fontstyle = str_expr
      when "h_defwindow"
        cmd_h_defwindow
      when "h_usewindow"
        cmd_h_usewindow
      when "h_centreline"
        cmd_h_centreline
      when "h_locate"
        cmd_h_locate
      when "erasetextwindow"
        @ops << [:erasetextwindow, num_expr != 0]
      when "gettag"
        cmd_gettag
      when "allsphide"
        hide_all_sprites(true)
      when "allspresume"
        hide_all_sprites(false)
      when "systemcall"
        return cmd_systemcall
      else
        return cmd_other(name)
      end
      nil
    end

    def cmd_other(name)
      if name.start_with?("mov") && name.size > 3 && digit?(name.getbyte(3))
        cmd_movn
        return nil
      end
      return nil if @noops.key?(name)
      seen = @unsupported[name] || 0
      @unsupported[name] = seen + 1
      report("#{name}: unsupported command") if seen == 0
      nil
    end

    def arith(name)
      target = var_target
      comma!
      a = value_of(target)
      b = num_expr
      v = case name
          when "sub"
            a - b
          when "mul"
            a * b
          when "div"
            Interpreter.div(a, b)
          else
            Interpreter.rem(a, b)
          end
      assign(target, v)
    end

    # movN %v,a,b,...: consecutive variables from %v.
    def cmd_movn
      target = var_target
      raise Error, "numeric variable expected" unless target[0] == :num
      no = target[1]
      while comma?
        @nums[no] = num_expr
        no += 1
      end
    end

    def cmd_dim
      skip_ws
      raise Error, "`?` expected" unless peek == QUESTION
      @pos += 1
      ref = array_ref
      dims = ref[1].map { |n| n + 1 }
      total = 1
      dims.each do |n|
        raise Error, "dimension #{n - 1}" if n < 1
        total *= n
      end
      @arrays[ref[0]] = [dims, Array.new(total, 0)]
    end

    # movl ?a,v0,v1,...: the array's elements in order.
    def cmd_movl
      skip_ws
      raise Error, "`?` expected" unless peek == QUESTION
      @pos += 1
      no = var_no
      arr = @arrays[no]
      raise Error, "?#{no}: not dimensioned" if arr.nil?
      i = 0
      while comma?
        v = num_expr
        raise Error, "?#{no}: more values than elements" if i >= arr[1].size
        arr[1][i] = v
        i += 1
      end
    end

    def call_sub(name)
      param_line = @line
      param_pos = @pos
      skip_statement
      @stack << [:gosub, @line, @pos, param_line, param_pos]
      jump_label(name)
      nil
    end

    # Reads the caller's arguments, in order, into the variables listed.
    def cmd_getparam
      frame = nil
      @stack.reverse_each do |f|
        if f[0] == :gosub
          frame = f
          break
        end
      end
      raise Error, "not in a defsub command" if frame.nil? || frame[3].nil?
      targets = [param_target]
      targets << param_target while comma?
      here_line = @line
      here_pos = @pos
      if frame[3].is_a?(String)
        # a command in an NSExec
        @src = frame[3]
        @len = @src.bytesize
      else
        load_line(frame[3])
      end
      @pos = frame[4]
      values = []
      targets.each_with_index do |target, i|
        comma! if i > 0 || frame[5]
        values << if target[0] == :ref
                    var_target[1]
                  else
                    target[0] == :str ? str_expr : num_expr
                  end
      end
      frame[4] = @pos
      frame[5] = true
      load_line(here_line)
      @pos = here_pos
      targets.each_with_index { |target, i| assign(target[0] == :ref ? target[1] : target, values[i]) }
    end

    # `i%n` / `s%n` take the number of the variable the caller named.
    def param_target
      skip_ws
      b = peek
      after = @pos + 1 < @len ? @src.getbyte(@pos + 1) : nil
      if (b == 0x69 || b == 0x73) && after == PERCENT
        @pos += 1
        return [:ref, var_target]
      end
      var_target
    end

    def cmd_return
      frame = @stack.pop
      frame = @stack.pop while !frame.nil? && frame[0] != :gosub
      raise Error, "return without gosub" if frame.nil?
      skip_ws
      if frame[6] || !frame[7].nil?
        # back into the text line a textgosub / pretextgosub left, or to the
        # wait a loadgosub ran ahead of
        jump_to(frame[1], frame[2])
        @in_text = frame[6] ? true : false
        @held = frame[7]
      elsif peek == STAR
        jump_label(label_arg)
      else
        jump_to(frame[1], frame[2])
      end
    end

    def cmd_tablegoto
      n = num_expr
      names = []
      names << label_arg while comma?
      jump_label(names[n]) if n >= 0 && n < names.size
    end

    def cmd_if(negate)
      ok = condition
      ok = !ok if negate
      next_line unless ok
      @jumped = true
    end

    def cmd_for
      target = var_target
      expect(EQ, "`=`")
      from = num_expr
      skip_ws
      raise Error, "`to` expected" unless word_at?("to")
      @pos += 2
      to = num_expr
      step = 1
      skip_ws
      if word_at?("step")
        @pos += 4
        step = num_expr
      end
      raise Error, "step 0" if step == 0
      assign(target, from)
      skip_statement
      @jumped = true
      if (step > 0 && from > to) || (step < 0 && from < to)
        leave_loop
      else
        @stack << [:for, @line, @pos, target, to, step]
      end
    end

    def cmd_next
      frame = @stack.last
      raise Error, "next without for" if frame.nil? || frame[0] != :for
      v = value_of(frame[3]) + frame[5]
      assign(frame[3], v)
      if (frame[5] > 0 && v > frame[4]) || (frame[5] < 0 && v < frame[4])
        @stack.pop
      else
        jump_to(frame[1], frame[2])
      end
    end

    def cmd_break
      frame = @stack.last
      raise Error, "break without for" if frame.nil? || frame[0] != :for
      @stack.pop
      skip_ws
      if peek == STAR
        jump_label(label_arg)
      else
        skip_statement
        @jumped = true
        leave_loop
      end
    end

    # Moves past the `next` that closes the loop whose body starts here.
    def leave_loop
      depth = 0
      while @line < @lines.size
        skip_ws
        b = peek
        if b.nil? || b == SEMI || b == STAR || !(ident_start?(b) || b == COLON || b == TILDE)
          next_line
          next
        end
        if b == COLON || b == TILDE
          @pos += 1
          next
        end
        name = read_ident
        if name == "for"
          depth += 1
        elsif name == "next"
          if depth == 0
            skip_statement
            return
          end
          depth -= 1
        end
        # an `if` carries on with the statements after its condition
        skip_statement unless name == "if" || name == "notif"
        skip_condition if name == "if" || name == "notif"
      end
      raise Error, "for without next"
    end

    # Past an `if` condition without evaluating it: to the first identifier
    # that is not part of an operand.
    def skip_condition
      quoted = false
      prev_operand = false
      while @pos < @len
        b = @src.getbyte(@pos)
        if b == QUOTE
          quoted = !quoted
          prev_operand = true
          @pos += 1
        elsif quoted
          @pos += 1
        elsif b == SEMI
          @pos = @len
        elsif b == SPACE || b == TAB
          @pos += 1
        elsif ident_start?(b)
          from = @pos
          name = read_ident
          if prev_operand && name != "mod"
            @pos = from
            return
          end
          prev_operand = name != "fchk" && name != "lchk" && name != "mod"
        elsif digit?(b) || b == RPAREN || b == RBRACKET
          prev_operand = true
          @pos += 1
        else
          prev_operand = false
          @pos += 1
        end
      end
    end

    def cmd_jumpf
      skip_statement
      line = @line
      pos = @pos
      while line < @lines.size
        at = Interpreter.tilde_from(@lines[line], pos)
        unless at.nil?
          jump_to(line, at + 1)
          return
        end
        line += 1
        pos = 0
      end
      raise Error, "jumpf without `~`"
    end

    def cmd_jumpb
      line = @line
      limit = @pos
      while line >= 0
        at = Interpreter.tilde_before(@lines[line], limit)
        unless at.nil?
          jump_to(line, at + 1)
          return
        end
        line -= 1
        limit = nil
      end
      raise Error, "jumpb without `~`"
    end

    # Offset of the first `~` of `src` at or after `from`, outside strings and
    # comments, or nil.
    def self.tilde_from(src, from)
      found = nil
      each_tilde(src) do |at|
        found = at if found.nil? && at >= from
      end
      found
    end

    # Offset of the last `~` of `src` before `limit` (nil: anywhere), or nil.
    def self.tilde_before(src, limit)
      found = nil
      each_tilde(src) do |at|
        found = at if limit.nil? || at < limit
      end
      found
    end

    def self.each_tilde(src)
      quoted = false
      i = 0
      n = src.bytesize
      while i < n
        b = src.getbyte(i)
        if b == QUOTE
          quoted = !quoted
        elsif !quoted
          break if b == SEMI
          yield i if b == TILDE
        end
        i += 1
      end
    end

    def cmd_reset
      lua_abandon
      border = @script.global_border
      @nums.delete_if { |no, _| no < border }
      @strs.delete_if { |no, _| no < border }
      @stack.clear
      @spbtns.clear
      @exbtn_default = nil
      reset_style
      @btns = {}
      @btn_image = nil
      @trap = nil
      @trap2 = nil
      @scene_bg = nil
      @scene_ld = {}
      @scene_sprites = {}
      @scene_sprites2 = {}
      @scene_bgm = nil
      @scene_wave = nil
      @scene_monocro = nil
      @scene_nega = 0
      @ops << [:reset] << [:bgm_stop, 0] << [:se_stop, -1] << [:bgmdownmode, false]
      new_page
      lua_notify("reset")
      jump_label("start")
    end

    # ---- text ------------------------------------------------------------

    def cmd_setwindow
      v = []
      11.times do |i|
        comma! if i > 0
        v << num_expr
      end
      comma!
      back = str_expr
      rect = []
      while comma?
        skip_ws
        # games leave a comma at the end of the line
        break if peek.nil? || peek == SEMI || peek == COLON
        rect << num_expr
      end
      set_window(v, back, rect)
    end

    def set_window(v, back, rect)
      @win_x = v[0]
      @win_y = v[1]
      @cols = v[2]
      @rows = v[3]
      @fw = v[4]
      @fh = v[5]
      @sx = v[6]
      @sy = v[7]
      @scene_window = [:window, v[5], v[9] != 0, v[10] != 0, back, rect]
      @ops << @scene_window
      new_page
    end

    # h_defwindow "name",x1,y1,x2,y2,size,pitch_x,pitch_y[,speed,bold,shadow],
    # back[,x1,y1,x2,y2]: Ponscripter's window in pixels, kept as setwindow's cells.
    def cmd_h_defwindow
      name = str_expr
      comma!
      n = []
      loop do
        skip_ws
        break if peek == QUOTE || peek == HASH || peek == DOLLAR
        n << num_expr
        comma!
      end
      raise Error, "h_defwindow: #{n.size} numbers before the background" if n.size < 7
      back = str_expr
      rect = []
      rect << num_expr while comma?
      x1, y1, x2, y2, size, sx, sy = n
      raise Error, "h_defwindow: no font size" if size + sx <= 0 || size + sy <= 0
      cols = (x2 - x1) / (size + sx)
      rows = (y2 - y1) / (size + sy)
      @windows[name] = [[x1, y1, cols, rows, size, size, sx, sy, 0, n[8] || 0, n[9] || 0], back, rect]
    end

    def cmd_h_usewindow
      name = str_expr
      window = @windows[name]
      raise Error, "h_usewindow: no window #{name}" if window.nil?
      set_window(window[0], window[1], window[2])
    end

    # h_centreline ^text: puts the cursor where that text would sit centred; the
    # script shows it next.
    def cmd_h_centreline
      skip_ws
      line = @src.byteslice(@pos, @len - @pos)
      width = line_width(line)
      @tx = width < right_edge ? (right_edge - width) / 2 : 0
      @pos = @len
      @jumped = true
    end

    # h_locate x,y: pixels from the window's text origin.
    def cmd_h_locate
      x = num_expr
      comma!
      y = num_expr
      @tx = x
      @ty = y / (@fh + @sy)
      @dy = y % (@fh + @sy)
    end

    def cmd_clickstr
      @clickstr = {}
      NScr.utf8_chars(str_expr).each { |ch| @clickstr[ch] = true }
      comma!
      @clickstr_lines = num_expr
    end

    def new_page
      unless @page.empty?
        @log << page_text
        @log.shift if @log.size > LOG_PAGES
      end
      @tx = 0
      @ty = 0
      @indent = 0
      @dy = 0
      @page = []
      @ops << [:clear]
    end

    # The page shown, its rows on lines of their own.
    def page_text
      out = ""
      row = nil
      @page.each do |ch|
        out += "\n" unless row.nil? || row == ch[1]
        row = ch[1]
        out += ch[2]
      end
      out
    end

    # The page n back, 0 being the one shown, or nil.
    def log_page(n)
      return page_text if n == 0
      n < 0 || n > @log.size ? nil : @log[@log.size - n]
    end

    def newline_text
      @tx = @indent
      @ty += 1
      @text_log << "\n"
    end

    def click_wait(after)
      @said_chars = NScr.utf8_chars(@text_log).size
      @after_click = after
      text = @text_log
      @text_log = ""
      [:click, text]
    end

    # A click wait of the text: the script's own (`textgosub`) when it has one,
    # which leaves the text line until its `return`.
    def text_wait(after)
      return click_wait(after) if @textgosub.nil?
      @said_chars = NScr.utf8_chars(@text_log).size
      text = @text_log
      @text_log = ""
      @ops << [:said, text] unless text.empty?
      @text_wait = after
      @stack << [:gosub, @line, @pos, nil, nil, nil, true]
      jump_label(@textgosub)
      @in_text = false
      nil
    end

    def delay_wait(skippable)
      ms = num_expr
      skip_statement
      @jumped = true
      [:delay, ms, skippable]
    end

    # One text line, from @pos: stops at each wait and carries on from there.
    def run_text
      loop do
        wait = place_pending
        return wait unless wait.nil? && @in_text
        break if @pos >= @len
        wrap_word if english_line?
        break if @pos >= @len
        b = @src.getbyte(@pos)
        if b == AT
          @pos += 1
          return text_wait(nil)
        elsif b == BACKSLASH
          @pos += 1
          return text_wait(:newpage)
        elsif b == SLASH && @pos == @len - 1
          @pos += 1
          @suppress_newline = true
        elsif b == BANG && text_control?
          wait = text_control
          return wait unless wait.nil?
        elsif b == HASH && hex6_at?(@pos + 1)
          @color = @src.byteslice(@pos, 7).downcase
          @pos += 7
        elsif (b == PERCENT || b == QUESTION) && text_variable?
          text_number
        elsif b == DOLLAR
          @pos += 1
          @pending.concat(NScr.utf8_chars(str(var_no)))
        elsif b == BACKQUOTE || (b == CARET && @ponscripter)
          @pos += 1
        elsif b == TILDE && @ponscripter
          style_tags
        elsif b == HASH && @ponscripter && @src.getbyte(@pos + 1) == HASH
          @pos += 2
          @pending << "#"
        elsif @ponscripter && braced_variable?
          braced_variable
        elsif b == UNDERSCORE && clickstr_at?(@pos + 1)
          @pos += 1
          @pending << next_char
        else
          ch = next_char
          @pending << ch
          if @clickstr.key?(ch) && !clickstr_at?(@pos) && !click_mark_at?(@pos)
            wait = place_pending
            return wait unless wait.nil? && @in_text
            return text_wait(@ty >= @rows - @clickstr_lines ? :newpage : nil)
          end
        end
      end
      # a line that ends on its page break leaves no empty row on the next page
      newline_text unless @suppress_newline || @fresh_page
      @fresh_page = false
      @in_text = false
      next_line
      nil
    end

    # A translation's line, written after a backquote, breaks between words.
    def english_line?
      i = 0
      i += 1 while i < @len && (@src.getbyte(i) == SPACE || @src.getbyte(i) == TAB)
      @src.getbyte(i) == BACKQUOTE || (@ponscripter && @src.getbyte(i) == CARET)
    end

    # A `^...^` string without its style blocks.
    def untagged(s)
      out = ""
      inside = false
      NScr.utf8_chars(s).each do |ch|
        if ch == "~"
          inside = !inside
        elsif !inside
          out += ch
        end
      end
      out
    end

    # At the start of a word that would cross the edge, starts the next row; a
    # space that would is dropped.
    def wrap_word
      edge = right_edge
      if @src.getbyte(@pos) == SPACE
        if @tx >= edge
          # not drawn, but still between the two words in the log
          @text_log << " "
          @pos += 1
        end
        return
      end
      return if @tx == 0 || (@pos > 0 && @src.getbyte(@pos - 1) != SPACE)
      i = @pos
      width = 0
      while i < @len
        b = @src.getbyte(i)
        break if b == SPACE || b == AT || b == BACKSLASH || (b == TILDE && @ponscripter)
        n = NScr.utf8_len(b)
        width += advance(@src.byteslice(i, n))
        i += n
      end
      newline_text if @tx + width > edge && width <= edge
    end

    def next_char
      n = NScr.utf8_len(@src.getbyte(@pos))
      ch = @src.byteslice(@pos, n)
      @pos += n
      ch
    end

    def clickstr_at?(pos)
      return false if pos >= @len || @clickstr.empty?
      @clickstr.key?(@src.byteslice(pos, NScr.utf8_len(@src.getbyte(pos))))
    end

    def click_mark_at?(pos)
      return false if pos >= @len
      b = @src.getbyte(pos)
      b == AT || b == BACKSLASH
    end

    # `!sd`, `!s<n>`, `!w<n>` or `!d<n>` at @pos.
    def text_control?
      c = @pos + 1 < @len ? @src.getbyte(@pos + 1) : nil
      d = @pos + 2 < @len ? @src.getbyte(@pos + 2) : nil
      return true if c == 0x73 && (d == 0x64 || digit?(d))
      (c == 0x77 || c == 0x64) && digit?(d)
    end

    def text_control
      kind = @src.getbyte(@pos + 1)
      @pos += 2
      if kind == 0x73
        # !sd: back to the script's speed
        if peek == 0x64
          @pos += 1
          @ops << [:textspeed, nil]
        else
          @ops << [:textspeed, read_int]
        end
        return nil
      end
      [:delay, read_int, kind == 0x64]
    end

    # A variable's value in the text, in full-width digits as NScripter shows it.
    # English text asks questions and names percentages: `%` and `?` there are
    # variables only when one, or an array element, is written after them.
    def text_variable?
      array = @src.getbyte(@pos) == QUESTION
      i = @pos + 1
      i += 1 while i < @len && @src.getbyte(i) == PERCENT
      from = i
      i += 1 while i < @len && Script.ident_byte?(@src.getbyte(i))
      return false if i == from
      return false unless digit?(@src.getbyte(from)) || @numalias.key?(@src.byteslice(from, i - from).downcase)
      !array || @src.getbyte(i) == LBRACKET
    end

    def text_number
      v = num_factor
      @pending << "－" if v < 0
      v.abs.to_s.each_byte { |d| @pending << ZENKAKU_DIGITS[d - 0x30] }
    end

    # Puts the queued characters on the page; a full page waits for a click
    # with the rest still queued.
    def place_pending
      until @pending.empty?
        ch = @pending[0]
        w = advance(ch)
        if @tx + w > right_edge
          @tx = @indent
          @ty += 1
        end
        return text_wait(:newpage) if @ty >= @rows
        op = [:char, char_x, char_y, ch, @color]
        op << face if @ponscripter
        @page << op[1, op.size - 1]
        @ops << op
        @fresh_page = false
        @text_log << ch
        @tx += w
        @pending.shift
      end
      nil
    end

    def char_x
      @win_x + (@ponscripter ? @tx : @tx * (@fw + @sx) / 2)
    end

    def char_y
      @win_y + @ty * (@fh + @sy) + @dy
    end

    # ---- screen ----------------------------------------------------------

    # [effect, ms, mask] of an effect argument: a number `effect` defined, or
    # a built-in one with its own duration and mask.
    def effect_arg
      no = num_expr
      ms = comma? ? num_expr : 0
      mask = comma? ? str_expr : nil
      defined = @effects[no]
      defined.nil? ? [no, ms, mask] : defined
    end

    # Effect 0 leaves the screen as it is until the next effect; 1 is instant.
    def effect_wait(effect)
      skip_statement
      @jumped = true
      return nil if effect[0] == 0
      @ops << [:effect, effect[0], effect[1], effect[2]]
      effect[0] == 1 || effect[1] <= 0 ? nil : [:effect]
    end

    def cmd_bg
      skip_ws
      if word_at?("black")
        @pos += 5
        @scene_bg = "#000000"
      elsif word_at?("white")
        @pos += 5
        @scene_bg = "#ffffff"
      else
        @scene_bg = str_expr
      end
      # a new background takes the standing pictures away
      @scene_ld = {}
      @ops << [:bg, @scene_bg]
      effect_wait(comma? ? effect_arg : [1, 0, nil])
    end

    def position_arg
      skip_ws
      b = peek
      raise Error, "l, c, r or a expected" if b.nil?
      @pos += 1
      [b].pack("C").downcase
    end

    def cmd_ld
      pos = position_arg
      raise Error, "ld #{pos}: l, c or r" unless pos == "l" || pos == "c" || pos == "r"
      comma!
      @scene_ld[pos] = str_expr
      @ops << [:ld, pos, @scene_ld[pos]]
      effect_wait(comma? ? effect_arg : [1, 0, nil])
    end

    def cmd_cl
      pos = position_arg
      raise Error, "cl #{pos}: l, c, r or a" unless pos == "l" || pos == "c" || pos == "r" || pos == "a"
      if pos == "a"
        @scene_ld = {}
      else
        @scene_ld.delete(pos)
      end
      @ops << [:cl, pos]
      effect_wait(comma? ? effect_arg : [1, 0, nil])
    end

    # lsp no,"spec",x,y[,alpha]: shown by the next effect, like bg and ld.
    def cmd_lsp(visible)
      no = num_expr
      comma!
      spec = str_expr
      # the position may be left out
      x = comma? ? num_expr : 0
      y = comma? ? num_expr : 0
      alpha = comma? ? num_expr : 255
      spec = text_spec(spec) if spec.start_with?(":s")
      # spec, x, y, alpha, shown, cell
      @scene_sprites[no] = [spec, x, y, alpha, visible, 0]
      @ops << [:lsp, no, spec, x, y, alpha, visible]
    end

    # A text sprite's `$n` and `%n` show the variables' values.
    def text_spec(spec)
      out = ""
      i = 0
      n = spec.bytesize
      while i < n
        b = spec.getbyte(i)
        j = i + 1
        j += 1 while j < n && digit?(spec.getbyte(j))
        if (b == DOLLAR || b == PERCENT) && j > i + 1
          no = spec.byteslice(i + 1, j - i - 1).to_i
          out += b == DOLLAR ? str(no) : num(no).to_s
          i = j
        else
          k = NScr.utf8_len(b)
          out += spec.byteslice(i, k)
          i += k
        end
      end
      out
    end

    # msp moves by its arguments, amsp to them.
    def cmd_msp(relative)
      no = num_expr
      comma!
      x = num_expr
      comma!
      y = num_expr
      alpha = comma? ? num_expr : nil
      sprite = @scene_sprites[no]
      unless sprite.nil?
        sprite[1] = relative ? sprite[1] + x : x
        sprite[2] = relative ? sprite[2] + y : y
        sprite[3] = relative ? sprite[3] + alpha : alpha unless alpha.nil?
      end
      @ops << [:msp, no, x, y, alpha, relative]
    end

    # lsp2 no,"spec",x,y,scale x,scale y,angle[,alpha]: a sprite of a second
    # set, placed by its centre, scaled in percent and turned in degrees.
    # blend: 0 normal, 1 added, 2 subtracted.
    def cmd_lsp2(blend, shown)
      no = num_expr
      comma!
      spec = str_expr
      comma!
      v = numbers(5)
      alpha = comma? ? num_expr : 255
      spec = text_spec(spec) if spec.start_with?(":s")
      @scene_sprites2[no] = [spec, v[0], v[1], v[2], v[3], v[4], alpha, blend, shown]
      @ops << [:lsp2, no] + @scene_sprites2[no]
    end

    # msp2 changes a sprite's placement by its arguments, amsp2 sets it to them.
    def cmd_msp2(relative)
      no = num_expr
      comma!
      v = numbers(5)
      v << num_expr if comma?
      sprite = @scene_sprites2[no]
      return if sprite.nil?
      v.each_with_index { |n, i| sprite[i + 1] = relative ? sprite[i + 1] + n : n }
      @ops << [:msp2, no] + sprite[1, 6]
    end

    # mosaicout / mosaicin size,steps,ms: the screen turns into blocks of up to
    # `size` pixels, or what is drawn since comes out of them.
    def cmd_mosaic(open)
      size, steps, ms = numbers(3)
      skip_statement
      @jumped = true
      raise Error, "bad size or steps" if size < 1 || steps < 1
      @ops << [:mosaic, open, size, steps, ms]
      ms <= 0 ? nil : [:effect]
    end

    def show_sprite(no, shown)
      sprite = @scene_sprites[no]
      sprite[4] = shown unless sprite.nil?
      @ops << [:vsp, no, shown]
    end

    def set_cell(no, cell)
      sprite = @scene_sprites[no]
      sprite[5] = cell unless sprite.nil?
      @ops << [:cell, no, cell]
    end

    # bsp no[,"normal","hover","click"]: a sprite as a bexec button, with the
    # commands to run in each state; without them its second cell is the hover.
    def cmd_bsp
      no = num_expr
      cmds = nil
      if comma?
        cmds = [str_expr, "", ""]
        cmds[1] = str_expr if comma?
        cmds[2] = str_expr if comma?
      end
      @bsp[no] = cmds
    end

    # bexec $result[,%n]
    def cmd_bexec
      target = var_target
      count = comma? ? var_target : nil
      skip_statement
      @jumped = true
      @bexec_target = [target, count]
      @bexec_applied = false
      @button_since = @clock_ms
      @button_ms = @bexec_ms
      bexec_hover(nil)
      [:bexec, @bsp.keys]
    end

    # A button's commands: `P<n>[,<cell>]` shows a sprite, `C<n>` hides it.
    # The sound and movement commands are passed over.
    def bexec_run(cmd)
      i = 0
      n = cmd.bytesize
      while i < n
        letter = cmd.getbyte(i) | 0x20
        i += 1
        next unless letter == 0x70 || letter == 0x63
        from = i
        i += 1 while i < n && digit?(cmd.getbyte(i))
        next if i == from
        no = cmd.byteslice(from, i - from).to_i
        show_sprite(no, letter == 0x70)
        next unless letter == 0x70 && i < n && cmd.getbyte(i) == COMMA
        from = i + 1
        i = from
        i += 1 while i < n && digit?(cmd.getbyte(i))
        set_cell(no, cmd.byteslice(from, i - from).to_i) if i > from
      end
    end

    # quake n,ms: n shakes, dying down. axis: "quake", "quakex" or "quakey".
    def cmd_quake(axis)
      count = num_expr
      comma!
      ms = num_expr
      skip_statement
      @jumped = true
      return nil if count <= 0
      ms = count * 4 if ms < count * 4
      @ops << [:quake, axis, count, ms]
      [:delay, ms, true]
    end

    # spi "name.spi|EXT", soundpressplgin "name.dll|EXT"
    def declare_plugin(spec)
      bar = spec.index("|")
      type = bar.nil? ? "" : spec[bar + 1, spec.size - bar - 1].downcase
      return if PLUGIN_TYPES.include?(type)
      report("plugin #{spec}: its files are not read")
    end

    # getret answers what the player's dll.txt says for the DLL, else what the
    # DLL does where a host runs it, else 0 and an empty string.
    def exec_dll(call)
      @dlls = DllResults.load(@dir) if @dlls.nil?
      name = DllResults.name_of(call)
      found = @dlls[name] || @plugins.run_main(call, @ret_int, @ret_str)
      @ret_int = found.nil? ? 0 : found[0]
      @ret_str = found.nil? ? "" : found[1]
      not_run("exec_dll #{call}", name) if found.nil?
    end

    def not_run(what, name)
      return if @unknown_dlls.key?(name)
      @unknown_dlls[name] = true
      report("#{what}: #{name} is not run (docs/nscr-dll.md)")
    end

    # setlayer no,interval,"name.dll/args"; `lsp n,"*no",0,0` shows it.
    def cmd_setlayer
      no = num_expr
      comma!
      interval = num_expr
      comma!
      call = str_expr
      not_run("setlayer #{no}", DllResults.name_of(call)) unless @plugins.set_layer(no, interval, call)
    end

    # layermessage no,"text", answered through getret
    def cmd_layermessage
      no = num_expr
      comma!
      found = @plugins.message(no, str_expr, @ret_int, @ret_str)
      @ret_int = found.nil? ? 0 : found[0]
      @ret_str = found.nil? ? "" : found[1]
      @ops << [:layer_changed, no] if !found.nil? && found[2]
    end

    # monocro #rrggbb, or off
    def cmd_monocro
      skip_ws
      if word_at?("off")
        @pos += 3
        @scene_monocro = nil
      else
        @scene_monocro = str_expr
      end
      @ops << [:monocro, @scene_monocro]
    end

    def button_done(key)
      @last_key = key
      @button_took = @clock_ms - @button_since
      @button_keys = {}
      @button_ms = nil
    end

    def self.wide_number(v)
      out = v < 0 ? "－" : ""
      v.abs.to_s.each_byte { |d| out += ZENKAKU_DIGITS[d - 0x30] }
      out
    end

    # yesnobox %v,"text","title"
    def cmd_dialog(ok)
      target = var_target
      comma!
      text = str_expr
      title = comma? ? str_expr : ""
      skip_statement
      @jumped = true
      @dialog_target = target
      [:dialog, text, title, ok]
    end

    # textfield $v,x1,y1,x2,y2,font width,font height[,n]; n, 0 in the games
    # seen, is not documented.
    def cmd_textfield
      target = field_target
      comma!
      v = numbers(6)
      report("textfield: the last argument #{num_expr} is not known") if comma? && peek != 0x30
      wait_for_text(target, nil, v[0, 4], v[4, 2], 0)
    end

    # input $v,"title"[,"text"],most characters,full width only[,sizes..]
    def cmd_input
      target = field_target
      comma!
      title = str_expr
      comma!
      skip_ws
      if peek == QUOTE || peek == DOLLAR
        assign(target, str_expr)
        comma!
      end
      wait_for_text(target, title, nil, nil, num_expr)
    end

    def field_target
      target = var_target
      raise Error, "string variable expected" unless target[0] == :str
      target
    end

    def wait_for_text(target, title, rect, font, limit)
      skip_statement
      @jumped = true
      @field_target = target
      [:textfield, str(target[1]), title, rect, font, limit]
    end

    # savetime slot,%month,%day,%hour,%minute; without a save only the month
    # is set, to 0.
    def cmd_savetime
      save = slot_data(num_expr)
      time = save.nil? ? nil : save[:time]
      4.times do |i|
        comma!
        target = var_target
        if time.nil?
          assign(target, 0) if i == 0
        else
          assign(target, time[i + 1])
        end
      end
    end

    def numbers(count)
      out = []
      count.times do |i|
        comma! if i > 0
        out << num_expr
      end
      out
    end

    def put_sprite(no, spec, x, y, visible)
      @scene_sprites[no] = [spec, x, y, 255, visible, 0]
      @ops << [:lsp, no, spec, x, y, 255, visible]
    end

    # A `:t` sprite: text in a box of columns and rows, one cell a colour.
    def text_box(cols, rows, font, bold, text)
      colours = ""
      colours += str_expr while comma?
      colours = "#ffffff" if colours.empty?
      ":t/#{cols},#{rows},#{font.join(",")},#{bold};#{colours}#{text}"
    end

    # strsp no,text,x,y,cols,rows,w,h,dx,dy,bold,shadow[,colour..]
    def cmd_strsp(visible)
      no = num_expr
      comma!
      text = str_expr
      comma!
      v = numbers(10)
      put_sprite(no, text_box(v[2], v[3], v[4, 4], v[8], text), v[0], v[1], visible)
    end

    # logsp no,text,x,y[,colour..]; logsp2 has w,h,dx,dy before the colours.
    def cmd_logsp(sized)
      no = num_expr
      comma!
      text = str_expr
      comma!
      v = numbers(sized ? 6 : 2)
      font = sized ? v[2, 4] : [@fw, @fh, @sx, @sy]
      put_sprite(no, text_box(@cols, @rows, font, 0, text), v[0], v[1], true)
    end

    # bar no,value,x,y,width,height,max,colour
    def cmd_bar
      v = numbers(7)
      comma!
      colour = str_expr
      width = v[6] == 0 ? 0 : v[4] * v[1] / v[6]
      no = BAR_SPRITES + v[0]
      if width <= 0 || v[5] <= 0
        clear_own_sprite(no)
      else
        put_sprite(no, ":b/#{width},#{v[5]};#{colour}", v[2], v[3], true)
      end
    end

    # prnum no,value,x,y,w,h,colour
    def cmd_prnum
      v = numbers(6)
      text = Interpreter.wide_number(v[1])
      size = NScr.utf8_chars(text).size
      while size < 3
        text = "　" + text
        size += 1
      end
      put_sprite(NUMBER_SPRITES + v[0], text_box(size, 1, [v[4], v[5], 0, 0], 0, text), v[2], v[3], true)
    end

    def clear_own_sprite(no)
      @ops << [:csp, no] unless @scene_sprites.delete(no).nil?
    end

    # Every bar, or every prnum.
    def clear_own(first)
      @scene_sprites.keys.each { |no| clear_own_sprite(no) if no >= first && no < first + OWN_RANGE }
    end

    def play_bgm(looped)
      @scene_bgm = [str_expr, looped]
      @ops << [:bgm, @scene_bgm[0], looped, @bgm_fade_in]
    end

    def stop_bgm(fade_ms = @bgm_fade_out)
      @scene_bgm = nil
      @ops << [:bgm_stop, fade_ms]
    end

    # rmenu "label",kind,...
    def cmd_rmenu
      rows = []
      loop do
        label = str_expr
        comma!
        skip_ws
        rows << [label, read_ident]
        break unless comma?
      end
      @rmenu = rows
    end

    # reset and end act at once; the others are screens the runtime shows.
    def cmd_systemcall
      skip_ws
      kind = read_ident
      if kind == "reset"
        cmd_reset
        return nil
      end
      if kind == "end"
        @ended = true
        return nil
      end
      skip_statement
      @jumped = true
      [:system, kind]
    end

    # ---- saves -----------------------------------------------------------

    def flush_globals
      return if !@globals_dirty || @store.nil?
      @globals_dirty = false
      border = @script.global_border
      @store.write(GLOBALS_FILE, Save.dump({ nums: @nums.select { |no, _| no >= border },
                                             strs: @strs.select { |no, _| no >= border } }))
    end

    def snapshot
      # a waiting Lua function has no place in a save: its command runs again
      lua = !@lua_fiber.nil?
      border = @script.global_border
      title = ""
      @page.each { |ch| title += ch[2] if title.size < 16 }
      now = Time.now
      {
        title: title, note: @save_note, time: [now.year, now.month, now.day, now.hour, now.min], line: lua ? @lua_from[0] : @line, pos: lua ? @lua_from[1] : @pos, stack: @stack, arrays: @arrays,
        nums: @nums.select { |no, _| no < border }, strs: @strs.select { |no, _| no < border },
        window: [@win_x, @win_y, @cols, @rows, @fw, @fh, @sx, @sy], color: @color, tx: @tx, ty: @ty,
        clickstr: @clickstr.keys, clickstr_lines: @clickstr_lines, spbtns: @spbtns, exbtn_default: @exbtn_default, trap: @trap, trap2: @trap2,
        btn_image: @btn_image, btns: @btns, bsp: @bsp, bdef: @bdef, bexec_target: @bexec_target,
        bcursor: @bcursor, btrans: @btrans, bexec_ms: @bexec_ms,
        text_wait: @text_wait, csel: @csel,
        in_text: @in_text, pending: @pending, after_click: @after_click, fresh_page: @fresh_page,
        suppress_newline: @suppress_newline, select: @select, button_target: @button_target,
        held: lua ? nil : @held, page: @page, bg: @scene_bg, ld: @scene_ld, sprites: @scene_sprites, sprites2: @scene_sprites2,
        bgm: @scene_bgm, wave: @scene_wave, scene_window: @scene_window, transmode: @scene_transmode,
        underline: @scene_underline, monocro: @scene_monocro, nega: @scene_nega
      }
    end

    def restore(d)
      lua_abandon
      border = @script.global_border
      @nums.delete_if { |no, _| no < border }
      @strs.delete_if { |no, _| no < border }
      d[:nums].each { |no, v| @nums[no] = v }
      d[:strs].each { |no, v| @strs[no] = v }
      @arrays = d[:arrays]
      @stack = d[:stack]
      w = d[:window]
      @win_x = w[0]
      @win_y = w[1]
      @cols = w[2]
      @rows = w[3]
      @fw = w[4]
      @fh = w[5]
      @sx = w[6]
      @sy = w[7]
      @color = d[:color]
      @tx = d[:tx]
      @ty = d[:ty]
      @clickstr = {}
      d[:clickstr].each { |ch| @clickstr[ch] = true }
      @clickstr_lines = d[:clickstr_lines]
      @spbtns = d[:spbtns]
      @exbtn_default = d[:exbtn_default]
      @btn_image = d[:btn_image]
      @btns = d[:btns] || {}
      @bsp = d[:bsp] || {}
      @bdef = d[:bdef] || []
      @bcursor = d[:bcursor] || false
      @btrans = d[:btrans] || false
      @bexec_ms = d[:bexec_ms]
      @bexec_target = d[:bexec_target]
      @bexec_applied = false
      @text_wait = d[:text_wait]
      @csel = d[:csel] || []
      @trap = d[:trap]
      @trap2 = d[:trap2]
      @in_text = d[:in_text]
      @pending = d[:pending]
      @after_click = d[:after_click]
      @fresh_page = d[:fresh_page]
      @suppress_newline = d[:suppress_newline]
      @select = d[:select]
      @button_target = d[:button_target]
      # a save made from a `systemcall` screen carries on after it
      @held = d[:held]
      @held = nil if !@held.nil? && @held[0] == :system
      @page = d[:page]
      @text_log = ""
      @ended = false
      @scene_bg = d[:bg]
      @scene_ld = d[:ld]
      @scene_sprites = d[:sprites]
      @scene_sprites2 = d[:sprites2] || {}
      @scene_bgm = d[:bgm]
      @scene_wave = d[:wave]
      @scene_window = d[:scene_window]
      @scene_transmode = d[:transmode]
      @scene_underline = d[:underline]
      @scene_monocro = d[:monocro]
      @scene_nega = d[:nega] || 0
      jump_to(d[:line], d[:pos])
      rebuild_screen
      return if @loadgosub.nil?
      # the script's own routine runs first, then the saved wait comes back
      @stack << [:gosub, @line, @pos, nil, nil, nil, @in_text, @held]
      @in_text = false
      @held = nil
      jump_label(@loadgosub)
    end

    # The ops that draw the scene and the page from nothing.
    def rebuild_screen
      @ops << [:reset] << [:bgm_stop, 0] << [:se_stop, -1] << [:clear]
      @ops << [:transmode, @scene_transmode] unless @scene_transmode.nil?
      @ops << [:underline, @scene_underline] unless @scene_underline.nil?
      @ops << [:monocro, @scene_monocro] unless @scene_monocro.nil?
      @ops << [:nega, @scene_nega] if @scene_nega != 0
      @ops << @scene_window unless @scene_window.nil?
      @ops << [:bg, @scene_bg] unless @scene_bg.nil?
      @scene_ld.each { |pos, spec| @ops << [:ld, pos, spec] }
      @scene_sprites.each do |no, s|
        @ops << [:lsp, no, s[0], s[1], s[2], s[3], s[4]]
        @ops << [:cell, no, s[5]] if s[5] != 0
      end
      @scene_sprites2.each { |no, s| @ops << [:lsp2, no] + s }
      @ops << [:bgm, @scene_bgm[0], @scene_bgm[1], 0] unless @scene_bgm.nil?
      @ops << [:se, WAVE_CHANNEL, @scene_wave, true] unless @scene_wave.nil?
      @page.each { |ch| @ops << [:char, ch[0], ch[1], ch[2], ch[3]] }
      @ops << [:effect, 1, 0, nil]
    end

    # btndef clear, or btndef "picture": the picture `btn` areas show.
    def cmd_btndef
      @button_ms = nil
      @spbtns.clear
      @exbtn_default = nil
      @btns = {}
      skip_ws
      if word_at?("clear")
        @pos += 5
        @btn_image = nil
      else
        image = str_expr
        @btn_image = image.empty? ? nil : image
      end
    end

    # btn no,x,y,w,h,sx,sy: under the pointer, the screen's x,y,w,h shows the
    # btndef picture from sx,sy.
    def cmd_btn
      v = []
      7.times do |i|
        comma! if i > 0
        v << num_expr
      end
      @btns[v[0]] = [v[1], v[2], v[3], v[4], v[5], v[6]]
    end

    def cmd_btnwait
      @button_target = var_target
      @text_buttons = false
      @button_since = @clock_ms
      skip_statement
      @jumped = true
      apply_exbtn(@exbtn_default) unless @exbtn_default.nil?
      areas = @btns.map { |no, a| [no, a[0], a[1], a[2], a[3], a[4], a[5]] }
      [:button, @spbtns.to_a, @btn_image, areas]
    end

    # exbtn's control string: `P5` shows sprite 5 (`P5,1` its second cell),
    # `C5` hides it. Sounds and moves in it are not done.
    def apply_exbtn(control)
      i = 0
      n = control.bytesize
      while i < n
        b = control.getbyte(i)
        i += 1
        next unless b == 0x50 || b == 0x43 # P, C
        from = i
        i += 1 while i < n && digit?(control.getbyte(i))
        next if i == from
        show_sprite(control.byteslice(from, i - from).to_i, b == 0x50)
      end
    end

    def trap_target
      skip_ws
      return label_arg unless word_at?("off")
      @pos += 3
      nil
    end

    def cmd_dwave(looped)
      channel = sound_channel
      # Ponscripter lets the comma be left out
      comma!  unless @ponscripter && !comma?
      @ops << [:se, channel, str_expr, looped]
    end

    # `wave` plays apart from every `dwave` channel.
    WAVE_CHANNEL = 200

    def play_wave(looped)
      file = str_expr
      @scene_wave = looped ? file : nil
      @ops << [:se, WAVE_CHANNEL, file, looped]
    end

    def stop_wave
      @scene_wave = nil
      @ops << [:se_stop, WAVE_CHANNEL]
    end

    def sound_channel
      check_channel(num_expr)
    end

    def check_channel(channel)
      raise Error, "no sound channel #{channel}" if channel < 0 || channel >= WAVE_CHANNEL
      channel
    end

    # keeps: whether the channel keeps the volume it was given before.
    def play_loaded(channel, looped, keeps = false, loop_from_ms = nil)
      file = @sounds[channel]
      raise Error, "sound channel #{channel} has no file" if file.nil?
      return @ops << [:se, channel, file, looped, true, loop_from_ms] unless loop_from_ms.nil?
      @ops << (keeps ? [:se, channel, file, looped, true] : [:se, channel, file, looped])
    end

    # Sprites the engine makes for itself start here.
    OWN_SPRITES = 100_000
    BAR_SPRITES = 200_000
    NUMBER_SPRITES = 300_000
    OWN_RANGE = 100_000

    # cselbtn n,button,x,y: the choice as a text button for btnwait.
    def cmd_cselbtn
      index = num_expr
      comma!
      button = num_expr
      comma!
      x = num_expr
      comma!
      y = num_expr
      return if index < 0 || index >= @csel.size || @csel[index][0].empty?
      no = OWN_SPRITES + index
      spec = ":s/#{@fw},#{@fh},0;#ffffff#808080#{@csel[index][0]}"
      @scene_sprites[no] = [spec, x, y, 255, true, 0]
      @ops << [:lsp, no, spec, x, y, 255, true]
      @spbtns[no] = button
    end

    def csel_choice(index)
      raise Error, "csel choice #{index} of #{@csel.size}" if index < 0 || index >= @csel.size
      @csel[index]
    end

    # Whether the command after the text being waited on (or after this one)
    # is a csel.
    def next_csel?
      line = @line
      pos = @pos
      frame = @stack.reverse.find { |f| f[0] == :gosub && f[6] }
      unless frame.nil?
        line = frame[1]
        pos = frame[2]
      end
      while line < @lines.size
        src = @lines[line]
        n = src.bytesize
        while pos < n
          b = src.getbyte(pos)
          break unless b == SPACE || b == TAB || b == COLON
          pos += 1
        end
        if pos < n && src.getbyte(pos) != SEMI
          return false unless pos + 4 <= n && src.byteslice(pos, 4).downcase == "csel"
          return pos + 4 == n || !Script.ident_byte?(src.getbyte(pos + 4))
        end
        line += 1
        pos = 0
      end
      false
    end

    # select "text",*label,...  selgosub likewise  selnum %v,"text",...
    # csel likewise, but the script shows them.
    # A list may run on to the next line after a comma.
    def cmd_select(kind)
      target = nil
      if kind == "selnum"
        target = var_target
        comma!
      end
      choices = []
      loop do
        skip_ws
        # blank and comment lines may stand between `select` and its choices
        next_line while @line < @lines.size && (peek.nil? || peek == SEMI)
        text = str_expr
        label = nil
        if kind != "selnum"
          comma!
          label = label_arg
        end
        choices << [text, label]
        break unless comma?
      end
      skip_statement
      @jumped = true
      if kind == "csel"
        # the script draws these itself, from *customsel
        @csel = choices
        jump_label("customsel")
        return nil
      end
      @select = [kind, choices, target]
      if @tx > 0
        @tx = 0
        @ty += 1
      end
      new_page if @ty + choices.size > @rows
      rows = []
      choices.each do |choice|
        rows << [char_x, char_y, choice[0]]
        @ty += 1
      end
      [:select, rows]
    end
  end

  # ---- UTF-8 helpers (the script is UTF-8 in memory, Shift_JIS on disk) ----

  def self.utf8_len(b)
    return 1 if b < 0x80
    return 2 if b < 0xe0
    b < 0xf0 ? 3 : 4
  end

  def self.utf8_chars(s)
    out = []
    i = 0
    n = s.bytesize
    while i < n
      len = utf8_len(s.getbyte(i))
      out << s.byteslice(i, len)
      i += len
    end
    out
  end

  # Half-width cells a character takes: 1 for ASCII and half-width katakana
  # (U+FF61..U+FF9F), 2 for the rest. Also its byte count in Shift_JIS.
  def self.cell_width(ch)
    return 1 if ch.bytesize == 1
    if ch.bytesize == 3 && ch.getbyte(0) == 0xef
      b1 = ch.getbyte(1)
      b2 = ch.getbyte(2)
      return 1 if (b1 == 0xbd && b2 >= 0xa1) || (b1 == 0xbe && b2 <= 0x9f)
    end
    2
  end

  # `len` and `mid` count Shift_JIS bytes.
  def self.sjis_width(s)
    w = 0
    utf8_chars(s).each { |ch| w += cell_width(ch) }
    w
  end

  def self.sjis_slice(s, from, len)
    out = ""
    at = 0
    utf8_chars(s).each do |ch|
      out << ch if at >= from && at < from + len
      at += cell_width(ch)
    end
    out
  end
end
