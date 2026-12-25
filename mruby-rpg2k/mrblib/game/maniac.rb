# The Maniac Patch for RPG Maker 2003 (マニアクスパッチ): what a game made for it adds to the stock event commands.
# docs/maniac-patch.md says what is supported. A game is known by its RPG_RT.exe, or by its first patch command.
module Game
  module Maniac
    # The words the patch's RPG_RT.exe carries (UTF-16), and the DLL old versions came with.
    EXE_MARK = "M\0a\0n\0i\0a\0c\0s\0".freeze
    FIRST_CODE = 3001
    LAST_CODE = 3033
    BYTES_PER_KANA = 'あ'.length # 3 where strings count bytes, as in the engine

    @active = false
    @warned = {}

    class << self
      def active?; @active end

      attr_writer :active

      def patched_game?(dir)
        return true if File.exist?("#{dir}/accord.dll")

        exe = "#{dir}/RPG_RT.exe"
        File.exist?(exe) && File.open(exe, 'rb') { |f| f.read.include?(EXE_MARK) }
      rescue StandardError => e
        $stderr.puts "[RPG2k] Maniac Patch: cannot read RPG_RT.exe: #{e.message}"
        false
      end

      def code?(code); code >= FIRST_CODE && code <= LAST_CODE end

      # Each thing left out is said once.
      def warn_once(what)
        return if @warned[what]

        @warned[what] = true
        $stderr.puts "[RPG2k] Maniac Patch: #{what} is not supported"
      end

      # The characters of a text. The engine's strings count bytes, CRuby's count characters
      # (Scene::Base::UTF8_AWARE_STRINGS), so every place and length in a text goes through these arrays.
      def chars(text)
        return text.chars if BYTES_PER_KANA == 1

        out = []
        i = 0
        while i < text.bytesize
          b = text.getbyte(i)
          n = b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4
          out << text.byteslice(i, n)
          i += n
        end
        out
      end

      # Where the characters +part+ begin in +chars+, from +at+ on, or nil.
      def find(chars, part, at)
        while at + part.size <= chars.size
          i = 0
          i += 1 while i < part.size && chars[at + i] == part[i]
          return at if i == part.size

          at += 1
        end
        nil
      end

      # `\t[n]` (a string variable) in a message, before its other codes are read. Codes in its text work too.
      def expand_strings(text, state)
        return text unless @active && (text.include?("\\t") || text.include?("\\T"))

        out = +''
        i = 0
        n = text.length
        while i < n
          if text[i] == "\\" && i + 2 < n && (text[i + 1] == 't' || text[i + 1] == 'T') && text[i + 2] == '['
            id, i = Message.parse_bracket_value(text, i + 2, state.variables)
            out << state.strings[id]
          elsif text[i] == "\\" && i + 1 < n
            out << text[i] << text[i + 1]
            i += 2
          else
            out << text[i]
            i += 1
          end
        end
        out
      end
    end

    # String variables: 1-indexed text, empty by default.
    class Strings
      def initialize; @data = {} end

      def [](id); @data[id] || '' end

      def []=(id, text)
        return if id <= 0

        text.empty? ? @data.delete(id) : @data[id] = text
      end

      def to_h; @data end

      def replace(data); @data = data || {} end
    end

    # An expression, as the bytes its command's parameters hold (least significant first): prefix notation, each
    # opcode followed by its operands. A value is an Integer, or an Array for a list or a range of them.
    class Expression
      def initialize(interpreter, params, first, words)
        @it = interpreter
        @bytes = []
        i = 0
        while i < words
          w = params[first + i] || 0
          @bytes.push(w & 255, (w >> 8) & 255, (w >> 16) & 255, (w >> 24) & 255)
          i += 1
        end
        @at = 0
      end

      def value; number(node(true)) end

      # The values of expressions one after another, up to an empty one.
      def values
        out = []
        out << value while (@bytes[@at] || 0) != 0
        out
      end

      private

      def byte
        b = @bytes[@at] || 0
        @at += 1
        b
      end

      def bytes4
        v = byte | (byte << 8) | (byte << 16)
        top = byte
        top >= 128 ? v - 0x1000000 * (256 - top) : v + 0x1000000 * top
      end

      def count
        n = byte
        n >= 128 ? bytes4 : n
      end

      def number(v)
        v = v[0] while v.is_a?(Array)
        v || 0
      end

      # One node; with +run+ false it is only read past (the branch not taken).
      def node(run)
        op = byte
        case op
        when 0 then 0
        when 1, 4 then byte
        when 2, 5 then byte | (byte << 8)
        when 3, 6 then bytes4
        when 8, 9, 13, 14 then read_target(op, node(run), run)
        when 19 then Array.new(count) { number(node(run)) }
        when 24 then Game.var_op(2, 0, number(node(run)))
        when 25 then number(node(run)) == 0 ? 1 : 0
        when 26 then -number(node(run)) - 1
        when 34..44 then assign(op - 34, run)
        when 48..57 then arithmetic(op - 47, node(run), node(run))
        when 58..63 then compare(op - 58, number(node(run)), number(node(run)))
        when 64 then either(run)
        when 65 then both(run)
        when 66 then range(number(node(run)), number(node(run)), run)
        when 67 then subscript(node(run), number(node(run)))
        when 72 then choose(run)
        when 78 then call(run)
        else
          Maniac.warn_once("expression code #{op}") if run
          @at = @bytes.size
          0
        end
      end

      def choose(run)
        yes = number(node(run)) != 0
        a = node(run && yes)
        b = node(run && !yes)
        yes ? a : b
      end

      def either(run)
        a = number(node(run)) != 0
        b = number(node(run && !a)) != 0
        a || b ? 1 : 0
      end

      def both(run)
        a = number(node(run)) != 0
        b = number(node(run && a)) != 0
        a && b ? 1 : 0
      end

      def compare(op, a, b)
        @it.compare(a, b, op) ? 1 : 0
      end

      def arithmetic(op, a, b)
        return a.map { |v| Game.var_op(op, number(v), number(b)) } if a.is_a?(Array)

        Game.var_op(op, a, number(b))
      end

      def range(a, b, run)
        return 0 unless run

        a, b = b, a if a > b
        (a..b).to_a
      end

      def subscript(list, i)
        list.is_a?(Array) && i >= 0 ? list[i] || 0 : 0
      end

      def read_target(op, id, run)
        return 0 unless run
        return id.map { |one| read_target(op, number(one), true) } if id.is_a?(Array)

        case op
        when 8 then @it.variables[id]
        when 9 then @it.switches[id] ? 1 : 0
        when 13 then @it.variables[@it.variables[id]]
        else @it.switches[@it.variables[id]] ? 1 : 0
        end
      end

      def assign(op, run)
        kind = byte
        ids = node(run)
        value = node(run)
        return 0 unless run

        result = 0
        ids = [ids] unless ids.is_a?(Array)
        ids.each_with_index do |id, i|
          id = number(id)
          id = @it.variables[id] if kind == 13 || kind == 14
          v = value.is_a?(Array) ? value[i] || 0 : value
          result = store(kind == 8 || kind == 13, id, op, number(v))
        end
        result
      end

      def store(variable, id, op, v)
        return 0 if id <= 0
        return @it.variables[id] = Game.var_op(op, @it.variables[id], v) if variable

        on = Game.var_op(op, @it.switches[id] ? 1 : 0, v) != 0
        @it.switches[id] = on
        on ? 1 : 0
      end

      def call(run)
        id = byte
        args = Array.new(count) { number(node(run)) }
        run ? @it.maniac_function(id, args) : 0
      end
    end
  end

  class Party
    # Row +id+ of a database table, for a name or a description.
    def maniac_table(table, id)
      LCF.field?(@db, table) ? @db[table][id] : nil
    end
  end

  # The patch's side of the interpreter: #execute hands each command to #maniac_command first, in a patched game.
  class Interpreter
    # Commands that got only modes for their stock values: code => [the parameter of modes, the parameter each mode
    # (4 bits, lowest first) is for, -1 for the string, and the parameter holding a string variable's id].
    MODED = {
      10130 => [[3, [-1, 1], 4]],                  # face
      10610 => [[1, [0, -1], 2]],                  # actor name
      10620 => [[1, [0, -1], 2]],                  # actor title
      10630 => [[3, [0, -1, 1], 4]],               # actor sprite
      10640 => [[2, [0, -1, 1], 3]],               # actor face
      10660 => [[5, [-1, 1, 2, 3, 4], 6]],         # system BGM
      10670 => [[4, [-1, 1, 2, 3], 5]],            # system sound
      10680 => [[2, [-1], 3]],                     # system graphic
      10870 => [[2, [0, 1], nil]],                 # swap events
      11320 => [[7, [0, 1, 2, 3, 4], nil]],        # flash event
      11510 => [[4, [-1, 0, 1, 2, 3], 5]],         # BGM
      11550 => [[3, [-1, 0, 1, 2], 4]],            # sound
      11710 => [[1, [0], nil]],                    # tileset
      11720 => [[6, [-1], 7]]                      # panorama
    }.freeze

    # Nested loops: what the running count of each needs, by the depth of calls and the Loop command's place.
    class ManiacLoop
      attr_accessor :from, :to, :pass

      def initialize(from, to)
        @from = from
        @to = to
        @pass = 0
      end
    end

    # The command to run in the stock way, or nil once it is done.
    def maniac_command(cmd)
      code = cmd.code
      return maniac_new_command(cmd) if Game::Maniac.code?(code)

      case code
      when 10220 then maniac_control_vars(cmd)
      when 12010 then maniac_conditional(cmd)
      when 12210 then maniac_loop(cmd)
      when 22210 then maniac_end_loop(cmd)
      when 12220 then maniac_break(cmd)
      when 11410 then maniac_wait(cmd)
      when 12330 then maniac_call_event(cmd)
      when 12320 then maniac_erase_event(cmd)
      when 11110 then maniac_show_picture(cmd)
      when 11120 then maniac_move_picture(cmd)
      when 11130 then maniac_erase_picture(cmd)
      when 11910 then maniac_system_function(cmd)
      when 11930 then maniac_restrict(cmd)
      when 11060 then maniac_pan(cmd)
      when 10710
        cmd.param(0) == 2 ? maniac_rewrite(cmd, 0 => 0, 1 => variables[variables[cmd.param(1)]]) : cmd
      else
        moded = MODED[code]
        moded ? maniac_moded(cmd, moded[0]) : cmd
      end
    end

    # A value as its mode says: 0 itself, 1 a variable, 2 the variable a variable names, 3 and 4 the same for switches.
    def maniac_value(mode, x)
      case mode
      when 0 then x
      when 1 then variables[x]
      when 2 then variables[variables[x]]
      when 3 then switches[x] ? 1 : 0
      when 4 then switches[variables[x]] ? 1 : 0
      else
        Game::Maniac.warn_once("value mode #{mode}")
        x
      end
    end

    # Parameter +i+, whose mode is the 4 bits number +nibble+ of parameter +modes+.
    def maniac_param(cmd, i, modes, nibble = 0)
      maniac_value(maniac_nibble(cmd.param(modes), nibble), cmd.param(i))
    end

    def maniac_nibble(value, i); (value >> (4 * i)) & 15 end

    def maniac_string(mode, id, own)
      case mode
      when 0 then own
      when 1 then @state.strings[id]
      when 2 then @state.strings[variables[id]]
      else
        Game::Maniac.warn_once("text mode #{mode}")
        own
      end
    end

    # An expression's function (and Control Variables' operands of the same kinds).
    def maniac_function(id, args)
      a = args[0] || 0
      b = args[1] || 0
      c = args[2] || 0
      case id
      when 0 then maniac_random(a, b)
      when 1 then maniac_stock_operand(4, a, b)
      when 2 then maniac_stock_operand(6, a, b)
      when 3 then maniac_actor(party.roster[a], a, b)
      when 4 then maniac_member(a, b)
      when 5 then maniac_stock_operand(8, a, b)
      when 6 then maniac_other(a)
      when 7..10, 16, 17 then Game.maniac_math(id, a, b, c, 0)
      when 11 then Game.maniac_math(id, a, b, c, 0)
      when 12 then a < b ? a : b
      when 13 then a > b ? a : b
      when 14 then a < 0 ? Game.var_op(2, 0, a) : a
      when 15 then b > c ? Game.clamp(a, c, b) : Game.clamp(a, b, c)
      when 18
        b, c = c, b if b > c
        a >= b && a <= c ? 1 : 0
      when 19 then Game.maniac_math(id, a, b, c, args[3] || 0)
      when 20..22 then maniac_reduce(id - 20, a, b)
      else
        Game::Maniac.warn_once("expression function #{id}")
        0
      end
    end

    private

    # The same command with other parameters (and text).
    def maniac_rewrite(cmd, changes, string = nil)
      params = cmd.parameters.dup
      changes.each do |i, v|
        params << 0 while params.size < i
        params[i] = v
      end
      LCF::EventCommand.build(cmd.code, cmd.indent, string || cmd.string, params)
    end

    def maniac_moded(cmd, moded)
      modes = cmd.param(moded[0])
      return cmd if modes == 0

      changes = { moded[0] => 0 }
      string = nil
      moded[1].each_with_index do |i, nibble|
        mode = maniac_nibble(modes, nibble)
        next if mode == 0

        if i < 0
          string = maniac_string(mode, cmd.param(moded[2]), cmd.string)
        else
          changes[i] = maniac_value(mode, cmd.param(i))
        end
      end
      maniac_rewrite(cmd, changes, string)
    end

    # ---- Variables --------------------------------------------------------------------------------------------------

    def maniac_control_vars(cmd)
      first, last = maniac_targets(cmd)
      return nil if last < first || last <= 0

      first = 1 if first < 1
      op = cmd.param(3)
      kind = cmd.param(4)
      each_time = kind == 3 || kind == 21 || kind == 1 || kind == 2
      value = maniac_operand(cmd, kind) unless each_time
      id = first
      while id <= last
        value = maniac_operand(cmd, kind) if each_time
        variables[id] = Game.var_op(op, variables[id], value)
        id += 1
      end
      nil
    end

    def maniac_targets(cmd)
      a = cmd.param(1)
      b = cmd.param(2)
      case cmd.param(0)
      when 0 then b = a
      when 1 then nil
      when 2 then b = a = variables[a]
      when 3
        a = variables[a]
        b = variables[b]
      when 4 then b = a = Game::Maniac::Expression.new(self, cmd.parameters, a + 1, cmd.param(a)).value
      else
        Game::Maniac.warn_once("Control Variables target #{cmd.param(0)}")
        return [1, 0]
      end
      a <= b ? [a, b] : [b, a]
    end

    def maniac_operand(cmd, kind)
      a = cmd.param(5)
      b = cmd.param(6)
      case kind
      when 0 then a
      when 1 then variables[a]
      when 2 then variables[variables[a]]
      when 3 then maniac_random(maniac_param(cmd, 5, 7), maniac_param(cmd, 6, 7, 1))
      when 4, 6, 8 then maniac_stock_operand(kind, maniac_param(cmd, 5, 7), b)
      when 5
        id = maniac_param(cmd, 5, 7)
        maniac_actor(party.roster[id], id, b)
      when 7 then maniac_other(a)
      when 9 then maniac_member(maniac_param(cmd, 5, 7), b)
      when 10 then maniac_value(b == 0 ? 3 : 4, a)
      when 11 then Game.maniac_math(7, maniac_param(cmd, 5, 7), maniac_param(cmd, 6, 7, 1), 0, 0)
      when 12 then Game.maniac_math(8, maniac_param(cmd, 5, 7), b, 0, 0)
      when 13, 14
        Game.maniac_math(kind - 4, maniac_param(cmd, 5, 7), maniac_param(cmd, 8, 7, 1), b, 0)
      when 15 then Game.maniac_math(11, maniac_param(cmd, 5, 8), maniac_param(cmd, 6, 8, 1), cmd.param(7), 0)
      when 16, 17 then maniac_function(kind - 4, [maniac_param(cmd, 5, 7), maniac_param(cmd, 6, 7, 1)])
      when 18 then maniac_function(14, [maniac_param(cmd, 5, 6)])
      when 19 then Game.var_op(a, maniac_param(cmd, 6, 8), maniac_param(cmd, 7, 8, 1))
      when 20
        yes = compare(maniac_param(cmd, 6, 10), maniac_param(cmd, 7, 10, 1), a)
        yes ? maniac_param(cmd, 8, 10, 2) : maniac_param(cmd, 9, 10, 3)
      when 21 then Game::Maniac::Expression.new(self, cmd.parameters, 6, a).value
      when 22
        Game.maniac_math(19, maniac_param(cmd, 6, 5), maniac_param(cmd, 7, 5, 1), maniac_param(cmd, 8, 5, 2),
                         maniac_param(cmd, 9, 5, 3))
      when 23..25 then maniac_reduce(kind - 23, maniac_param(cmd, 6, 5), maniac_param(cmd, 7, 5, 1))
      else
        Game::Maniac.warn_once("Control Variables operand #{kind}")
        0
      end
    end

    # An operand the stock command has: an item, an event or a monster.
    def maniac_stock_operand(kind, id, attribute)
      return id == 0 ? @event_id || 0 : id if kind == 6 && attribute == 6 && id != CHAR_THIS_EVENT
      return @event_id || 0 if kind == 6 && attribute == 6
      return maniac_gauge(@battle&.enemy(id)) if kind == 8 && attribute == 9

      operand_value(LCF::EventCommand.build(10220, 0, '', [0, 0, 0, 0, kind, id, attribute]))
    end

    def maniac_member(position, attribute)
      actor = position < 0 ? nil : party.actors[position]
      maniac_actor(actor, actor ? actor.id : 0, attribute)
    end

    def maniac_actor(actor, id, attribute)
      return 0 unless actor

      case attribute
      when 15 then id
      when 16
        maniac_gauge(@battle&.ally_by_actor_id(id))
      when 17 then actor.next_level_exp || 0
      else actor_operand(LCF::EventCommand.build(10220, 0, '', [0, 0, 0, 0, 5, id, attribute]))
      end
    end

    def maniac_other(what)
      return other_operand(LCF::EventCommand.build(10220, 0, '', [0, 0, 0, 0, 7, what])) if what < 10

      case what
      when 10
        now = Time.now
        now.year % 100 * 10_000 + now.month * 100 + now.day
      when 11
        now = Time.now
        now.hour * 10_000 + now.min * 100 + now.sec
      when 12 then RGSS::Graphics.frame_count
      when 13 then 241_028 # the version this follows
      else 0
      end
    end

    def maniac_random(a, b)
      a, b = b, a if a > b
      span = Game.var_op(2, b, a)
      return Game.var_op(1, a, 0) if span <= 0

      rng = (@rng ||= Game::Rng.new(0x2000))
      return a + rng.random(span + 1) if span < 65_536

      Game.var_op(1, a, Game.var_op(5, rng.random(32_768) * 65_536 + rng.random(65_536), span))
    end

    # The sum, minimum or maximum of +n+ variables.
    def maniac_reduce(how, first, n)
      return 0 if n <= 0

      total = variables[first]
      i = 1
      while i < n
        v = variables[first + i]
        total = if how == 0 then Game.var_op(1, total, v)
                elsif how == 1 then v < total ? v : total
                else v > total ? v : total
                end
        i += 1
      end
      total
    end

    # ---- Branches, loops and calls ----------------------------------------------------------------------------------

    def maniac_conditional(cmd)
      met = case cmd.param(0)
            when 1
              return cmd unless cmd.param(2) == 2
              compare(variables[cmd.param(1)], variables[variables[cmd.param(3)]], cmd.param(4))
            when 4 then return cmd.param(3) == 0 ? cmd : maniac_rewrite(cmd, 1 => maniac_param(cmd, 1, 3), 3 => 0)
            when 5 then return cmd.param(4) == 0 ? cmd : maniac_rewrite(cmd, 1 => maniac_param(cmd, 1, 4), 4 => 0)
            when 6
              id = maniac_param(cmd, 1, 3)
              return maniac_rewrite(cmd, 1 => id, 3 => 0) unless cmd.param(4) == 1
              maniac_character?(id)
            when 12 then maniac_engine_state?(cmd.param(1))
            when 13 then switches[variables[cmd.param(1)]] == (cmd.param(2) == 0)
            when 14
              compare(variables[variables[cmd.param(1)]], maniac_param(cmd, 3, 2), cmd.param(4))
            when 15 then maniac_text_condition(cmd)
            when 16
              Game::Maniac::Expression.new(self, cmd.parameters, 6, cmd.param_count - 6).value != 0
            else return cmd
            end
      @last_condition_matched = met
      return nil if met

      skip_to(SKIP_TO_ELSE_OR_END_BRANCH, cmd.indent)
      consume
      nil
    end

    def maniac_character?(id)
      id = character_ref(id)
      return false unless id
      return true if id >= 10_000

      info = map_info
      info.respond_to?(:event_position) && !info.event_position(id).nil?
    end

    def maniac_engine_state?(what)
      case what
      when 2, 3 then true
      else false # 0 just after a load, 1 a joypad
      end
    end

    def maniac_text_condition(cmd)
      modes = cmd.param(1)
      left = maniac_string(maniac_nibble(modes, 0) + 1, cmd.param(2), '')
      right = maniac_string(maniac_nibble(modes, 1), cmd.param(3), cmd.string)
      if cmd.param(4) & 256 != 0
        left = left.downcase
        right = right.downcase
      end
      case cmd.param(4) & 3
      when 0 then left == right
      when 1 then left != right
      when 2 then left.include?(right)
      else !left.include?(right)
      end
    end

    def maniac_loop(cmd)
      return nil if cmd.param(0) == 0

      at = @index - 1
      state = ManiacLoop.new(maniac_param(cmd, 2, 1), maniac_param(cmd, 3, 1, 1))
      (@maniac_loops ||= {})[maniac_loop_key(at)] = state
      maniac_leave_loop(cmd.indent) unless maniac_loop_on?(cmd, state, true)
      nil
    end

    def maniac_loops?; !(@maniac_loops.nil? || @maniac_loops.empty?) end

    def maniac_loop_key(at); @call_stack.size * 0x100000 + at end

    # Whether the pass that is about to start runs; sets the loop's index variable.
    def maniac_loop_on?(cmd, state, entered)
      n = state.pass
      case cmd.param(0)
      when 1
        on = n < state.from
        index = n
      when 2
        index = state.from + n
        on = index <= state.to
      when 3
        index = state.from - n
        on = index >= state.to
      when 4, 5
        index = n
        on = (cmd.param(0) == 5 && entered) ||
             compare(maniac_param(cmd, 2, 1), maniac_param(cmd, 3, 1, 1), (cmd.param(1) >> 8) & 255)
      else
        Game::Maniac.warn_once("loop kind #{cmd.param(0)}")
        return false
      end
      variables[cmd.param(4)] = index if on && cmd.param(4) > 0
      on
    end

    def maniac_end_loop(cmd)
      do_end_loop(cmd)
      at = @index - 1
      return nil if at < 0 || @list.code_at(at) != Cmd::LOOP

      start = @list.command(at)
      return nil if start.param(0) == 0

      # A jump into the loop has no count: it starts anew.
      state = ((@maniac_loops ||= {})[maniac_loop_key(at)] ||=
        ManiacLoop.new(maniac_param(start, 2, 1), maniac_param(start, 3, 1, 1)))
      state.pass += 1
      maniac_leave_loop(cmd.indent) unless maniac_loop_on?(start, state, false)
      nil
    end

    # The loops around +index+ of call +depth+'s commands, for a save: a count and an end for each level, as EasyRPG
    # Player keeps them. nil without any.
    def maniac_saved_loops(depth, list, index)
      return nil if @maniac_loops.nil? || @maniac_loops.empty?

      out = nil
      maniac_loops_around(list, index) do |at, cmd|
        state = @maniac_loops[depth * 0x100000 + at]
        next if state.nil?

        pair = case cmd.param(0)
               when 1 then [state.pass, state.from - 1]
               when 2 then [state.from + state.pass, state.to]
               when 3 then [state.from - state.pass, state.to]
               else [state.pass, 0]
               end
        out ||= Array.new((cmd.indent + 1) * 2, 0) # the innermost comes first
        out[cmd.indent * 2] = pair[0]
        out[cmd.indent * 2 + 1] = pair[1]
      end
      out
    end

    def maniac_restore_loops(depth, list, index, saved)
      return if saved.nil? || saved.empty?

      maniac_loops_around(list, index) do |at, cmd|
        now, last = saved[cmd.indent * 2], saved[cmd.indent * 2 + 1]
        next if now.nil? || last.nil?

        state = case cmd.param(0)
                when 1 then ManiacLoop.new(last + 1, 0)
                when 2, 3 then ManiacLoop.new(now, last)
                else ManiacLoop.new(0, 0)
                end
        state.pass = now unless cmd.param(0) == 2 || cmd.param(0) == 3
        (@maniac_loops ||= {})[depth * 0x100000 + at] = state
      end
    end

    # Yields the place and command of each loop of the patch's that holds +index+, the innermost first.
    def maniac_loops_around(list, index)
      return if index <= 0 || index >= list.size

      # On an End Loop that ran, the next command is one level further out than the loop's own.
      indent = list.indent_at(index)
      indent += 1 if list.code_at(index) == Cmd::END_LOOP
      at = index - 1
      while at >= 0 && indent > 0
        if list.indent_at(at) < indent
          indent = list.indent_at(at)
          if list.code_at(at) == Cmd::LOOP
            cmd = list.command(at)
            yield at, cmd if cmd.param(0) > 0
          end
        end
        at -= 1
      end
    end

    # Past the End Loop of the loop whose Loop is at +indent+.
    def maniac_leave_loop(indent)
      skip_to(MANIAC_END_LOOPS, indent)
      consume
    end

    MANIAC_END_LOOPS = [22210].freeze # Cmd::END_LOOP, which this file loads before

    # Break or continue, some levels out. The stock command goes to the next End Loop, whatever its level.
    def maniac_break(cmd)
      indent = cmd.indent
      levels = cmd.param(1) + 1
      j = @index
      while j < @list.size
        if @list.code_at(j) == Cmd::END_LOOP && @list.indent_at(j) < indent
          indent = @list.indent_at(j)
          levels -= 1
          if levels <= 0
            @index = cmd.param(0) == 1 ? j : j + 1
            return nil
          end
        end
        j += 1
      end
      nil
    end

    def maniac_wait(cmd)
      time = maniac_param(cmd, 0, 2)
      return maniac_rewrite(cmd, 0 => time) unless cmd.param(1) == 256

      @wait_exact = time < 1 ? 1 : time
      @wait_kind = :wait
      @waiting = true
      nil
    end

    def maniac_call_event(cmd)
      case cmd.param(0)
      when 3 then maniac_rewrite(cmd, 0 => 0, 1 => variables[cmd.param(1)])
      when 4 then maniac_rewrite(cmd, 0 => 0, 1 => variables[variables[cmd.param(1)]])
      else cmd
      end
    end

    def maniac_erase_event(cmd)
      return cmd if cmd.param_count == 0

      id = maniac_param(cmd, 2, 0, 1)
      return cmd if cmd.param(1) == 0 && (id == 0 || id == CHAR_THIS_EVENT || id == @event_id)

      id = @event_id if id == 0 || id == CHAR_THIS_EVENT
      info = map_info
      info.maniac_set_event(id, cmd.param(1) != 0) if info.respond_to?(:maniac_set_event)
      nil
    end

    # ---- Pictures ---------------------------------------------------------------------------------------------------

    def maniac_show_picture(cmd)
      modes = cmd.param(17)
      changes = { 0 => maniac_param(cmd, 0, 17), 5 => maniac_param(cmd, 5, 20), 6 => maniac_param(cmd, 6, 21) }
      maniac_picture_tone(cmd, changes)
      name = maniac_string(maniac_nibble(modes, 2), cmd.param(30), cmd.string)
      digits = cmd.param(18)
      if digits > 0 && cmd.param(19) > 0
        number = variables[cmd.param(19)].to_s
        number = "0#{number}" while number.length < digits
        name = Game::Maniac.chars(name)
        name = name[0, name.size > digits ? name.size - digits : 0].join + number
      end
      changes[1] = maniac_picture_position(cmd, changes)
      changes[4] = cmd.param(4) & 1
      return maniac_show_look(cmd, changes, name) if maniac_looks?(cmd, changes)

      maniac_rewrite(cmd, changes, name)
    end

    def maniac_move_picture(cmd)
      flags = cmd.param(15)
      id = maniac_param(cmd, 0, 17)
      changes = { 0 => id, 5 => maniac_param(cmd, 5, 20), 6 => maniac_param(cmd, 6, 21) }
      maniac_picture_tone(cmd, changes)
      changes[1] = maniac_picture_position(cmd, changes)
      pic = @state.pictures[id]
      if pic && flags & 2 != 0
        changes[2] += pic.x
        changes[3] += pic.y
        changes[5] += pic.zoom
        changes[6] += 100 - (pic.opacity * 100 + 127) / 255
      end
      if pic && flags & 4 != 0
        changes[8] = pic.red
        changes[9] = pic.green
        changes[10] = pic.blue
        changes[11] = pic.saturation
      end
      changes[15] = flags & 1
      time = maniac_param(cmd, 14, 17, 2)
      frames = time >= 0 ? time * FRAMES_PER_TENTH : -time
      frames = pic.frames_left if pic && flags & 64 != 0
      maniac_move_look(cmd, id, frames)
      pic = @state.pictures[id]
      if pic && cmd.param(1) >> 8 != 0 && flags & 2 == 0
        high = maniac_zoom_y(cmd, 20, 18) || changes[5]
        dx, dy = maniac_origin(pic, cmd.param(1) >> 8, flags & 256 != 0, changes[5], high)
        changes[2] += dx
        changes[3] += dy
      end
      return maniac_rewrite(cmd, changes.merge(14 => time)) if time >= 0 && flags & 64 == 0

      # A time in frames: the stock command counts tenths of a second.
      return nil if block_pending_picture_command || pic.nil?

      @state.move_picture(id, changes[2], changes[3], changes[5], trans_to_opacity(changes[6]), changes[8] || cmd.param(8),
                          changes[9] || cmd.param(9), changes[10] || cmd.param(10), changes[11] || cmd.param(11), frames)
      return nil if changes[15] == 0

      @wait_kind = :picture
      @waiting = true
      nil
    end

    # The four parts of the tone share one mode.
    def maniac_picture_tone(cmd, changes)
      return if maniac_nibble(cmd.param(17), 3) == 0

      (8..11).each { |i| changes[i] = maniac_param(cmd, i, 17, 3) }
    end

    # Both coordinates as numbers, so the position's own mode is 0.
    def maniac_picture_position(cmd, changes)
      mode = cmd.param(1) & 255
      changes[2] = maniac_value(mode, cmd.param(2))
      changes[3] = maniac_value(mode, cmd.param(3))
      0
    end

    def maniac_erase_picture(cmd)
      a = cmd.param(0)
      b = a
      case cmd.param(1)
      when 0 then return cmd
      when 1 then a = b = variables[a]
      when 2 then b = cmd.param(2)
      when 3
        a = variables[a]
        b = variables[cmd.param(2)]
      when 4 then a = b = variables[variables[a]]
      else
        a = 1
        b = Game::Maniac::MAX_PICTURE_ID
      end
      return nil if block_pending_picture_command

      a, b = b, a if a > b
      @state.pictures.keys.each { |id| @state.erase_picture(id) if id >= a && id <= b }
      nil
    end

    # ---- The menus --------------------------------------------------------------------------------------------------

    def maniac_system_function(cmd)
      return nil if cmd.param(1) == 1 # the debug window's pause

      case cmd.param(0)
      when 0 then return cmd
      when 1 then do_open_load_menu(cmd)
      when 2 then do_open_main_menu(cmd)
      when 3 then do_toggle_fullscreen(cmd)
      when 4 then do_open_video_options(cmd)
      when 7 then do_return_to_title(cmd)
      else Game::Maniac.warn_once("system function #{cmd.param(0)}")
      end
      nil
    end

    def maniac_restrict(cmd)
      return cmd unless cmd.param(0) == -1

      mask = cmd.param(1)
      @state.save_access = mask & 1 == 0
      @state.menu_access = mask & 4 == 0
      nil
    end

    # ---- The patch's own commands -----------------------------------------------------------------------------------

    def maniac_new_command(cmd)
      case cmd.code
      when 3001 then maniac_save_info(cmd)
      when 3002 then maniac_save(cmd)
      when 3003 then maniac_load(cmd)
      when 3004, 3018, 3031 then nil # the end of a load, options of the window, a script's further lines
      when 3005
        variables[cmd.param(0)] = RGSS::Input.mouse_x if cmd.param(0) > 0
        variables[cmd.param(1)] = RGSS::Input.mouse_y if cmd.param(1) > 0
      when 3007 then maniac_string_picture(cmd)
      when 3009..3012 then maniac_battle_command(cmd)
      when 3008 then maniac_picture_info(cmd)
      when 3013 then maniac_array(cmd)
      when 3014 then maniac_keys(cmd)
      when 3015 then maniac_rewrite_map(cmd)
      when 3016 then maniac_shared_save(cmd)
      when 3026 then maniac_write_picture(cmd)
      when 3017 then maniac_renumber_pictures(cmd)
      when 3019 then return maniac_call_command(cmd)
      when 3020 then maniac_control_strings(cmd)
      when 3021 then maniac_game_info(cmd)
      when 3025 then maniac_edit_picture(cmd)
      else Game::Maniac.warn_once("event command #{cmd.code}")
      end
      nil
    end

    def maniac_save_info(cmd)
      info = map_info
      slot = maniac_param(cmd, 1, 0)
      pv = info.respond_to?(:maniac_save_info) ? info.maniac_save_info(slot) : nil
      pv ||= [0, 0, 0, 0]
      pv.each_with_index { |v, i| variables[cmd.param(2 + i)] = v if cmd.param(2 + i) > 0 }
      Game::Maniac.warn_once("a saved game's faces as pictures") if (8..11).any? { |i| cmd.param(i) != 0 }
    end

    def maniac_save(cmd)
      info = map_info
      slot = maniac_param(cmd, 1, 0)
      return if slot <= 0

      ok = info.respond_to?(:maniac_save) && info.maniac_save(slot)
      variables[cmd.param(3)] = ok ? 1 : 0 if cmd.param(2) == 1 && cmd.param(3) > 0
    end

    def maniac_load(cmd)
      info = map_info
      slot = maniac_param(cmd, 1, 0)
      return unless slot > 0 && info.respond_to?(:maniac_load) && info.maniac_load(slot)

      @wait_kind = :maniac_load # until the loaded game takes this one's place
      @waiting = true
    end

    def maniac_array(cmd)
      op = cmd.param(0)
      a = maniac_param(cmd, 2, 1)
      n = maniac_param(cmd, 3, 1, 1)
      b = maniac_param(cmd, 4, 1, 2)
      return if a < 1 || n <= 0

      old = Array.new(n) { |i| variables[a + i] }
      other = b >= 1 && op != 5 && op != 20 ? Array.new(n) { |i| variables[b + i] } : []
      case op
      when 0 then maniac_store(b, old)
      when 1
        maniac_store(a, other) unless other.empty?
        maniac_store(b, old)
      when 2 then maniac_store(a, old.sort)
      when 3 then maniac_store(a, old.sort.reverse)
      when 4 then maniac_store(a, maniac_shuffle(n).map { |i| old[i] })
      when 5 then maniac_store(a, Array.new(n) { |i| Game.var_op(1, b, i) })
      when 6..15
        maniac_store(a, Array.new(n) { |i| Game.var_op(op - 5, old[i], other[i]) }) unless other.empty?
      when 16 then maniac_store(b, old.map { |id| variables[id] })
      when 17..19
        order = if op == 19 then maniac_shuffle(n)
                else
                  up = Array.new(n) { |i| i }.sort { |x, y| old[x] == old[y] ? x <=> y : old[x] <=> old[y] }
                  op == 17 ? up : up.reverse
                end
        maniac_store(a, order.map { |i| old[i] })
        maniac_store(b, order.map { |i| other[i] }) unless other.empty?
      when 20 then maniac_store(a, Array.new(n, b))
      when 21 then maniac_store(a, old.reverse)
      when 22 then maniac_store(a, other) unless other.empty?
      else Game::Maniac.warn_once("variable array operation #{op}")
      end
    end

    def maniac_store(first, values)
      return if first < 1

      values.each_with_index { |v, i| variables[first + i] = v }
    end

    def maniac_shuffle(n)
      order = Array.new(n) { |i| i }
      i = n - 1
      while i > 0
        j = maniac_random(0, i)
        order[i], order[j] = order[j], order[i]
        i -= 1
      end
      order
    end

    # Windows' key numbers in the order function 0 gives them: letters, digits, arrows, Enter, Shift, Ctrl, Alt, Space
    # and the mouse's buttons. The wheel's two places follow.
    MANIAC_KEYS = ((65..90).to_a + (48..57).to_a + [37, 38, 39, 40, 13, 16, 17, 18, 32, 1, 2, 4]).freeze

    def maniac_key(code)
      # nil until the window has seen a key, as in a terminal: the mouse is known all the same.
      return RGSS::Input.mouse_pressed? ? 1 : 0 if code == 1

      ((RGSS._vkey(code, false) || 0) & 1)
    end

    # The wheel turned up, and down.
    def maniac_wheel
      turned = RGSS::Input.scroll_y
      [turned > 0 ? 1 : 0, turned < 0 ? 1 : 0]
    end

    def maniac_keys(cmd)
      first = cmd.param(1)
      return if first < 1

      case cmd.param(0)
      when 0
        bound = maniac_bound_keys
        maniac_store(first, MANIAC_KEYS.map { |code| bound.include?(code) ? 1 : maniac_key(code) } + maniac_wheel)
      when 1 then maniac_store(first, MANIAC_KEYS.map { |code| maniac_key(code) } + maniac_wheel)
      when 2 then variables[first] = maniac_key(maniac_param(cmd, 3, 2))
      when 3 then maniac_store(first, Array.new(MANIAC_PAD_INPUTS) { |i| maniac_pad(i) })
      when 4
        keys = @state.maniac_pad_keys || []
        maniac_store(first, Array.new(MANIAC_PAD_INPUTS) { |i| (keys[i] || 255) == 255 ? -1 : keys[i] })
      when 5 then @state.maniac_pad_keys = Array.new(MANIAC_PAD_INPUTS) { |i| variables[first + i] & 255 }
      else Game::Maniac.warn_once("key input #{cmd.param(0)}")
      end
    end

    # A gamepad's left, right, up, down and buttons 1 to 12, which RGSS._vkey numbers from 256.
    MANIAC_PAD_INPUTS = 16

    def maniac_pad(input); RGSS._vkey(256 + input, false) || 0 end

    # The keys that the gamepad's held inputs stand for.
    def maniac_bound_keys
      keys = @state.maniac_pad_keys
      return [] if keys.nil?

      keys.each_with_index.select { |_, i| maniac_pad(i) != 0 }.map { |key, _| key }
    end

    # A command whose code and parameters are computed.
    def maniac_call_command(cmd)
      modes = cmd.param(0)
      code = maniac_param(cmd, 1, 0)
      count = maniac_param(cmd, 3, 0, 2)
      args = case maniac_nibble(modes, 1)
             when 0 then Array.new(count) { |i| variables[cmd.param(2) + i] }
             when 1
               first = variables[cmd.param(2)]
               Array.new(count) { |i| variables[first + i] }
             when 3
               Array.new(cmd.param(3)) do |i|
                 maniac_value(maniac_nibble(cmd.param(cmd.param(2) + i / 4), i % 4), cmd.param(5 + i))
               end
             when 4 then Game::Maniac::Expression.new(self, cmd.parameters, 5, cmd.param_count - 5).values
             else
               Game::Maniac.warn_once("arguments of kind #{maniac_nibble(modes, 1)}")
               return nil
             end
      return nil if code == cmd.code

      text = maniac_string(maniac_nibble(modes, 3), cmd.param(4), cmd.string)
      maniac_command(LCF::EventCommand.build(code, cmd.indent, text, args))
    end

    def maniac_game_info(cmd)
      out = cmd.param(2)
      info = map_info
      case cmd.param(1)
      when 0 then maniac_store(out, [@state.map ? @state.map.width : 0, @state.map ? @state.map.height : 0])
      when 2 then maniac_store(out, [Game::SCREEN_W, Game::SCREEN_H])
      when 5 then maniac_store(out, [info.respond_to?(:maniac_tileset) ? info.maniac_tileset : 0])
      when 8 then maniac_store(out, info.respond_to?(:camera_position) ? info.camera_position : [0, 0])
      when 9 then maniac_store(out, [@state.screen.shake_offset, 0])
      else Game::Maniac.warn_once("game information of kind #{cmd.param(1)}")
      end
    end

    # ---- Text -------------------------------------------------------------------------------------------------------

    # One argument of Control Strings: a number or a text, by its mode. Texts written in the command are one after
    # another in its string, each as long as its parameter says.
    class ManiacTexts
      def initialize(text)
        @text = Game::Maniac.chars(text)
        @at = 0
      end

      def take(length)
        part = @text[@at, length] || []
        @at += length
        part.join
      end
    end

    def maniac_control_strings(cmd)
      texts = ManiacTexts.new(cmd.string)
      first = cmd.param(1)
      last = first
      case cmd.param(0) & 15
      when 1 then last = cmd.param(2)
      when 2 then last = first = variables[first]
      when 3
        first = variables[first]
        last = variables[cmd.param(2)]
      end
      first, last = last, first if first > last
      first = 1 if first < 1
      op = cmd.param(3) & 255
      if op > 1
        # A range fills a row of variables, but takes its texts anew for each.
        (first..last).each { |id| maniac_text_operation(cmd, op, id, ManiacTexts.new(cmd.string), id - first) }
        return
      end
      text = maniac_make_text(cmd, (cmd.param(3) >> 8) & 255, texts)
      return if text.nil?

      text = Game::Message.expand(Game::Maniac.expand_strings(text, @state), variables, maniac_names) if maniac_flag?(cmd, 2)
      (first..last).each { |id| @state.strings[id] = op == 0 ? text : @state.strings[id] + text }
    end

    def maniac_flag?(cmd, bit); (cmd.param(3) >> 16) & bit != 0 end

    def maniac_names
      ->(id) { id == 0 && party.actors[0] ? party.actors[0].name : (party.roster[id] ? party.roster[id].name : '') }
    end

    def maniac_arg(cmd, k); maniac_value(maniac_nibble(cmd.param(0), k + 1), cmd.param(4 + k)) end

    def maniac_text_arg(cmd, k, texts)
      mode = maniac_nibble(cmd.param(0), k + 1)
      mode == 0 ? texts.take(cmd.param(4 + k)) : maniac_string(mode, cmd.param(4 + k), '')
    end

    def maniac_make_text(cmd, function, texts)
      case function
      when 0
        text = maniac_text_arg(cmd, 0, texts)
        maniac_pad(text, maniac_arg(cmd, 1))
      when 1
        n = maniac_arg(cmd, 0)
        digits = maniac_flag?(cmd, 1) ? Game.maniac_hex(n) : (n < 0 ? -n : n).to_s
        width = maniac_arg(cmd, 1)
        digits = "0#{digits}" while digits.length < width
        n < 0 && !maniac_flag?(cmd, 1) ? "-#{digits}" : digits
      when 2 then maniac_pad(switches[maniac_arg(cmd, 0)] ? 'ON' : 'OFF', maniac_arg(cmd, 1))
      when 3 then maniac_name(maniac_arg(cmd, 0), maniac_arg(cmd, 1), maniac_arg(cmd, 2) == 1)
      when 4 then maniac_description(maniac_arg(cmd, 0), maniac_arg(cmd, 1), maniac_arg(cmd, 2) == 1)
      when 6 then maniac_text_arg(cmd, 0, texts) + maniac_text_arg(cmd, 1, texts) + maniac_text_arg(cmd, 2, texts)
      when 7
        base = Game::Maniac.chars(maniac_text_arg(cmd, 0, texts))
        at = maniac_index(maniac_arg(cmd, 1), base.size)
        base[0, at].join + maniac_text_arg(cmd, 2, texts) + base[at, base.size].join
      when 8
        base = maniac_text_arg(cmd, 0, texts)
        search = maniac_text_arg(cmd, 1, texts)
        with = maniac_text_arg(cmd, 2, texts)
        search.empty? ? base : maniac_split(base, search).join(with)
      when 9
        base = Game::Maniac.chars(maniac_text_arg(cmd, 0, texts))
        at = maniac_index(maniac_arg(cmd, 1), base.size)
        length = maniac_arg(cmd, 2)
        length > 0 ? base[at, length].join : ''
      when 10 then maniac_join(cmd, texts)
      when 12 then maniac_read_file(maniac_text_arg(cmd, 0, texts), maniac_arg(cmd, 1))
      when 13
        base = Game::Maniac.chars(maniac_text_arg(cmd, 0, texts))
        at = maniac_index(maniac_arg(cmd, 1), base.size)
        length = maniac_arg(cmd, 2)
        length > 0 ? base[0, at].join + (base[at + length, base.size] || []).join : base.join
      when 14
        base = maniac_text_arg(cmd, 0, texts)
        search = maniac_regexp(maniac_text_arg(cmd, 1, texts))
        with = maniac_text_arg(cmd, 2, texts)
        search ? maniac_regexp_replace(base, search, with, maniac_flag?(cmd, 8)) : base
      else
        Game::Maniac.warn_once("text function #{function}")
        nil
      end
    end

    # nil for an expression that is not one.
    def maniac_regexp(source)
      Regexp.new(source)
    rescue StandardError => e
      $stderr.puts "[RPG2k] Maniac Patch: regular expression #{source}: #{e.message}"
      nil
    end

    def maniac_regexp_replace(text, search, with, first)
      if first
        m = search.match(text)
        return m ? m.pre_match + maniac_regexp_expand(with, m) + m.post_match : text
      end
      text.gsub(search) { maniac_regexp_expand(with, Regexp.last_match) }
    end

    # `$1` to `$99`, `$&`, `` $` ``, `$'` and `$$` of a replacement.
    def maniac_regexp_expand(with, match)
      return with unless with.include?('$')

      parts = with.split('$', -1)
      out = +parts[0]
      i = 1
      while i < parts.size
        part = parts[i]
        digits = 0
        digits += 1 while digits < 2 && digits < part.size && part.getbyte(digits).between?(48, 57)
        digits = 1 if digits == 2 && part[0, 2].to_i >= match.size
        if digits > 0 && part[0, digits].to_i > 0
          out << match[part[0, digits].to_i].to_s << part[digits, part.size]
        elsif part.start_with?('&') then out << match[0] << part[1, part.size]
        elsif part.start_with?('`') then out << match.pre_match << part[1, part.size]
        elsif part.start_with?("'") then out << match.post_match << part[1, part.size]
        elsif part.empty? && i + 1 < parts.size
          i += 1
          out << '$' << parts[i]
        else out << '$' << part
        end
        i += 1
      end
      out
    end

    # Spaces before the text up to +width+, after it for a negative one.
    def maniac_pad(text, width)
      left = width < 0
      width = -width if left
      fill = width - Game::Maniac.chars(text).size
      return text if fill <= 0

      left ? text + ' ' * fill : ' ' * fill + text
    end

    # A place in a text of +length+: a negative one counts from the end.
    def maniac_index(at, length)
      at += length if at < 0
      Game.clamp(at, 0, length)
    end

    def maniac_split(text, by)
      text = Game::Maniac.chars(text)
      by = Game::Maniac.chars(by)
      parts = []
      from = 0
      while (at = Game::Maniac.find(text, by, from))
        parts << text[from, at - from].join
        from = at + by.size
      end
      parts << text[from, text.size].join
    end

    def maniac_join(cmd, texts)
      mode = maniac_nibble(cmd.param(0), 1)
      by = mode == 0 ? texts.take(cmd.param(4)) : maniac_string(mode, cmd.param(4), '')
      kind = maniac_nibble(cmd.param(0), 2)
      first = kind == 1 || kind == 3 ? variables[cmd.param(5)] : cmd.param(5)
      count = maniac_arg(cmd, 2)
      return '' if count <= 0

      Array.new(count) { |i| kind < 2 ? @state.strings[first + i] : variables[first + i].to_s }.join(by)
    end

    # The tables a name is looked up in, by the patch's numbers.
    MANIAC_TABLES = { 0 => :player, 1 => :skill, 2 => :item, 3 => :enemy, 4 => :enemy_group, 5 => :terrain,
                      6 => :property, 7 => :situation, 8 => :battle_anime, 9 => :chipset, 10 => :switch,
                      11 => :variable, 14 => :job }.freeze

    def maniac_name(kind, id, current)
      kind, id = 0, (party.actors[id] ? party.actors[id].id : 0) if kind == 18
      return party.roster[id].name if kind == 0 && current && party.roster[id]

      row = maniac_row(kind, id)
      row ? row[:name].to_s : ''
    end

    def maniac_row(kind, id)
      table = MANIAC_TABLES[kind]
      if table.nil?
        Game::Maniac.warn_once("a name of kind #{kind}")
        return nil
      end
      id > 0 ? party.maniac_table(table, id) : nil
    end

    def maniac_description(kind, id, current)
      kind, id = 0, (party.actors[id] ? party.actors[id].id : 0) if kind == 18
      return party.roster[id].title.to_s if kind == 0 && current && party.roster[id]
      return '' unless kind <= 2

      row = maniac_row(kind, id)
      row ? row[kind == 0 ? :title : :description].to_s : ''
    end

    # `Text/<name>.txt` of the game's folder, which a name cannot leave.
    def maniac_text_path(name)
      return nil if name.empty? || name.include?('..') || name.include?(':') || name.start_with?('/', "\\")

      name = "#{name}.txt" unless name.include?('.')
      "#{GAME_DIR}/Text/#{name}"
    end

    def maniac_read_file(name, encoding)
      path = maniac_text_path(name)
      return '' unless path && File.exist?(path)

      text = File.open(path, encoding == 1 ? 'r' : 'rb') { |f| f.read }
      encoding == 1 ? text : LCF.cp932_to_utf8(text)
    rescue StandardError => e
      $stderr.puts "[RPG2k] Maniac Patch: cannot read #{name}: #{e.message}"
      ''
    end

    def maniac_write_file(name, encoding, text)
      path = maniac_text_path(name)
      return unless path

      Dir.mkdir("#{GAME_DIR}/Text") unless File.exist?("#{GAME_DIR}/Text")
      File.open(path, 'wb') { |f| f.write(encoding == 1 ? text : LCF.utf8_to_cp932(text)) }
    rescue StandardError => e
      $stderr.puts "[RPG2k] Maniac Patch: cannot write #{name}: #{e.message}"
    end

    def maniac_text_operation(cmd, op, id, texts, nth)
      text = @state.strings[id]
      case op
      when 2
        v = maniac_flag?(cmd, 1) ? text.to_i(16) : text.to_i
        variables[cmd.param(4) + nth] = Game.var_op(0, 0, v) if cmd.param(4) > 0
      when 3 then variables[cmd.param(4) + nth] = Game::Maniac.chars(text).size if cmd.param(4) > 0
      when 4
        text = Game::Maniac.chars(text)
        at = Game::Maniac.find(text, Game::Maniac.chars(maniac_text_arg(cmd, 0, texts)),
                               maniac_index(maniac_arg(cmd, 2), text.size))
        variables[cmd.param(5)] = at || -1 if cmd.param(5) > 0
      when 5
        by = maniac_text_arg(cmd, 0, texts)
        parts = by.empty? ? Game::Maniac.chars(text) : maniac_split(text, by)
        parts.each_with_index { |part, i| @state.strings[cmd.param(5) + i] = part } if cmd.param(5) > 0
        variables[cmd.param(6)] = parts.size if cmd.param(6) > 0
      when 9, 10
        expr = maniac_text_arg(cmd, 0, texts)
        expr = Game::Message.expand(Game::Maniac.expand_strings(expr, @state), variables, maniac_names) if maniac_flag?(cmd, 2)
        text = Game::Maniac.chars(text)
        from = maniac_index(maniac_arg(cmd, 2), text.size)
        search = maniac_regexp(expr)
        m = search && search.match(text[from, text.size].join)
        variables[cmd.param(5) + nth] = m ? from + Game::Maniac.chars(m.pre_match).size : -1 if cmd.param(5) > 0
        @state.strings[cmd.param(7)] = m ? m[0] : '' if op == 10 && cmd.param(7) > 0
      when 7 then maniac_write_file(maniac_text_arg(cmd, 0, texts), maniac_arg(cmd, 1), text)
      when 8
        text = Game::Maniac.chars(text)
        at = text.index("\n") || text.size
        line = text[0, at]
        line.pop if line.last == "\r"
        @state.strings[id] = (text[at + 1, text.size] || []).join
        @state.strings[cmd.param(4)] = line.join
      else Game::Maniac.warn_once("text operation #{op}")
      end
    end
  end
