module NScr
  # NScripter's Lua (nslua.dll): `luasub` commands, `luacall` callbacks and the
  # NS.. functions. A command's Lua function runs in a Fiber, so what waits in
  # it (NSSleep, NSExec("print 1,1000"), a message box) is a wait of #run like
  # any other. Lua strings are Shift_JIS, as its scripts count on.
  class Interpreter
    LUA_DRAWING = %w[
      NSDClear NSDFill NSDLoad NSDDelete NSDGetSize NSDBlt NSDSp NSDSpAdd NSDSp2 NSDSp2Add NSDPresent
      NSDPresentRect NSDCopyToBg NSDOffMode NSDTransition NSDTransitionF NSDDLL NSDCall NSDSetSprite
    ].freeze
    LUA_FUNCTIONS = (%w[
      NL_dofile NSPopInt NSPopIntRef NSPopStr NSPopStrRef NSPopLabel NSPopID NSPopComma NSCheckComma
      NSSetIntValue NSSetStrValue NSGetIntValue NSGetStrValue NSExec NSGoto NSGosub NSReturn NSDoEvents
      NSOkBox NSYesNoBox NSLuaAnimationInterval NSLuaAnimationMode NSTimer NSEnd NSClick NSGetWindowSize
      NSGetSkip NSGetMouse NSGetClick NSGetKey NSSleep NSSystemCall NSGetFileInfo NSExecAnimation NSInvalidate
      NSUpdate NSSpLoad NSSpMove NSSpClear NSSpVisible NSSp2Load NSSp2Move NSSp2Clear NSSp2Visible NSSpGetInfo
      NSSp2GetInfo NSSpCell NSSpGetPos NSSp2GetPos NSOggLoad NSOggPlay NSOggPlay2 NSOggClose NSOggVolume
      NSOggIsPlaying NSOggFade NSLinear NSDefSpline NSSpline
    ] + LUA_DRAWING).freeze
    LUA_CALLBACKS = %w[tag text0 text animation close end savepoint save load reset].freeze
    # Calls of the clock and the input in one frame before the frame ends by
    # itself: a loop that only polls them would never see them change.
    LUA_POLLS = 200
    # Where a sprite loaded by NSSpLoad waits for its NSSpMove.
    LUA_OFFSCREEN = -10_000

    # Unwinds a Lua function whose game was reset or loaded away.
    class LuaStop < StandardError
    end

    # `engine` is NSLua, or a stand-in; `host` answers read_file, file_info,
    # key_down?, take_clicks, sprite_size, direct and playing?. Runs the game's system.lua.
    def start_lua(engine, host)
      @lua = engine
      @lua_host = host
      engine._lua_open(LUA_FUNCTIONS) { |name, args| lua_answer(name, args) }
      lua_file("system.lua")
    end

    # A callback in the middle of a frame, where nothing can wait.
    def lua_notify(kind, *args)
      return nil if @lua.nil? || !@lua_calls.key?(kind)
      if @lua_stop
        @lua_due << [kind, args]
        return nil
      end
      was = @lua_nowait
      @lua_nowait = true
      begin
        out = @lua._lua_call("NSCALL_" + kind, args)
        # the manual has NSCALL_Save and NSCALL_Load
        out = @lua._lua_call("NSCALL_" + kind.capitalize, args) if out.nil?
        lua_result("luacall #{kind}", out)
      ensure
        @lua_nowait = was
      end
    end

    # The window's close button: NSCALL_close says whether the game ends. It may
    # wait, so the wait it interrupts is put aside, a Lua function's included.
    def close_window
      return if @ended || !@lua_closing.nil?
      if @lua.nil? || !@lua_calls.key?("close")
        @ended = true
        return
      end
      @lua_closing = [@lua_fiber, @lua_from, @lua_after, @lua_moved, @lua_function, @lua_drew, @held, @after_click,
                      @dialog_target]
      from = @lua_fiber.nil? ? [@line, @pos] : @lua_from
      @held = nil
      @after_click = nil
      @lua_drew = false
      lua_start("NSCALL_close", [], from, false)
    end

    # NSCALL_animation, when it is due. Not while Lua itself is waiting, as in
    # NScripter.
    def lua_animate
      return if !@lua_animating || !@lua_fiber.nil? || @clock_ms - @lua_animated < @lua_interval
      @lua_animated = @clock_ms
      lua_notify("animation")
    end

    private

    # Calls a Lua function in a Fiber of its own, or straight from the Lua
    # function that is running. `from` is where the script goes on from after a
    # load; `after` is whether the statement's arguments are skipped at its end.
    # Returns whether the caller is to leave them alone.
    def lua_start(function, args, from, after)
      if @lua.nil?
        report("#{function}: there is no Lua here")
        return false
      end
      if @lua_inside || @lua_nowait
        lua_result(function, @lua._lua_call(function, args))
        return @lua_jump
      end
      @lua_from = from
      @lua_after = after
      @lua_moved = false
      @lua_function = function
      @lua_fiber = Fiber.new { [:lua_done, @lua._lua_call(function, args)] }
      true
    end

    # The next wait of the Lua function, or nil once it has returned.
    def lua_step
      @lua_inside = true
      out = @lua_fiber.resume
      @lua_inside = false
      return out unless out[0] == :lua_done
      @lua_fiber = nil
      @ops << [:direct_end] if @lua_drew
      @lua_drew = false
      return lua_closed(out[1]) unless @lua_closing.nil?
      return lua_unwound if @lua_stop
      lua_result(@lua_function, out[1])
      skip_statement if @lua_after && !@lua_moved
      nil
    end

    # What was called during the unwinding of lua_abandon may run now.
    def lua_unwound
      @lua_stop = false
      due = @lua_due
      @lua_due = []
      due.each { |kind, args| lua_notify(kind, *args) }
      nil
    end

    # NSCALL_close is over. Without an answer the game ends: no script error may
    # keep a window open.
    def lua_closed(out)
      moved = @lua_moved
      @lua_fiber, @lua_from, @lua_after, @lua_moved, @lua_function, @lua_drew, held, after_click, target = @lua_closing
      @lua_closing = nil
      unless moved || @lua_stop
        @held = held
        @after_click = after_click
        @dialog_target = target
      end
      @lua_moved = true if moved
      # after a reset or a load the function below, if any, unwinds next
      return @lua_fiber.nil? ? lua_unwound : nil if @lua_stop
      yes = lua_result("NSCALL_close", out)
      @ended = true if yes || out.nil? || !out[0]
      nil
    end

    # The first result, or nil after an error.
    def lua_result(function, out)
      if out.nil?
        report("#{function}: no such Lua function")
        return nil
      end
      return out[1] if out[0]
      report("Lua: #{LCF.cp932_to_utf8(out[1])}") unless @lua_stop
      nil
    end

    # Ends the Lua function that is waiting, for a reset or a load. Every
    # function it calls from here on fails, so its frames unwind.
    def lua_abandon
      return if @lua_fiber.nil?
      @lua_stop = true
      return if @lua_inside
      lua_step until @lua_fiber.nil?
    end

    def lua_answer(name, args)
      raise LuaStop, "stopped" if @lua_stop
      out = lua_function(name, args)
      raise LuaStop, "stopped" if @lua_stop
      out
    rescue StandardError => e
      # nothing may pass through the Lua engine's frames; it raises this there
      LCF.utf8_to_cp932("#{name}: #{e.message}")
    end

    # Gives a wait to #run and comes back once it is answered.
    def lua_wait(wait)
      return if @lua_nowait || @lua_fiber.nil?
      Fiber.yield(wait)
      raise LuaStop, "stopped" if @lua_stop
    end

    # Ends the frame if nothing has since the last call.
    def lua_frame
      lua_wait([:yield]) if @lua_frame == @clock_ms
      @lua_frame = @clock_ms
      @lua_polled = 0
    end

    def lua_poll
      @lua_polled += 1
      lua_frame if @lua_polled > LUA_POLLS
    end

    def lua_file(name)
      bytes = @lua_host.read_file(name)
      raise Error, "no #{name}" if bytes.nil?
      error = @lua._lua_run(Interpreter.lua_source(bytes), LCF.utf8_to_cp932(name))
      raise Error, LCF.cp932_to_utf8(error) unless error.nil?
    end

    # A Shift_JIS character's second byte may be a backslash, which nslua.dll
    # does not take for an escape (its own samples print one); a script that
    # doubled it anyway is left as it is.
    def self.lua_source(bytes)
      return bytes unless bytes.include?("\\")
      out = []
      from = 0
      i = 0
      n = bytes.bytesize
      while i < n
        b = bytes.getbyte(i)
        if (b >= 0x81 && b <= 0x9f) || (b >= 0xe0 && b <= 0xfc)
          if i + 1 < n && bytes.getbyte(i + 1) == BACKSLASH && !(i + 2 < n && bytes.getbyte(i + 2) == BACKSLASH)
            out << bytes.byteslice(from, i + 2 - from) << "\\"
            from = i + 2
          end
          i += 1
        end
        i += 1
      end
      out << bytes.byteslice(from, n - from)
      out.join
    end

    # Commands from a string, here and now.
    def lua_exec(text)
      src = @src
      len = @len
      pos = @pos
      jumped = @jumped
      line = @line
      depth = @stack.size
      tagged = @lua_tagged
      @src = text
      @len = text.bytesize
      @pos = 0
      @lua_jump = false
      begin
        loop do
          skip_ws
          b = peek
          break if b.nil? || b == SEMI
          if b == COLON
            @pos += 1
            next
          end
          raise Error, "a command expected in #{text.inspect}" unless ident_start?(b)
          wait = command(read_ident)
          lua_wait(wait) unless wait.nil? || @lua_stop || @lua_jump
          # an `if` that does not hold goes to the next line
          break if @lua_stop || @lua_jump || @line != line
        end
      ensure
        if @lua_jump
          @lua_moved = true
          lua_fix_returns(depth, text, src, pos)
        elsif !@lua_stop
          @line = line
          @lua_tagged = tagged
          @src = src
          @len = len
          @pos = pos
          @jumped = jumped
        end
      end
    end

    # A gosub in the string comes back to after the script's own statement, and
    # a defsub command in it has its arguments there.
    def lua_fix_returns(depth, text, src, pos)
      return if @stack.size <= depth
      now = [@src, @len, @pos]
      @src = src
      @len = src.bytesize
      @pos = pos
      skip_statement
      back = @pos
      @src, @len, @pos = now
      (depth...@stack.size).each do |i|
        frame = @stack[i]
        frame[2] = back
        frame[3] = text if frame[0] == :gosub && frame[3].is_a?(Integer)
      end
    end

    def lua_quote(text)
      "\"" + LCF.cp932_to_utf8(text).delete("\"") + "\""
    end

    # The text line under @pos as `text0` (as written) or `text` (its variables
    # put in) gives it.
    def lua_text(raw)
      from = @pos
      @pos = @len
      return @src.byteslice(from, @len - from) if raw
      @pos = from
      while @pos < @len
        b = @src.getbyte(@pos)
        if b == PERCENT || b == QUESTION
          text_number
        elsif b == DOLLAR
          @pos += 1
          @pending << str(var_no)
        elsif b == BACKQUOTE
          @pos += 1
        else
          @pending << next_char
        end
      end
      text = @pending.join
      @pending = []
      text
    end

    # The `[tag]` a text line starts with, or "".
    def lua_tag
      return "" unless peek == LBRACKET
      from = @pos + 1
      @pos += 1 while @pos < @len && @src.getbyte(@pos) != RBRACKET
      tag = @src.byteslice(from, @pos - from)
      @pos += 1 if @pos < @len
      tag
    end

    # A text line starts at @pos: whether Lua takes it over.
    def lua_takes_text?
      return false if @lua.nil?
      if @lua_calls.key?("tag") && !@lua_tagged
        @lua_tagged = true
        @lua_text_from = from = [@line, @pos]
        lua_start("NSCALL_tag", [LCF.utf8_to_cp932(lua_tag)], from, false)
        return true
      end
      from = @lua_tagged ? @lua_text_from : [@line, @pos]
      @lua_tagged = false
      raw = @lua_calls.key?("text0")
      return false unless raw || @lua_calls.key?("text")
      lua_start(raw ? "NSCALL_text0" : "NSCALL_text", [LCF.utf8_to_cp932(lua_text(raw))], from, false)
      true
    end

    def lua_dialog(text, title, labels)
      @dialog_target = nil
      @dialog_yes = false
      lua_wait([:dialog, LCF.cp932_to_utf8(text), LCF.cp932_to_utf8(title), labels])
      @dialog_yes
    end

    def lua_number(args, i)
      v = args[i]
      raise Error, "argument #{i + 1}: number expected" unless v.is_a?(Integer) || v.is_a?(Float)
      v
    end

    def lua_int(args, i)
      lua_number(args, i).to_i
    end

    def lua_string(args, i)
      v = args[i]
      return v.to_s if v.is_a?(Integer) || v.is_a?(Float)
      raise Error, "argument #{i + 1}: string expected" unless v.is_a?(String)
      v
    end

    def lua_ints(args, from, count)
      lua_int_list(args, from, count).join(",")
    end

    # The results of an NS.. function.
    def lua_function(name, args)
      case name
      when "NL_dofile"
        lua_file(LCF.cp932_to_utf8(lua_string(args, 0)))
      when "NSPopInt"
        return [num_expr]
      when "NSPopIntRef"
        target = var_target
        raise Error, "number variable expected" unless target[0] == :num
        return [target[1]]
      when "NSPopStr"
        return [LCF.utf8_to_cp932(str_expr)]
      when "NSPopStrRef"
        target = var_target
        raise Error, "string variable expected" unless target[0] == :str
        return [target[1]]
      when "NSPopLabel"
        return [LCF.utf8_to_cp932("*" + label_arg)]
      when "NSPopID"
        skip_ws
        return [LCF.utf8_to_cp932(read_ident)]
      when "NSPopComma"
        comma!
      when "NSCheckComma"
        skip_ws
        return [peek == COMMA]
      when "NSSetIntValue"
        assign([:num, lua_int(args, 0)], lua_int(args, 1))
      when "NSSetStrValue"
        assign([:str, lua_int(args, 0)], LCF.cp932_to_utf8(lua_string(args, 1)))
      when "NSGetIntValue"
        return [num(lua_int(args, 0))]
      when "NSGetStrValue"
        return [LCF.utf8_to_cp932(str(lua_int(args, 0)))]
      when "NSExec"
        lua_exec(LCF.cp932_to_utf8(lua_string(args, 0)))
      when "NSGoto"
        skip_statement
        jump_label(lua_label(args))
        @lua_moved = true
      when "NSGosub"
        label = lua_label(args)
        skip_statement
        @stack << [:gosub, @line, @pos, nil, nil]
        jump_label(label)
        @lua_moved = true
      when "NSReturn"
        skip_statement
        cmd_return
        @lua_moved = true
      when "NSClick"
        lua_exec("_click")
      when "NSEnd"
        @ended = true
      else
        return lua_draw(name, args) if LUA_DRAWING.include?(name)
        return lua_shell_function(name, args)
      end
      []
    end

    def lua_label(args)
      name = LCF.cp932_to_utf8(lua_string(args, 0))
      name = name[1, name.size - 1] if name.start_with?("*")
      name.downcase
    end

    # Those about the clock, the input, the window and its sprites.
    def lua_shell_function(name, args)
      case name
      when "NSDoEvents"
        lua_frame
        return [@ended]
      when "NSSleep"
        ms = lua_int(args, 0)
        lua_wait([:delay, ms, false]) if ms > 0
      when "NSTimer"
        lua_poll
        return [@clock_ms]
      when "NSOkBox"
        lua_dialog(lua_string(args, 0), lua_string(args, 1), :ok)
      when "NSYesNoBox"
        return [lua_dialog(lua_string(args, 0), lua_string(args, 1), false)]
      when "NSLuaAnimationInterval"
        @lua_interval = lua_int(args, 0)
      when "NSLuaAnimationMode"
        @lua_animating = args[0] ? true : false
      when "NSExecAnimation"
        # a cell animation goes on by itself
        lua_frame
      when "NSGetWindowSize"
        return [@script.width, @script.height]
      when "NSGetSkip"
        return [@skipping ? 1 : (@auto ? 2 : 0)]
      when "NSGetMouse"
        lua_poll
        inside = @mouse_x >= 0 && @mouse_y >= 0 && @mouse_x < @script.width && @mouse_y < @script.height
        return inside ? [@mouse_x, @mouse_y] : [-1, -1]
      when "NSGetClick"
        lua_poll
        return @lua_host.take_clicks
      when "NSGetKey"
        lua_poll
        return [@lua_host.key_down?(LCF.cp932_to_utf8(lua_string(args, 0)))]
      when "NSSystemCall"
        lua_system(lua_string(args, 0).downcase)
      when "NSGetFileInfo"
        found = @lua_host.file_info(LCF.cp932_to_utf8(lua_string(args, 0)))
        return [nil] if found.nil?
        return [LCF.utf8_to_cp932(found[0]), found[1], found[2]]
      when "NSUpdate"
        lua_exec("_print 1")
        lua_frame
      when "NSInvalidate"
        # the whole screen is drawn every frame
        return []
      when "NSOggLoad"
        @sounds[lua_channel(args)] = LCF.cp932_to_utf8(lua_string(args, 1))
      when "NSOggPlay"
        play_loaded(lua_channel(args), args[1] ? true : false, true)
      when "NSOggPlay2"
        # the loop goes back to the start of the file
        play_loaded(lua_channel(args), true, true)
      when "NSOggClose"
        @ops << [:se_stop, lua_channel(args)]
      when "NSOggVolume"
        @ops << [:channel_volume, lua_channel(args), Interpreter.percent(lua_number(args, 1))]
      when "NSOggFade"
        @ops << [:channel_fade, lua_channel(args), lua_number(args, 1), lua_number(args, 2),
                 lua_int(args, 3), args[4] ? true : false]
      when "NSOggIsPlaying"
        return [@lua_host.playing?(lua_channel(args))]
      when "NSLinear"
        x0 = lua_number(args, 0).to_f
        y0 = lua_number(args, 1).to_f
        x1 = lua_number(args, 2).to_f
        return [y0] if x1 == x0
        return [y0 + (lua_number(args, 3) - y0) * (lua_number(args, 4) - x0) / (x1 - x0)]
      when "NSDefSpline"
        @lua_splines[lua_int(args, 0)] = Interpreter.spline(args[1], args[2])
      when "NSSpline"
        spline = @lua_splines[lua_int(args, 0)]
        raise Error, "spline #{args[0]} is not defined" if spline.nil?
        return [Interpreter.spline_at(spline, lua_number(args, 1).to_f)]
      else
        return lua_sprite(name, args)
      end
      []
    end

    def lua_sprite(name, args)
      no = lua_int(args, 0)
      case name
      when "NSSpLoad"
        lua_exec("_lsp #{no},#{lua_quote(lua_string(args, 1))},#{LUA_OFFSCREEN},0")
      when "NSSpMove"
        lua_exec("_amsp #{no},#{lua_ints(args, 1, 3)}")
      when "NSSpClear"
        lua_exec("_csp #{no}")
      when "NSSpVisible"
        lua_exec("_vsp #{no},#{args[1] ? 1 : 0}")
      when "NSSpCell"
        lua_exec("_cell #{no},#{lua_int(args, 1)}")
      when "NSSp2Load"
        lua_exec("_lsp2 #{no},#{lua_quote(lua_string(args, 1))},#{LUA_OFFSCREEN},0,100,100,0")
      when "NSSp2Move"
        blend = lua_int(args, 7)
        lua_exec("_amsp2 #{no},#{lua_ints(args, 1, 6)}")
        sprite = @scene_sprites2[no]
        unless sprite.nil? || sprite[7] == blend
          sprite[7] = blend
          @ops << [:lsp2, no] + sprite
        end
      when "NSSp2Clear"
        lua_exec("_csp2 #{no}")
      when "NSSp2Visible"
        lua_exec("_vsp2 #{no},#{args[1] ? 1 : 0}")
      when "NSSpGetInfo"
        return @lua_host.sprite_size(no, false) || [0, 0, 0]
      when "NSSp2GetInfo"
        return @lua_host.sprite_size(no, true) || [0, 0, 0]
      when "NSSpGetPos"
        s = @scene_sprites[no]
        return s.nil? ? [0, 0, 0] : [s[1], s[2], s[3] || 255]
      when "NSSp2GetPos"
        s = @scene_sprites2[no]
        return s.nil? ? [0, 0, 0, 0, 0, 0, 0] : [s[1], s[2], s[3], s[4], s[5], s[6] || 255, s[7]]
      else
        raise Error, "not supported"
      end
      []
    end

    # The direct drawing functions, for the host to draw. Rectangles are Windows':
    # the right and bottom edges stay outside.
    def lua_draw(name, args)
      @lua_drew = true
      case name
      when "NSDClear"
        @lua_host.direct([:clear])
      when "NSDFill"
        @lua_host.direct([:fill, lua_int_list(args, 0, 7)])
      when "NSDLoad"
        @lua_host.direct([:load, lua_int(args, 0), LCF.cp932_to_utf8(lua_string(args, 1))])
      when "NSDDelete"
        @lua_host.direct([:delete, lua_int(args, 0)])
      when "NSDGetSize"
        return @lua_host.direct([:size, lua_int(args, 0)]) || [0, 0]
      when "NSDBlt"
        @lua_host.direct([:blt, lua_int(args, 0), lua_int_list(args, 1, 6), 0, 255])
      when "NSDSp", "NSDSpAdd"
        mode = name == "NSDSp" ? 1 : 2
        @lua_host.direct([:blt, lua_int(args, 0), lua_int_list(args, 1, 6), mode, lua_int(args, 7)])
      when "NSDSp2", "NSDSp2Add"
        mode = name == "NSDSp2" ? 1 : 2
        place = lua_int_list(args, 1, 6)
        3.times { |i| place << lua_number(args, 7 + i) }
        @lua_host.direct([:turn, lua_int(args, 0), place, mode, lua_int(args, 10)])
      when "NSDPresent"
        @lua_host.direct([:present, nil])
        lua_frame
      when "NSDPresentRect"
        @lua_host.direct([:present, lua_int_list(args, 0, 4)])
        lua_poll
      when "NSDCopyToBg"
        @scene_ld = {}
        @lua_host.direct([:to_bg])
      when "NSDOffMode"
        @lua_host.direct([:off, args[0] ? true : false])
      when "NSDTransition", "NSDTransitionF"
        lua_transition(args, name == "NSDTransition")
      when "NSDDLL"
        @lua_procs << [LCF.cp932_to_utf8(lua_string(args, 0)), lua_string(args, 1)]
        return [@lua_procs.size - 1]
      when "NSDCall"
        no = lua_int(args, 2)
        proc_of = no < 0 ? nil : @lua_procs[no]
        raise Error, "#{no} is no function of NSDDLL" if proc_of.nil?
        param = args[3].nil? ? nil : LCF.cp932_to_utf8(lua_string(args, 3))
        @lua_host.direct([:call, lua_int(args, 0), LCF.cp932_to_utf8(lua_string(args, 1)), proc_of[0], proc_of[1],
                          param])
      when "NSDSetSprite"
        lua_texture_sprite(lua_int(args, 0), lua_int(args, 1), args[2].nil? ? "" : lua_string(args, 2))
      end
      []
    end

    def lua_int_list(args, from, count)
      out = []
      count.times { |i| out << lua_int(args, from + i) }
      out
    end

    # Without arguments, at once.
    def lua_transition(args, skippable)
      no = args[0].nil? ? 1 : lua_int(args, 0)
      ms = args[1].nil? ? 0 : lua_int(args, 1)
      mask = args[2].nil? ? nil : LCF.cp932_to_utf8(lua_string(args, 2))
      effect = @effects[no] || [no, ms, mask]
      @lua_host.direct([:transition, effect[0], effect[1], effect[2]])
      lua_wait([:effect, skippable]) unless effect[0] <= 1 || effect[1] <= 0
    end

    # A texture has its own transparency, so only the cells of the tag count.
    def lua_texture_sprite(no, texture, tag)
      spec = @lua_host.direct([:spec, texture])
      raise Error, "nothing is loaded in texture #{texture}" if spec.nil?
      slash = tag.index("/")
      semi = tag.index(";") || tag.size
      cells = slash.nil? || slash > semi ? "" : tag[slash, semi - slash]
      lua_exec("_lsp #{no},\":c#{cells};#{spec}\",#{LUA_OFFSCREEN},0")
      # at once: the texture may be another one by the next line
      @lua_host.sprite_size(no, false)
    end

    def lua_channel(args)
      check_channel(lua_int(args, 0))
    end

    def lua_system(kind)
      case kind
      when "reset"
        cmd_reset
      when "end", "close"
        @ended = true
      when "skipoff"
        lua_exec("_skipoff")
      when "automode", "skip"
        lua_wait([:system, kind])
      else
        report("Lua: NSSystemCall #{kind} is not supported")
      end
    end

    # DirectSound's volume, hundredths of a decibel from 0 down to -10000, of 100.
    def self.percent(level)
      return 0 if level <= -10_000
      return 100 if level >= 0
      (100 * 10**(level / 2000.0)).round
    end

    # The natural cubic spline through the points: [xs, ys, second derivatives].
    def self.spline(xs, ys)
      n = xs.is_a?(Array) ? xs.size : 0
      raise Error, "a spline takes two arrays of three points or more" if n < 3 || !ys.is_a?(Array) || ys.size < n
      (n - 1).times { |i| raise Error, "the spline's x values do not go up" if xs[i + 1] <= xs[i] }
      curve = [0.0] * n
      left = [0.0] * n
      (1..n - 2).each do |i|
        before = (xs[i] - xs[i - 1]).to_f
        after = (xs[i + 1] - xs[i]).to_f
        pivot = 2.0 * (before + after) - before * left[i - 1]
        left[i] = after / pivot
        bend = 6.0 * ((ys[i + 1] - ys[i]) / after - (ys[i] - ys[i - 1]) / before)
        curve[i] = (bend - before * curve[i - 1]) / pivot
      end
      (n - 2).downto(1) { |i| curve[i] -= left[i] * curve[i + 1] }
      [xs, ys, curve]
    end

    def self.spline_at(spline, x)
      xs, ys, curve = spline
      i = 0
      i += 1 while i < xs.size - 2 && x > xs[i + 1]
      h = (xs[i + 1] - xs[i]).to_f
      a = (xs[i + 1] - x) / h
      b = (x - xs[i]) / h
      a * ys[i] + b * ys[i + 1] + ((a * a * a - a) * curve[i] + (b * b * b - b) * curve[i + 1]) * h * h / 6.0
    end
  end
end
