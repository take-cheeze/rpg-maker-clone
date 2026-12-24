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

    attr_reader :wait_exact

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
        Game::Maniac.warn_once('the battle gauge as a value')
        0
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

      # A jump into the loop, or a loaded game, has no count: it starts anew.
      state = ((@maniac_loops ||= {})[maniac_loop_key(at)] ||=
        ManiacLoop.new(maniac_param(start, 2, 1), maniac_param(start, 3, 1, 1)))
      state.pass += 1
      maniac_leave_loop(cmd.indent) unless maniac_loop_on?(start, state, false)
      nil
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

      Game::Maniac.warn_once(cmd.param(1) == 0 ? 'erasing another event' : 'restoring an erased event')
      nil
    end

    # ---- Pictures ---------------------------------------------------------------------------------------------------

    def maniac_show_picture(cmd)
      modes = cmd.param(17)
      changes = { 0 => maniac_param(cmd, 0, 17), 5 => maniac_param(cmd, 5, 20), 6 => maniac_param(cmd, 6, 21) }
      maniac_picture_tone(cmd, changes)
      Game::Maniac.warn_once('a picture sheet') if cmd.param(22) != 0
      maniac_picture_look(cmd, cmd.param(14))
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
      maniac_rewrite(cmd, changes, name)
    end

    def maniac_move_picture(cmd)
      flags = cmd.param(15)
      id = maniac_param(cmd, 0, 17)
      changes = { 0 => id, 5 => maniac_param(cmd, 5, 20), 6 => maniac_param(cmd, 6, 21) }
      maniac_picture_tone(cmd, changes)
      maniac_picture_look(cmd, cmd.param(16))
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
      return maniac_rewrite(cmd, changes.merge(14 => time)) if time >= 0 && flags & 64 == 0

      # A time in frames: the stock command counts tenths of a second.
      return nil if block_pending_picture_command || pic.nil?

      frames = flags & 64 == 0 ? -time : pic.frames_left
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
      Game::Maniac.warn_once('a picture placed by a corner or side') if cmd.param(1) >> 8 != 0
      0
    end

    def maniac_picture_look(cmd, bits)
      Game::Maniac.warn_once('a blended picture') if bits & 0x300 != 0
      Game::Maniac.warn_once('a flipped picture') if bits & 0x3000 != 0
      Game::Maniac.warn_once('a picture at an angle') if cmd.param(12) == 3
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
        b = Game::State::MAX_PICTURE_ID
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
      when 3013 then maniac_array(cmd)
      when 3014 then maniac_keys(cmd)
      when 3019 then return maniac_call_command(cmd)
      when 3020 then maniac_control_strings(cmd)
      when 3021 then maniac_game_info(cmd)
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

    # Letters, digits, arrows, Enter, Shift, Ctrl, Alt, Space and the mouse, as far as the engine's own keys tell.
    MANIAC_KEYS = { 36 => :LEFT, 37 => :UP, 38 => :RIGHT, 39 => :DOWN, 40 => :C, 41 => :SHIFT, 42 => :CTRL,
                    43 => :ALT }.freeze
    # The same by Windows' key numbers.
    MANIAC_KEY_CODES = { 13 => :C, 16 => :SHIFT, 17 => :CTRL, 18 => :ALT, 27 => :B, 32 => :C, 37 => :LEFT, 38 => :UP,
                         39 => :RIGHT, 40 => :DOWN, 116 => :F5, 117 => :F6, 118 => :F7, 119 => :F8,
                         120 => :F9 }.freeze

    def maniac_keys(cmd)
      first = cmd.param(1)
      return if first < 1

      case cmd.param(0)
      when 0, 1
        values = Array.new(50, 0)
        (0..9).each { |i| values[26 + i] = RGSS::Input.press?(:"N#{i}") ? 1 : 0 }
        MANIAC_KEYS.each { |i, key| values[i] = RGSS::Input.press?(key) ? 1 : 0 }
        values[45] = 1 if RGSS::Input.mouse_pressed?
        maniac_store(first, values)
        Game::Maniac.warn_once('reading letter keys')
      when 2
        code = maniac_param(cmd, 3, 2)
        key = MANIAC_KEY_CODES[code]
        key = :"N#{code - 48}" if code >= 48 && code <= 57
        Game::Maniac.warn_once("reading key #{code}") unless key || code == 1
        variables[first] = (key ? RGSS::Input.press?(key) : code == 1 && RGSS::Input.mouse_pressed?) ? 1 : 0
      when 3 then maniac_store(first, Array.new(16, 0)) # no joypad of its own: it acts as the keys
      else Game::Maniac.warn_once('reading or setting joypad buttons')
      end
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
        (first..last).each { |id| maniac_text_operation(cmd, op, id, texts) }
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
      else
        Game::Maniac.warn_once("text function #{function}")
        nil
      end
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

    def maniac_text_operation(cmd, op, id, texts)
      text = @state.strings[id]
      case op
      when 2
        v = maniac_flag?(cmd, 1) ? text.to_i(16) : text.to_i
        variables[cmd.param(4)] = Game.var_op(0, 0, v) if cmd.param(4) > 0
      when 3 then variables[cmd.param(4)] = Game::Maniac.chars(text).size if cmd.param(4) > 0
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