end

# ---- Pictures as the patch draws them -------------------------------------------------------------------------------
module Game
  module Maniac
    MAX_PICTURE_ID = 1000

    # A picture with what only the patch gives one: a height of its own, blending, flips, an angle, cells of a sheet,
    # and an image that is not a file's (a string picture, or one whose pixels were edited).
    class LookPicture < Game::Picture
      # blend: 0 normal, 1 multiply, 2 add, 3 overlay. angle: degrees, clockwise. image: a Bitmap in place of the file's.
      attr_accessor :blend, :flip_x, :flip_y, :angle, :image, :image_key
      # sheet: [columns, rows, 0 one cell / 2 all / 3 some, cell or frames per cell, once, first, last], or nil.
      attr_accessor :sheet, :age
      # Show Picture's flags: 1 erase with the map, 2 erase after a battle, 16, 32 and 64 the screen's tint, flash and
      # shake. battle_layer: 0 not in battles. spec: the StringPicture this shows, drawn when it is first needed.
      attr_accessor :flags, :battle_layer, :spec

      FLAGS = 97

      # +pic+ as a picture of this kind (itself, if it is one).
      def self.of(pic)
        return pic if pic.is_a?(LookPicture)

        new(pic.id, name: pic.name, x: pic.x, y: pic.y, zoom: pic.zoom, opacity: pic.opacity, red: pic.red,
                    green: pic.green, blue: pic.blue, saturation: pic.saturation, fixed_to_map: pic.fixed_to_map,
                    use_transparent_color: pic.use_transparent_color)
      end

      def initialize(id, opts = {})
        super
        @blend = 0
        @angle = 0
        @flip_x = false
        @flip_y = false
        @image = nil
        @image_key = nil
        @sheet = nil
        @flags = FLAGS
        @battle_layer = 0
        @spec = nil
        @age = 0
        @high = nil
        @high_to = nil
      end

      def stays; @flags & 1 == 0 end

      # The height's percentage: the width's, until it gets its own.
      def zoom_y; @high.nil? ? zoom : Game::Picture.unfix(@high) end

      # Sets the height's percentage (nil: as the width), over the move that starts next.
      def zoom_y=(percent)
        @high = percent.nil? ? nil : Game::Picture.fix(percent)
        @high_to = nil
      end

      def move_zoom_y(percent, frames)
        from = @high.nil? ? Game::Picture.fix(zoom) : @high
        to = Game::Picture.fix(percent)
        @high = frames > 0 ? from : to
        @high_to = frames > 0 ? to : nil
      end

      def update
        unless @high_to.nil?
          @high = step(@high, @high_to) if moving?
          @high_to = nil if @frames <= 1
        end
        super
        @age += 1
        s = @sheet
        # A sheet that plays once is gone after its last cell.
        erase! if s && s[2] >= 2 && s[4] && @age >= cells * frames_per_cell
      end

      # The save's entry, with the fields EasyRPG Player gives these pictures and two of our own for a sheet's range.
      def lsd_picture
        e = super
        high = @high.nil? ? @zoom : @high
        to = @high_to || (@high.nil? && moving? ? @tzoom : high)
        e[10] = LCF.double_from_fixed(high) if high != 102_400
        e[36] = Game::Picture.unfix(to) if to != 102_400
        if @angle != 0
          e[15] = 3
          e[16] = LCF.double_from_fixed(@angle * 1024)
          e[46] = @angle
          e[52] = LCF.double_from_fixed(@angle * 1024)
        end
        save_sheet(e) unless @sheet.nil?
        e[26] = @battle_layer if @battle_layer != 0
        e[27] = @flags if @flags != FLAGS
        flip = (@flip_x ? 1 : 0) | (@flip_y ? 2 : 0)
        e[200] = flip if flip != 0
        e[201] = @blend if @blend != 0
        e[202] = 1 unless @spec.nil?
        e
      end

      # Takes back what #lsd_picture added.
      def restore(rec, spec)
        @spec = spec
        high = Game::Picture.fixed_of(rec[:height_zoom])
        to = Game::Picture.fix(rec[:finish_height_zoom])
        moves = (rec[:time_left] || 0) > 0
        unless high == @zoom && (!moves || to == Game::Picture.fix(rec[:zoom]))
          @high = high
          @high_to = to if moves
        end
        @angle = rec[:finish_effect_power] if rec[:effect] == 3
        @battle_layer = rec[:battle_layer]
        @flags = rec[:flags]
        @flip_x = rec[:flip] & 1 != 0
        @flip_y = rec[:flip] & 2 != 0
        @blend = rec[:blend]
        return if rec[:sheet_columns] * rec[:sheet_rows] <= 1

        speed = rec[:sheet_speed]
        ranged = rec[:sheet_last] > 0
        @sheet = [rec[:sheet_columns], rec[:sheet_rows], speed == 0 ? 0 : (ranged ? 3 : 2),
                  speed == 0 ? rec[:sheet_cell] + 1 : speed, rec[:sheet_once], rec[:sheet_first], rec[:sheet_last]]
        @age = rec[:sheet_age]
      end

      # The cell a sheet shows, from 0.
      def cell
        s = @sheet
        return 0 if s.nil?
        return s[3] - 1 if s[2] < 2

        first_cell + @age / frames_per_cell % cells
      end

      private

      def save_sheet(e)
        s = @sheet
        moving = s[2] >= 2
        e[19] = s[0]
        e[20] = s[1]
        e[21] = cell
        e[22] = frames_per_cell if moving
        e[23] = @age
        e[24] = true if s[4]
        return unless s[2] == 3

        e[224] = s[5]
        e[225] = s[6]
      end

      def first_cell; @sheet[2] == 3 ? @sheet[5] - 1 : 0 end

      def cells
        n = @sheet[2] == 3 ? @sheet[6] - @sheet[5] + 1 : @sheet[0] * @sheet[1]
        n < 1 ? 1 : n
      end

      def frames_per_cell; @sheet[3] < 1 ? 1 : @sheet[3] end
    end

    # One sprite for each picture. It takes the place of the map's single picture bitmap while a LookPicture shows,
    # so that blending reaches the map below and pictures still lie over each other by number.
    class PictureLayer
      BLENDS = [0, 8, 1, 9].freeze # the sprites' numbers for LookPicture#blend

      def initialize
        @viewport = nil
        @sprites = {}
        @drawn = {}
        @flipped = {}
      end

      # Draws +pics+; false when the map can draw them all itself.
      def draw(scene, pics, cam_x, cam_y, shake)
        any = false
        pics.each_value { |p| any = true if p.is_a?(LookPicture) && p.shown? }
        unless any
          dispose unless @viewport.nil?
          return false
        end
        if @viewport.nil?
          @viewport = RGSS::Viewport.new(0, 0, RGSS::Graphics.width, RGSS::Graphics.height)
          @viewport.z = 250
        end
        @viewport.visible = true
        @sprites.keys.each { |id| drop(id) unless pics[id]&.shown? }
        pics.each do |id, pic|
          next unless pic.shown?

          pic.fixed_to_map ? place(scene, id, pic, -cam_x, -cam_y) : place(scene, id, pic, -shake, 0)
        end
        true
      end

      def hide; @viewport.visible = false unless @viewport.nil? end

      def dispose
        @sprites.keys.each { |id| drop(id) }
        @viewport.dispose unless @viewport.nil?
        @viewport = nil
      end

      private

      def drop(id)
        @sprites.delete(id).dispose
        @drawn.delete(id)
        old = @flipped.delete(id)
        old[1].dispose if old
      end

      # +src+ upside down, kept until the picture shows another image. The sprites mirror sideways only, and half a
      # turn puts an image with an odd side one pixel off.
      def flipped(id, src)
        old = @flipped[id]
        return old[1] if old && old[0].equal?(src)

        bmp = RGSS::Bitmap.new(src.width, src.height)
        src.height.times { |y| bmp.blt(0, src.height - 1 - y, src, RGSS::Rect.new(0, y, src.width, 1)) }
        @flipped[id] = [src, bmp]
        old[1].dispose if old
        bmp
      end

      def place(scene, id, pic, dx, dy)
        src = scene.maniac_picture_source(pic, true)
        look = pic.is_a?(LookPicture) ? pic : nil
        high = look.nil? ? pic.zoom : look.zoom_y
        if src.nil? || pic.zoom <= 0 || high <= 0
          drop(id) if @sprites.key?(id)
          return
        end
        x, y, w, h = Maniac.cell_rect(pic, src.width, src.height)
        turn = look.nil? ? 0 : look.angle
        mirror = look.nil? ? false : look.flip_x
        if look && look.flip_y
          y = src.height - y - h
          src = flipped(id, src)
        end
        blend = look.nil? ? 0 : look.blend
        now = [src, x, y, w, h, pic.x + dx, pic.y + dy, pic.zoom, high, pic.opacity, turn % 360, mirror, blend]
        return if @drawn[id] == now

        @drawn[id] = now
        sprite = @sprites[id]
        if sprite.nil?
          sprite = @sprites[id] = RGSS::Sprite.new(@viewport)
          sprite.z = id
        end
        sprite.bitmap = src unless sprite.bitmap.equal?(src)
        sprite.src_rect = RGSS::Rect.new(x, y, w, h)
        sprite.ox = w / 2
        sprite.oy = h / 2
        sprite.x = pic.x + dx
        sprite.y = pic.y + dy
        sprite.zoom_x = RGSS.unit * pic.zoom / 100
        sprite.zoom_y = RGSS.unit * high / 100
        sprite.angle = -(turn % 360)
        sprite.mirror = mirror
        sprite.blend_type = BLENDS[blend] || 0
        sprite.opacity = pic.opacity
      end
    end

    # A string picture's text and box, as command 3007 gives them.
    class StringPicture
      attr_reader :text, :skin, :width, :height, :leading, :back, :frame, :shadow, :padding
      # The font's name ('' the game's own), its size in pixels, and the space between letters.
      attr_accessor :font, :size, :spacing, :bold, :gradient

      def initialize(text, skin, width, height, leading, back, frame, shadow, padding)
        @text = text
        @skin = skin
        @width = width
        @height = height
        @leading = leading
        @back = back
        @frame = frame
        @shadow = shadow
        @padding = padding
        @font = ''
        @size = 12
        @spacing = 0
        @bold = false
        @gradient = true
      end

      # RPG_RT's own two faces, which the engine draws with its built-in one.
      BUILT_IN = ['', 'MS Gothic', 'MS PGothic', 'MS Mincho', 'MS PMincho', "\uFF2D\uFF33 \u30B4\u30B7\u30C3\u30AF",
                  "\uFF2D\uFF33 \uFF30\u30B4\u30B7\u30C3\u30AF", "\uFF2D\uFF33 \u660E\u671D",
                  "\uFF2D\uFF33 \uFF30\u660E\u671D", 'RM2000', 'RMG2000'].freeze

      def built_in?; @size == 12 && !@bold && BUILT_IN.include?(@font) end

      # The font file of the game's Font folder, else the engine's outline font, or nil without one.
      def font_path
        unless @font.empty? || @font.include?('..') || @font.include?(':') || @font.start_with?('/', "\\")
          ['', '.ttf', '.otf', '.ttc'].each do |ext|
            path = "#{GAME_DIR}/Font/#{@font}#{ext}"
            return path if File.file?(path)
          end
        end
        RGSS.default_font_path
      end

      # The RGSS::Font to draw with, or nil for the built-in one.
      def face
        return nil if built_in?

        font = RGSS::Font.new(@font, @size)
        font.bold = @bold
        font.outline = false
        font
      end

      # EasyRPG Player's SaveEasyRpgWindow, by its field numbers. Not frozen: LCF resolves a schema in place.
      TEXT = {
        1 => { name: :text, type: :string }, 4 => { name: :font, type: :string },
        5 => { name: :size, type: :int, default: 12 }, 6 => { name: :spacing, type: :int, default: 0 },
        7 => { name: :leading, type: :int, default: 4 }, 8 => { name: :flags, type: :uint8, default: 3 }
      }
      WINDOW = {
        1 => { name: :texts, type: :Array2D, elements: TEXT }, 2 => { name: :width, type: :int, default: 0 },
        3 => { name: :height, type: :int, default: 0 }, 4 => { name: :skin, type: :string },
        5 => { name: :back, type: :int, default: 0 }, 6 => { name: :flags, type: :uint8, default: 3 }
      }
      DATA = { type: :Array1D, elements: { 100 => { name: :windows, type: :Array2D, elements: WINDOW } } }
      # #back's numbers (0 none, 1 stretched, 2 tiled) in a save: 0 stretched, 1 tiled, 2 none.
      SAVED_BACKS = [2, 0, 1].freeze

      def to_save
        line = LCF::Array1D.blank_record(TEXT)
        line[1] = @text
        line[4] = @font unless @font.empty?
        line[5] = @size
        line[6] = @spacing
        line[7] = @leading
        line[8] = (@gradient ? 1 : 0) | (@shadow ? 2 : 0) | (@bold ? 4 : 0)
        texts = LCF::Array2D.blank_table(TEXT)
        texts[1] = line
        rec = LCF::Array1D.blank_record(WINDOW)
        rec[1] = texts
        rec[2] = @width
        rec[3] = @height
        rec[4] = @skin unless @skin.empty?
        rec[5] = SAVED_BACKS[@back] || 2
        rec[6] = (@frame ? 1 : 0) | (@padding ? 2 : 0)
        rec
      end

      def self.from_save(rec)
        line = rec[:texts] ? rec[:texts][1] : nil
        return nil if line.nil?

        spec = new(line[:text] || '', rec[:skin] || '', rec[:width], rec[:height], line[:leading],
                   SAVED_BACKS.index(rec[:back]) || 0, rec[:flags] & 1 != 0, line[:flags] & 2 != 0, rec[:flags] & 2 != 0)
        spec.font = line[:font] || ''
        spec.size = line[:size]
        spec.spacing = line[:spacing]
        spec.gradient = line[:flags] & 1 != 0
        spec.bold = line[:flags] & 4 != 0
        spec
      end
    end

    # What the patch adds to one battle: common events that a battle's own steps call (Control Battle), those that run
    # at its start or beside it, and the changes to its menus.
    class BattleEvents
      GAUGE = 0  # a gauge about to rise: the gauge, by how much
      NUMBER = 1 # a number to show: x, y, kind (0 damage, 1 healing, 2 a miss), number
      TARGET = 2 # an action and its target chosen: the action's type and number, the target's kind and place
      STATE = 3  # a state begun: its number
      STAT = 4   # another value changed: x, y, which (3 MP, 4 attack, 5 defence, 6 spirit, 7 agility), by how much

      # The triggers of common events that only the patch has.
      AT_START = 6
      BESIDE = 7

      # One event list and what it waits for.
      class Runner
        attr_reader :it, :id, :switch
        attr_accessor :timer, :window

        def initialize(it, id = 0, switch = nil)
          @it = it
          @id = id
          @switch = switch
          @timer = nil
          @window = nil
        end
      end

      attr_reader :party_mask, :runners

      def initialize(scene, fight, state, resolver, map)
        @scene = scene
        @fight = fight
        @state = state
        @resolver = resolver
        @map = map
        @hooks = {}
        @firing = false
        @no_rows = false
        @party_mask = nil
        @hook = new_runner
        @runners = [@hook]
      end

      def dispose
        @runners.each { |r| r.window&.dispose }
      end

      # Runs the events of the battle's start and lists those that run beside it.
      def start(db)
        found = []
        table = db[:common_event]
        return if table.nil?

        table.each_int(Game::CommonEvent::START_TERM_CHUNK) do |id, trigger|
          found << [id, trigger] if trigger == AT_START || trigger == BESIDE
        end
        found.each do |id, trigger|
          row = table.peek(id)
          runner = new_runner(id, row[:need_flag] ? row[:switch_id] : nil)
          @runners << runner if trigger == BESIDE
          next unless trigger == AT_START && on?(runner)

          # These may not wait: a wait ends them.
          run(runner)
          @scene.maniac_requests(runner.it)
        end
      end

      # Starts again each finished event beside the battle.
      def restart
        @runners.each { |r| run(r) if r.id > 0 && !r.it.running? && on?(r) }
      end

      # Whether an event the battle itself called still runs, which holds everything else.
      def hold?; @hook.it.running? end

      def rows?; !@no_rows end

      # Change Battle Commands EX.
      def commands(no_rows, mask)
        @no_rows = no_rows
        @party_mask = mask
      end

      # Control Battle: common event +id+ (0 none) for +kind+, its facts in the variables from +first+.
      def hook(kind, id, first)
        id > 0 && first > 0 ? @hooks[kind] = [id, first] : @hooks.delete(kind)
      end

      def hook?(kind); @hooks.key?(kind) end

      # The frame's rise of +b+'s gauge, which the event may change.
      def gauge_rise(b, by)
        first = fire(GAUGE, b, [b.gauge, by])
        first.nil? ? by : @state.variables[first + 3]
      end

      # The turn +asked+ of Game::Battle#describe_turn, with the target the event left.
      def target(b, asked)
        type, id = action_of(asked)
        first = fire(TARGET, b, [type, id, asked[5], asked[6]])
        return asked if first.nil?

        asked[0, 5] + [@state.variables[first + 4], @state.variables[first + 5]]
      end

      def state_begun(b, id); fire(STATE, b, [id]) end

      def stat_changed(b, which, by)
        return if by == 0 || !hook?(STAT)

        fire(STAT, b, place(b) + [which, by])
      end

      def number(b, kind, n)
        fire(NUMBER, b, place(b) + [kind, n]) if hook?(NUMBER)
      end

      def place(b); @scene.maniac_place(b) end

      private

      def new_runner(id = 0, switch = nil)
        it = Game::Interpreter.new(@state)
        it.resolver = @resolver
        it.map_info = @map
        it.battle = @fight
        it.battle_screen = @scene
        Runner.new(it, id, switch)
      end

      def on?(runner); runner.switch.nil? || @state.switches[runner.switch] end

      def run(runner, commands = @resolver.common_event_commands(runner.id))
        return if commands.nil?

        runner.it.reset_frame_steps
        runner.it.start(commands)
        runner.it.update
      end

      # Runs +kind+'s event at once. Its first variable, or nil when none ran to its end: the battle then goes on with
      # its own values. An event's own doing calls no other.
      def fire(kind, b, facts)
        id, first = @hooks[kind]
        return nil if id.nil? || @firing || hold?

        commands = @resolver.common_event_commands(id)
        if commands.nil?
          Game::Maniac.warn_once("a battle's common event #{id}, which is missing,")
          return nil
        end
        side, index = @fight.side_and_index(b)
        [side, index, *facts].each_with_index { |v, i| @state.variables[first + i] = v }
        @firing = true
        run(@hook, commands)
        @firing = false
        hold? ? nil : first
      end

      # [type, number]: 1 attack, 2 skill, 3 item, 4 defend, 5 observe, 6 charge, 7 self-destruct, 8 escape,
      # 9 transform, 10 nothing.
      BASIC_TYPES = [1, 1, 4, 5, 6, 7, 8, 10].freeze

      def action_of(asked)
        case asked[0]
        when Game::EnemyAction::KIND_BASIC then [BASIC_TYPES[asked[1]] || 0, 0]
        when Game::EnemyAction::KIND_SKILL then [2, asked[2]]
        when Game::Battle::HOOK_ITEM then [3, asked[4]]
        when Game::Battle::HOOK_NO_ACTION then [10, 0]
        else [9, asked[3]]
        end
      end
    end

    # The fields of a saved picture beyond a stock one's, if the patch wrote them.
    LOOK_FIELDS = [10, 15, 19, 26, 27, 36].freeze

    class << self
      # Whether the patch's own sprites show the pictures, so the map must not.
      def draw_pictures(scene, pics, cam_x, cam_y, shake)
        return false if !active? || pics.empty? && @layer.nil?

        (@layer ||= PictureLayer.new).draw(scene, pics, cam_x, cam_y, shake)
      end

      # During a battle only the pictures with a layer there show.
      def draw_battle_pictures(scene, pics, cam_x, cam_y, shake)
        return unless active? && !(pics.empty? && @layer.nil?)

        shown = pics.select { |_, p| p.is_a?(LookPicture) && p.battle_layer > 0 }
        (@layer ||= PictureLayer.new).draw(scene, shown, cam_x, cam_y, shake)
      end

      # The save's chunk 200: the text pictures, or nil without any.
      def save_data(pics)
        windows = nil
        pics.each do |id, pic|
          next unless pic.is_a?(LookPicture) && pic.shown? && pic.spec

          windows ||= LCF::Array2D.blank_table(StringPicture::WINDOW)
          windows[id] = pic.spec.to_save
        end
        return nil if windows.nil?

        data = LCF::Array1D.blank_record(StringPicture::DATA[:elements])
        data[100] = windows
        data.to_lcf.bytes
      end

      # The text pictures of a save's chunk 200 by number, or {}.
      def saved_specs(bytes)
        specs = {}
        return specs if bytes.nil? || bytes.empty?

        windows = LCF::Array1D.new(LCF.pack_int8(bytes), StringPicture::DATA)[:windows]
        windows&.each do |id, rec|
          spec = rec && StringPicture.from_save(rec)
          specs[id] = spec if spec
        end
        specs
      rescue StandardError => e
        $stderr.puts "[RPG2k] Maniac Patch: the save's text pictures are unreadable: #{e.message}"
        {}
      end

      # Shows a saved picture that only the patch has; false for any other. +opts+ is Picture's.
      def restore_picture(state, id, opts, rec, specs)
        own = rec.key?(200) || rec.key?(201) || rec.key?(202)
        return false unless own || id > Game::State::MAX_PICTURE_ID || active? && LOOK_FIELDS.any? { |f| rec.key?(f) }

        state.start_maniac unless active?
        pic = LookPicture.new(id, opts)
        pic.restore(rec, specs[id])
        state.pictures[id] = pic
        true
      end

      # What the patch adds to the battle that runs, or nil.
      attr_reader :battle

      def open_battle(scene, fight, state, resolver, map)
        return nil unless active?

        @battle = BattleEvents.new(scene, fight, state, resolver, map)
      end

      def close_battle(state)
        return if @battle.nil?

        @battle.dispose
        @battle = nil
        state.pictures.each { |id, p| state.erase_picture(id) if p.is_a?(LookPicture) && p.flags & 2 != 0 }
      end

      def hide_pictures; @layer&.hide end

      def dispose_pictures
        @layer&.dispose
        @layer = nil
      end

      # Pictures that a change of map leaves.
      def lasting_pictures(pics)
        active? ? pics.select { |_, p| p.is_a?(LookPicture) && p.stays } : {}
      end

      # The part of a +w+ by +h+ image that a picture shows: x, y, width, height.
      def cell_rect(pic, w, h)
        sheet = pic.is_a?(LookPicture) ? pic.sheet : nil
        return [0, 0, w, h] if sheet.nil?

        columns, rows = sheet
        cw = w / columns
        ch = h / rows
        n = pic.cell % (columns * rows)
        [n % columns * cw, n / columns * ch, cw, ch]
      end

      # A text picture's image, drawn at its first use: when it is shown, or after a save is loaded. nil for others.
      def text_image(scene, pic)
        return nil unless pic.is_a?(LookPicture) && pic.spec
        return pic.image if pic.image

        spec = pic.spec
        skin = scene.maniac_skin(spec.skin)
        pic.image = draw_string_picture(scene, spec, skin)
        pic.image_key = scene.maniac_new_image_key
        skin&.dispose unless spec.skin.empty?
        pic.image
      end

      # Draws a StringPicture: its box from the System image +skin+, then its lines.
      def draw_string_picture(scene, spec, skin)
        old = RGSS::Font.default_path
        face = spec.face
        RGSS::Font.default_path = spec.font_path unless face.nil?
        font = RGSS::Bitmap.new(1, 1)
        font.font = face unless face.nil?
        lines = spec.text.split("\n", -1).map { |line| scene.maniac_message_runs(line) }
        lines = lines.map { |runs| spaced(runs) } if spec.spacing > 0
        widths = lines.map { |runs| runs.reduce(0) { |sum, run| sum + font.text_size(run[0]).width + spec.spacing } }
        pad = spec.padding ? 8 : 0
        leading = spec.size + spec.leading
        w = spec.width > 0 ? spec.width : (widths.max || 0) + pad * 2
        h = spec.height > 0 ? spec.height : lines.size * leading + pad * 2
        bmp = RGSS::Bitmap.new(w < 1 ? 1 : w, h < 1 ? 1 : h)
        draw_box(bmp, spec, skin) unless skin.nil?
        bmp.font = face unless face.nil?
        lines.each_with_index do |runs, i|
          x = pad
          runs.each do |text, color|
            draw_run(scene, bmp, [x, pad + i * leading, w - x, leading], text, color, spec, skin)
            x += font.text_size(text).width + spec.spacing
          end
        end
        font.dispose
        bmp
      ensure
        RGSS::Font.default_path = old
      end

      private

      # One run for each letter.
      def spaced(runs)
        out = []
        runs.each { |text, color| chars(text).each { |c| out << [c, color] } }
        out
      end

      def draw_run(scene, bmp, at, text, color, spec, skin)
        x, y, w, h = at
        if skin.nil? || !Game::MessagePalette.valid?(color)
          scene.maniac_draw_text(bmp, x, y, w, h, text, skin, color)
          return
        end
        cell = Game::MessagePalette::CELL
        if spec.shadow
          off = Game::MessagePalette::SHADOW_OFFSET
          sx, sy = Game::MessagePalette.shadow_origin
          bmp.blend_text(x + off, y + off, w, h, text, skin, sx, sy, cell, cell, 0)
        end
        sx, sy = Game::MessagePalette.cell_origin(color)
        # Without the gradient, the colour in the middle of the swatch.
        spec.gradient ? bmp.blend_text(x, y, w, h, text, skin, sx, sy, cell, cell, 0) :
                        bmp.blend_text(x, y, w, h, text, skin, sx, sy + cell / 2, cell, 1, 0)
      end

      def draw_box(bmp, spec, skin)
        w = bmp.width
        h = bmp.height
        if spec.back == 1
          bmp.stretch_blt(bmp.rect, skin, RGSS::Rect.new(0, 0, 32, 32))
        elsif spec.back == 2
          (0..(h - 1) / 32).each { |r| (0..(w - 1) / 32).each { |c| bmp.blt(c * 32, r * 32, skin, RGSS::Rect.new(0, 0, 32, 32)) } }
        end
        return unless spec.frame && w >= 16 && h >= 16

        part = ->(x, y, dw, dh, sx, sy, sw, sh) do
          bmp.stretch_blt(RGSS::Rect.new(x, y, dw, dh), skin, RGSS::Rect.new(sx, sy, sw, sh)) if dw > 0 && dh > 0
        end
        part.call(8, 0, w - 16, 8, 40, 0, 16, 8)
        part.call(8, h - 8, w - 16, 8, 40, 24, 16, 8)
        part.call(0, 8, 8, h - 16, 32, 8, 8, 16)
        part.call(w - 8, 8, 8, h - 16, 56, 8, 8, 16)
        part.call(0, 0, 8, 8, 32, 0, 8, 8)
        part.call(w - 8, 0, 8, 8, 56, 0, 8, 8)
        part.call(0, h - 8, 8, 8, 32, 24, 8, 8)
        part.call(w - 8, h - 8, 8, 8, 56, 24, 8, 8)
      end
    end
  end

  class Interpreter
    # Where the middle of a picture lies from its origin, in halves of its size: centre, top left, bottom left, top
    # right, bottom right, top, bottom, left, right.
    MANIAC_ORIGINS = [[0, 0], [1, 1], [1, -1], [-1, 1], [-1, -1], [0, 1], [0, -1], [1, 0], [-1, 0]].freeze

    # Show Picture with the patch's extras; +changes+ holds the plain parameters and +name+ the file.
    def maniac_show_look(cmd, changes, name)
      sheet = maniac_sheet(cmd)
      bits = cmd.param(14)
      id = changes[0]
      high = maniac_zoom_y(cmd, 20, 31)
      value = ->(i) { changes.key?(i) ? changes[i] : cmd.param(i) }
      pic = Game::Maniac::LookPicture.new(id, name: name, x: changes[2], y: changes[3], zoom: changes[5],
                                              opacity: trans_to_opacity(changes[6]),
                                              use_transparent_color: param_on?(cmd, 7), fixed_to_map: changes[4] > 0,
                                              red: value.call(8), green: value.call(9), blue: value.call(10),
                                              saturation: value.call(11))
      pic.sheet = sheet
      pic.zoom_y = high
      maniac_look(pic, bits)
      pic.angle = maniac_angle(cmd, 13, 15, 16) if cmd.param(12) == 3
      pic.flags = cmd.param(29) if cmd.param_count >= 30
      pic.battle_layer = cmd.param(28)
      maniac_put_picture(cmd, pic, changes[5])
    end

    # Moves +pic+ from the origin the command names to its middle, and shows it.
    def maniac_put_picture(cmd, pic, zoom, origin = cmd.param(1) >> 8, zoomed = cmd.param(4) & 256 != 0)
      return if pic.id < 1 || pic.id > Game::Maniac::MAX_PICTURE_ID || block_pending_picture_command

      dx, dy = maniac_origin(pic, origin, zoomed, zoom, pic.zoom_y)
      pic.move_to(pic.x + dx, pic.y + dy, pic.zoom, pic.opacity, pic.red, pic.green, pic.blue, pic.saturation, 0)
      @state.pictures[pic.id] = pic
      nil
    end

    # From an origin (0 centre .. 8 right) to the middle of the picture. Unless +zoomed+, by its size unzoomed.
    def maniac_origin(pic, origin, zoomed, zoom, high)
      side = MANIAC_ORIGINS[origin]
      return [0, 0] if side.nil? || origin == 0

      w, h = maniac_picture_size(pic)
      if zoomed
        w = w * zoom / 100
        h = h * high / 100
      end
      [side[0] * w / 2, side[1] * h / 2]
    end

    # Width and height of what a picture shows, unzoomed.
    def maniac_picture_size(pic)
      info = map_info
      src = info.respond_to?(:maniac_picture_source) ? info.maniac_picture_source(pic, false) : nil
      src.nil? ? [0, 0] : Game::Maniac.cell_rect(pic, src.width, src.height)[2, 2]
    end

    def maniac_look(pic, bits)
      pic.blend = (bits >> 8) & 3
      pic.flip_x = bits & 0x1000 != 0
      pic.flip_y = bits & 0x2000 != 0
    end

    def maniac_angle(cmd, power, divisor, modes)
      by = maniac_param(cmd, divisor, modes, 1)
      maniac_param(cmd, power, modes) / (by == 0 ? 1 : by)
    end

    # A separate height's percentage, or nil.
    def maniac_zoom_y(cmd, modes, i)
      m = cmd.param(modes)
      m & 16 == 0 ? nil : maniac_value((m >> 5) & 15, cmd.param(i))
    end

    def maniac_sheet(cmd)
      columns = cmd.param(22)
      return nil if columns < 1

      rows = cmd.param(23)
      kind = cmd.param(24)
      n = cmd.param(25)
      n = variables[n] if kind == 1
      [columns, rows < 1 ? 1 : rows, kind, n < 1 ? 1 : n, cmd.param(26) == 1,
       maniac_param(cmd, 32, 17, 6), maniac_param(cmd, 33, 17, 7)]
    end

    # Whether Show Picture asks for more than the engine's own pictures have.
    def maniac_looks?(cmd, changes)
      cmd.param(22) > 0 || cmd.param(14) & 0x3300 != 0 || cmd.param(12) == 3 || cmd.param(20) & 16 != 0 ||
        cmd.param(1) >> 8 != 0 || changes[0] > Game::State::MAX_PICTURE_ID ||
        cmd.param(28) != 0 || cmd.param_count >= 30 && cmd.param(29) & 3 != 1
    end

    # Move Picture's extras, on picture +id+ about to move for +frames+ frames.
    def maniac_move_look(cmd, id, frames)
      pic = @state.pictures[id]
      return unless pic&.shown?

      flags = cmd.param(15)
      bits = cmd.param(16)
      high = maniac_zoom_y(cmd, 20, 18)
      unless pic.is_a?(Game::Maniac::LookPicture)
        return if bits & 0x3300 == 0 && cmd.param(12) != 3 && high.nil?

        pic = @state.pictures[id] = Game::Maniac::LookPicture.of(pic)
      end
      maniac_look(pic, (flags & 16 == 0 ? bits & 0x300 : pic.blend << 8) |
                       (flags & 32 == 0 ? bits & 0x3000 : (pic.flip_x ? 0x1000 : 0) | (pic.flip_y ? 0x2000 : 0)))
      if flags & 8 == 0
        turn = cmd.param(12) == 3 ? maniac_angle(cmd, 13, 7, 4) : 0
        pic.angle = flags & 2 == 0 ? turn : pic.angle + turn
      end
      pic.move_zoom_y(flags & 2 == 0 ? high : pic.zoom_y + high, frames) unless high.nil?
    end

    # ---- The patch's own picture commands ---------------------------------------------------------------------------

    def maniac_string_picture(cmd)
      modes = cmd.param(0)
      box = cmd.param(13)
      parts = maniac_text_parts(cmd)
      size = maniac_nibble(modes, 4)
      leading = (cmd.param(14) >> 16) & 255
      spec = Game::Maniac::StringPicture.new(parts[0], parts[1], maniac_value(size, cmd.param(18)),
                                             maniac_value(size, cmd.param(19)), leading, (box >> 8) & 15,
                                             box & 0x1000 == 0, box & 0x4000 == 0, box & 0x10000 == 0)
      spec.font = parts[2]
      points = cmd.param_count > 20 ? maniac_value(maniac_nibble(modes, 5), cmd.param(20)) : 12
      spec.size = points < 1 ? 12 : Game.clamp(points, 1, 255)
      spec.spacing = (cmd.param(14) >> 8) & 255
      spec.gradient = box & 0x2000 == 0
      spec.bold = box & 0x8000 != 0
      info = map_info
      return unless info.respond_to?(:maniac_picture_source)

      place = maniac_nibble(modes, 1)
      zoom = maniac_value(maniac_nibble(modes, 2), cmd.param(4))
      pic = Game::Maniac::LookPicture.new(maniac_param(cmd, 1, 0), x: maniac_value(place, cmd.param(2)),
                                                                   y: maniac_value(place, cmd.param(3)), zoom: zoom,
                                                                   opacity: trans_to_opacity(maniac_param(cmd, 5, 0, 3)),
                                                                   red: cmd.param(6), green: cmd.param(7),
                                                                   blue: cmd.param(8), saturation: cmd.param(9),
                                                                   fixed_to_map: box & 255 != 0)
      pic.spec = spec
      info.maniac_picture_source(pic, false) # draws it, with the variables as they are now
      pic.zoom_y = maniac_value((modes >> 29) & 7, cmd.param(23)) if modes & (1 << 28) != 0
      look = cmd.param(12)
      maniac_look(pic, (look & 3) << 8 | (look & 16) << 8 | (look & 32) << 8)
      pic.angle = cmd.param(11) / (cmd.param(21) == 0 ? 1 : cmd.param(21)) if cmd.param(10) == 3
      pic.flags = cmd.param(17)
      pic.battle_layer = cmd.param(16)
      maniac_put_picture(cmd, pic, zoom, maniac_nibble(modes, 6), false)
    end

    # The command string's three fields: text, window skin, font. Each starts with 1 (as written), 2 (a text variable)
    # or 3 (one that a variable names).
    def maniac_text_parts(cmd)
      parts = []
      Game::Maniac.chars(cmd.string).each do |c|
        if c == "\x01" || c == "\x02" || c == "\x03" then parts << [c, '']
        elsif !parts.empty? then parts.last[1] += c
        end
      end
      Array.new(3) do |i|
        kind, text = parts[i]
        next text || '' if kind.nil? || kind == "\x01"

        id = i == 0 ? cmd.param(22) : maniac_base32(text)
        @state.strings[kind == "\x02" ? id : variables[id]].to_s
      end
    end

    def maniac_base32(text)
      n = 0
      text.each_byte { |b| n = n * 32 + (b & 31) }
      n
    end

    def maniac_picture_info(cmd)
      modes = cmd.param(0)
      pic = @state.pictures[maniac_param(cmd, 3, 0)]
      pic = nil unless pic&.shown?
      return maniac_read_pixels(cmd, pic) if cmd.param(1) == 3

      values = [0, 0, 0, 0]
      unless pic.nil?
        w, h = maniac_picture_size(pic)
        x = pic.x
        y = pic.y
        case cmd.param(1)
        when 1 then w, h = w * pic.zoom / 100, h * maniac_height(pic) / 100
        when 2
          if pic.moving?
            x = pic.finish_x.to_i
            y = pic.finish_y.to_i
            w = w * pic.finish_zoom.to_i / 100
            h = h * pic.finish_zoom.to_i / 100
          else
            w, h = w * pic.zoom / 100, h * maniac_height(pic) / 100
          end
        end
        values = case cmd.param(2)
                 when 0 then [x, y, w, h]
                 when 1 then [x - w / 2, y - h / 2, w, h]
                 else [x - w / 2, y - h / 2, x - w / 2 + w, y - h / 2 + h]
                 end
      end
      values.each_with_index { |v, i| variables[cmd.param(4 + i)] = v if cmd.param(4 + i) > 0 }
      Game::Maniac.warn_once("picture information modes #{modes}") if modes > 15
    end

    def maniac_height(pic); pic.is_a?(Game::Maniac::LookPicture) ? pic.zoom_y : pic.zoom end

    # Pixels as 0xAARRGGBB into variables, row by row.
    def maniac_read_pixels(cmd, pic)
      x = maniac_param(cmd, 4, 0, 1)
      y = maniac_param(cmd, 5, 0, 2)
      w = maniac_param(cmd, 6, 0, 3)
      h = maniac_param(cmd, 7, 0, 4)
      first = maniac_param(cmd, 8, 0, 5)
      info = map_info
      return if first < 1 || w < 1 || h < 1 || w * h > 1_000_000 || !info.respond_to?(:maniac_picture_source)

      src = pic.nil? ? nil : info.maniac_picture_source(pic, cmd.param(2) & 1 != 0)
      left, top, cw, ch = src.nil? ? [0, 0, 0, 0] : Game::Maniac.cell_rect(pic, src.width, src.height)
      h.times do |r|
        w.times do |c|
          v = 0
          if x + c >= 0 && x + c < cw && y + r >= 0 && y + r < ch
            p = src.get_pixel(left + x + c, top + y + r)
            a = cmd.param(2) & 2 != 0 ? 255 : p.alpha.to_i
            v = (a >= 128 ? a - 256 : a) * 0x1000000 + p.red.to_i * 0x10000 + p.green.to_i * 256 + p.blue.to_i
          end
          variables[first + r * w + c] = v
        end
      end
    end

    # Edit Picture: variables' pixels into a picture, whose image is its own from then on.
    def maniac_edit_picture(cmd)
      id = maniac_param(cmd, 1, 0)
      pic = @state.pictures[id]
      info = map_info
      return unless pic&.shown? && info.respond_to?(:maniac_picture_source)

      src = info.maniac_picture_source(pic, false)
      return if src.nil?

      pic = @state.pictures[id] = Game::Maniac::LookPicture.of(pic)
      copy = RGSS::Bitmap.new(src.width, src.height)
      copy.blt(0, 0, src, src.rect)
      x, y, w, h = Array.new(4) { |i| maniac_param(cmd, 2 + i, 0, 1 + i) }
      first = maniac_param(cmd, 6, 0, 5)
      left, top, cw, ch = Game::Maniac.cell_rect(pic, src.width, src.height)
      h.times do |r|
        next if y + r < 0 || y + r >= ch

        w.times do |c|
          next if x + c < 0 || x + c >= cw

          v = variables[first + r * w + c]
          a = cmd.param(7) & 1 != 0 ? 255 : (v >> 24) & 255
          next if a == 0 && cmd.param(7) & 2 != 0

          copy.set_pixel(left + x + c, top + y + r, RGSS::Color.new((v >> 16) & 255, (v >> 8) & 255, v & 255, a))
        end
      end
      pic.image = copy
      pic.image_key = info.maniac_new_image_key
    end

    # Write Picture: a picture's cell, or the screen, into a PNG file of the game's folder.
    def maniac_write_picture(cmd)
      mode = maniac_nibble(cmd.param(0), 1)
      name = mode == 0 ? cmd.string : maniac_string(mode, cmd.param(3), '')
      name = name.tr("\\", '/')
      return if name.empty? || name.include?('..') || name.include?(':') || name.start_with?('/')

      image = cmd.param(1) == 0 ? RGSS._snap : maniac_picture_copy(cmd)
      return if image.nil?

      bytes = RGSS.bitmap_image(image, false)
      image.dispose
      return Game::Maniac.warn_once('writing a picture in this build') if bytes.nil?

      name = "#{name}.png" unless name.downcase.end_with?('.png')
      parts = name.split('/')
      (1...parts.size).each do |n|
        folder = "#{GAME_DIR}/#{parts[0, n].join('/')}"
        Dir.mkdir(folder) unless File.exist?(folder)
      end
      File.open("#{GAME_DIR}/#{name}", 'wb') { |f| f.write(bytes) }
      info = map_info
      info.maniac_forget_images if info.respond_to?(:maniac_forget_images)
    rescue StandardError => e
      $stderr.puts "[RPG2k] Maniac Patch: cannot write #{name}: #{e.message}"
    end

    # What Write Picture takes of a picture: with its tone or not, and with its background colour or without. nil without
    # a picture.
    def maniac_picture_copy(cmd)
      pic = @state.pictures[maniac_param(cmd, 2, 0)]
      info = map_info
      return unless pic&.shown? && info.respond_to?(:maniac_picture_source)

      src = info.maniac_picture_source(pic, cmd.param(4) & 1 != 0, cmd.param(4) & 2 != 0)
      return if src.nil?

      x, y, w, h = Game::Maniac.cell_rect(pic, src.width, src.height)
      copy = RGSS::Bitmap.new(w, h)
      copy.blt(0, 0, src, RGSS::Rect.new(x, y, w, h))
      copy
    end

    # Change Picture Id: moves, swaps or slides a run of pictures.
    def maniac_renumber_pictures(cmd)
      from = maniac_param(cmd, 2, 1)
      n = maniac_param(cmd, 3, 1, 1)
      to = maniac_param(cmd, 4, 1, 2)
      to += from if cmd.param(0) == 2
      pics = @state.pictures
      moved = Array.new(n < 0 ? 0 : n) { |i| pics.delete(from + i) }
      if cmd.param(0) == 1
        back = moved.each_index.map { |i| pics.delete(to + i) }
        back.each_with_index { |pic, i| maniac_renumber(pics, pic, from + i) }
      end
      moved.each_with_index { |pic, i| maniac_renumber(pics, pic, to + i) }
    end

    def maniac_renumber(pics, pic, id)
      pics.delete(id)
      return if pic.nil? || !pic.shown? || id < 1 || id > Game::Maniac::MAX_PICTURE_ID

      pic.id = id
      pics[id] = pic
    end

    # ---- Battles ----------------------------------------------------------------------------------------------------

    def maniac_gauge(battler); battler.nil? ? 0 : battler.gauge end

    def maniac_battle_command(cmd)
      return if @battle.nil?

      own = Game::Maniac.battle
      case cmd.code
      when 3009 then own&.hook(cmd.param(0), maniac_value(cmd.param(1), cmd.param(2)), cmd.param(3))
      when 3010 then maniac_change_gauge(cmd)
      when 3011 then own&.commands(cmd.param(0) == 1, cmd.param(1))
      else maniac_battle_info(cmd)
      end
    end

    # The battlers that a battle command names: an actor, a member, the party, a monster or the troop.
    def maniac_battlers(kind, id)
      case kind
      when 0 then [@battle.ally_by_actor_id(id)].compact
      when 1 then id < 0 ? [] : [@battle.party_fighters[id]].compact
      when 2 then @battle.party_fighters
      when 3 then [@battle.enemy(id)].compact
      else @battle.enemies
      end
    end

    def maniac_change_gauge(cmd)
      full = Game::Battle::GAUGE_MAX
      by = maniac_value(cmd.param(5), cmd.param(6))
      by = by * (full / 100) if cmd.param(4) == 1
      maniac_battlers(cmd.param(0), maniac_value(cmd.param(1), cmd.param(2))).each do |b|
        now = case cmd.param(3)
              when 0 then by
              when 1 then b.gauge + by
              else b.gauge - by
              end
        b.gauge = Game.clamp(now, 0, full)
      end
    end

    def maniac_battle_info(cmd)
      kind = cmd.param(0)
      first = cmd.param(4)
      return if first < 1

      battlers = maniac_battlers(kind, maniac_value(cmd.param(2), cmd.param(3)))
      if kind == 2 || kind == 4
        side = battlers
        battlers = battlers.reject { |b| cmd.param(1) == 0 ? false : b.dead? || cmd.param(1) == 2 && !maniac_can_act?(b) }
        maniac_store(first, [battlers.size] + battlers.map { |b| side.index { |other| other.equal?(b) } })
      elsif !battlers.empty?
        maniac_store(first, maniac_battler_info(battlers.first, cmd.param(1)))
      end
    end

    def maniac_can_act?(b); !b.out_of_play? && !@battle.do_nothing_restricted?(b) end

    def maniac_battler_info(b, what)
      case what
      when 0 then [b.atk_mod || 0, b.def_mod || 0, b.spi_mod || 0, b.agi_mod || 0]
      when 1
        # For each state the turns it has been held, from 1; 0 without it.
        n = @battle.state_count
        [n] + Array.new(n) { |i| b.state?(i + 1) ? ((b.state_turns || {})[i + 1] || 0) + 1 : 0 }
      when 2
        n = @battle.attribute_count
        now = b.attr_ranks || []
        base = b.attr_base_ranks || []
        [n] + Array.new(n) { |i| now[i + 1] && base[i + 1] ? now[i + 1] - base[i + 1] + 1 : 1 }
      else
        x, y = Game::Maniac.battle.nil? ? [0, 0] : Game::Maniac.battle.place(b)
        [x, y, maniac_can_act?(b) ? 1 : 0, b.defending ? 1 : 0, b.charged ? 1 : 0, b.hidden ? 0 : 1]
      end
    end

    # ---- The camera by pixels ---------------------------------------------------------------------------------------

    def maniac_pan(cmd)
      kind = cmd.param(0)
      return cmd if kind < 4 || kind > 7

      info = map_info
      x = maniac_param(cmd, 2, 1)
      y = maniac_param(cmd, 3, 1, 1)
      time = maniac_param(cmd, 5, 1, 2)
      screen = @state.screen
      if kind >= 6 && cmd.param(4) & 4 == 0 && info.respond_to?(:camera_position)
        # A place on the map: what is left to go from where the view is now.
        cam_x, cam_y = info.camera_position
        cam_x += screen.shake_offset
        if cmd.param(4) & 2 != 0
          x -= RGSS::Graphics.width / 2
          y -= RGSS::Graphics.height / 2
        end
        x -= cam_x
        y -= cam_y
      end
      screen.pan_pixels(x, y, time, kind.odd?)
      return nil unless cmd.param(4) & 1 != 0 && screen.panning?

      @wait_kind = :screen
      @waiting = true
      nil
    end
  end
end

# ---- The map's tiles and the save that all games share ----------------------------------------------------------------
module Game
  class Map
    # The Maniac Patch's Rewrite Map: tile +index+ of the editor's palette, until the map is left. Unless +fixed+, the
    # edges of a terrain tile and of those around it are chosen anew.
    def maniac_put_tile(layer, x, y, index, fixed)
      return unless in_bounds?(x, y)

      if layer != 0
        index = 0 if index < 0 || index >= 144
        set_upper(x, y, 10_000 + index)
        return
      end
      index = Game.clamp(index, 0, 161)
      set_lower(x, y, Maniac.lower_tile(index))
      return if fixed || (index >= 3 && index < 6) || index >= 18

      (y - 1..y + 1).each { |ty| (x - 1..x + 1).each { |tx| maniac_join_tile(tx, ty) if in_bounds?(tx, ty) } }
    end

    private

    def maniac_raw(x, y); @lower[y * @width + x] end

    def maniac_join_tile(x, y)
      id = maniac_raw(x, y)
      if id < 3000
        edges = maniac_edges(x, y) { |other| other.nil? || other < 4000 }
        set_lower(x, y, id / 1000 * 1000 + maniac_depth_corners(x, y, id / 1000 == 2) * 50 + edges)
      elsif id >= 4000 && id < 5000
        block = (id - 4000) / 50
        edges = maniac_edges(x, y) { |other| other.nil? || (other >= 4000 && other < 5000 && (other - 4000) / 50 == block) }
        set_lower(x, y, 4000 + block * 50 + edges)
      end
    end

    # Which of a terrain's 47 shapes fits: the block says whether a neighbour (nil outside the map) belongs to it.
    def maniac_edges(x, y)
      same = ->(dx, dy) { yield(in_bounds?(x + dx, y + dy) ? maniac_raw(x + dx, y + dy) : nil) }
      n, e, s, w = same.(0, -1), same.(1, 0), same.(0, 1), same.(-1, 0)
      Maniac.terrain_shape(n, e, s, w, n && w && !same.(-1, -1), n && e && !same.(1, -1),
                           s && e && !same.(1, 1), s && w && !same.(-1, 1))
    end

    # The corners, as bits (top left, top right, bottom left, bottom right), where deep water meets shallow.
    def maniac_depth_corners(x, y, deep)
      at = ->(dx, dy) { in_bounds?(x + dx, y + dy) ? maniac_raw(x + dx, y + dy) : nil }
      other = lambda do |id|
        next deep if id.nil?

        is_deep = id >= 2000 && id < 3000
        deep ? !is_deep && id < 4000 : is_deep
      end
      n, e, s, w = other.(at.(0, -1)), other.(at.(1, 0)), other.(at.(0, 1)), other.(at.(-1, 0))
      cut = lambda do |dx, dy|
        id = at.(dx, dy)
        !(deep && id && id >= 2000 && id < 3000)
      end
      (n && w && cut.(-1, -1) ? 1 : 0) | (n && e && cut.(1, -1) ? 2 : 0) |
        (s && w && cut.(-1, 1) ? 4 : 0) | (s && e && cut.(1, 1) ? 8 : 0)
    end
  end

  module Maniac
    class << self
      # A tile of the editor's lower palette (0 to 161) as the map stores it.
      def lower_tile(index)
        return index * 1000 if index < 3
        return 3000 + (index - 3) * 50 if index < 6

        index < 18 ? 4000 + (index - 6) * 50 : 5000 + index - 18
      end

      # The number of a terrain's shape: which sides go on, then which inner corners (north-west, north-east, south-east,
      # south-west) are open.
      def terrain_shape(n, e, s, w, nw, ne, se, sw)
        bit = ->(on, value) { on ? value : 0 }
        case [n, e, s, w].count(true)
        when 4 then bit.(nw, 1) + bit.(ne, 2) + bit.(se, 4) + bit.(sw, 8)
        when 3
          if !w then 16 + bit.(ne, 1) + bit.(se, 2)
          elsif !n then 20 + bit.(se, 1) + bit.(sw, 2)
          elsif !e then 24 + bit.(sw, 1) + bit.(nw, 2)
          else 28 + bit.(nw, 1) + bit.(ne, 2)
          end
        when 2
          if n && s then 32
          elsif e && w then 33
          elsif s && e then 34 + bit.(se, 1)
          elsif s && w then 36 + bit.(sw, 1)
          elsif n && w then 38 + bit.(nw, 1)
          else 40 + bit.(ne, 1)
          end
        when 1
          if s then 42
          elsif e then 43
          elsif n then 44
          else 45
          end
        else 46
        end
      end

      # The switches and variables of Save.lgs, which every save of the game shares.
      def shared_save; @shared_save ||= SharedSave.new end

      def close_shared_save; @shared_save = nil end
    end

    class SharedSave
      HEADER = 'LcfGlobalSave'
      LIMIT = 1_000_000 # a number beyond it is not written, so that a wrong one makes no file of gigabytes

      attr_reader :switches, :variables

      def initialize
        @switches = {}
        @variables = {}
        read
      end

      def path; "#{GAME_DIR}/Save.lgs" end

      def write
        on = "\0" * (@switches.keys.max || 0)
        @switches.each { |id, v| on.setbyte(id - 1, 1) if v }
        words = Array.new(@variables.keys.max || 0, 0)
        @variables.each { |id, v| words[id - 1] = v }
        values = LCF.encode(words, :int32_array)
        File.open(path, 'wb') do |f|
          f.write(LCF.write_ber(HEADER.size) + HEADER)
          f.write(LCF.write_ber(1) + LCF.write_ber(on.bytesize) + on)
          f.write(LCF.write_ber(2) + LCF.write_ber(values.bytesize) + values)
        end
      rescue StandardError => e
        $stderr.puts "[RPG2k] Maniac Patch: cannot write Save.lgs: #{e.message}"
      end

      private

      def read
        return unless File.exist?(path)

        io = StringIO.new(File.open(path, 'rb') { |f| f.read })
        return unless io.read(LCF.read_ber(io)) == HEADER

        until io.eof?
          chunk = LCF.read_ber(io)
          data = io.read(LCF.read_ber(io)) || ''
          if chunk == 1 then data.each_byte.with_index { |b, i| @switches[i + 1] = true if b != 0 }
          elsif chunk == 2
            LCF.unpack_int32(data).each_with_index { |v, i| @variables[i + 1] = v if v != 0 }
          end
        end
      rescue StandardError => e
        $stderr.puts "[RPG2k] Maniac Patch: cannot read Save.lgs: #{e.message}"
      end
    end
  end

  class Interpreter
    def maniac_rewrite_map(cmd)
      info = map_info
      map = info.respond_to?(:maniac_map) ? info.maniac_map : nil
      return if map.nil?

      modes = cmd.param(0)
      tile, x, y, width, height = Array.new(5) { |i| maniac_value(maniac_nibble(modes, i), cmd.param(3 + i)) }
      layer = cmd.param(2) == 0 ? 0 : 1
      (0...height).each do |dy|
        next if y + dy < 0 || y + dy >= map.height

        (0...width).each do |dx|
          next if x + dx < 0 || x + dx >= map.width

          index = cmd.param(1) == 0 ? tile : variables[tile + dy * width + dx]
          map.maniac_put_tile(layer, x + dx, y + dy, index, cmd.param(8) != 0)
        end
      end
    end

    def maniac_shared_save(cmd)
      operation = cmd.param(0)
      case operation
      when 0 then Game::Maniac.shared_save
      when 1 then Game::Maniac.close_shared_save
      when 2, 3
        Game::Maniac.shared_save.write
        Game::Maniac.close_shared_save if operation == 3
      when 4, 5
        saved = Game::Maniac.shared_save
        ours, theirs, count = Array.new(3) { |i| maniac_value(maniac_nibble(cmd.param(1), i), cmd.param(3 + i)) }
        variable = cmd.param(2) == 1
        return unless variable || cmd.param(2) == 0

        count.times do |i|
          next if theirs + i < 1 || theirs + i > Game::Maniac::SharedSave::LIMIT || ours + i < 1

          maniac_copy_shared(saved, variable, operation == 4, ours + i, theirs + i)
        end
      else Game::Maniac.warn_once("shared save operation #{operation}")
      end
    end

        def maniac_copy_shared(saved, variable, load, ours, theirs)
      if variable
        load ? variables[ours] = saved.variables[theirs] || 0 : saved.variables[theirs] = variables[ours]
      else
        load ? switches[ours] = saved.switches[theirs] || false : saved.switches[theirs] = switches[ours]
      end
    end
  end
end
