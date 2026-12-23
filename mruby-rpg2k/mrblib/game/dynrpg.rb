# frozen_string_literal: true

module Game
  # DynRPG's event-comment protocol (https://github.com/CherryDT/DynRPG, "Event comments"): a Comment whose text
  # starts with `@command p1, p2, ...` is a call into a plugin. DynRPG plugins are x86 Windows DLLs loaded into
  # RPG_RT.exe, which cannot run here; a plugin is instead a Ruby handler registered under its command name.
  module DynRPG
    NUMBER = 0
    STRING = 1
    TOKEN  = 2

    # Plugins that run outside the engine (RGSS.plugin_host_request -> tools/dynrpg-host). The host keeps its own
    # copy of the variables, switches and party, so each request carries what changed since the last one.
    module Bridge
      @transport = nil
      @variables = {}
      @switches = {}
      @party = ''
      @heroes_sent = false

      class << self
        # Replaces RGSS as the object answering `plugin_host_request`, for tests.
        attr_writer :transport

        # Forgets what the host was told, so the next request sends everything.
        def reset
          @variables = {}
          @switches = {}
          @party = ''
          @heroes_sent = false
        end

        def new_game(state)
          reset
          return false unless available?

          request("R\n", "N\n", state.variables, state.switches, state.party)
        end

        def save(state, slot)
          return false unless available?

          request('', "W #{slot}\n", state.variables, state.switches, state.party)
        end

        def load(state, slot)
          reset
          return false unless available?

          request("R\n", "O #{slot}\n", state.variables, state.switches, state.party)
        end

        # True when a plugin in the host handled the comment.
        def comment(text, interp)
          return false unless available?

          # Line breaks as %XX, which (unlike a backslash) is never the second byte of a cp932 character.
          escaped = +''
          text.each_char do |c|
            escaped << (c == '%' ? '%25' : c == "\n" ? '%0A' : c == "\r" ? '%0D' : c)
          end
          # Plugins expect the game's code page, as RPG_RT holds its strings.
          escaped = LCF.utf8_to_cp932(escaped)
          request('', "C #{interp.event_id || 0} #{escaped}\n", interp.variables, interp.switches, interp.party)
        end

        private

        def transport
          @transport || RGSS
        end

        def available?
          transport.respond_to?(:plugin_host_request)
        end

        def request(prefix, action, variables, switches, party)
          body = changes(variables, switches, party)
          reply = transport.plugin_host_request("#{prefix}#{body}#{action}.\n")
          # nil: no host, or it just failed; what it was told is lost either way.
          unless reply
            reset
            return false
          end

          apply(reply, variables, switches)
        end

        def changes(variables, switches, party)
          out = +''
          now = variables.to_h
          now.each { |id, v| out << "V #{id} #{v}\n" if @variables[id] != v }
          @variables.each_key { |id| out << "V #{id} 0\n" unless now.key?(id) }
          @variables = now.dup
          on = switches.to_h
          on.each { |id, v| out << "S #{id} #{v ? 1 : 0}\n" if @switches[id] != v }
          @switches.each_key { |id| out << "S #{id} 0\n" unless on.key?(id) }
          @switches = on.dup
          unless @heroes_sent
            party.roster.database_names.each { |id, name| out << "D #{id} #{LCF.utf8_to_cp932(name.to_s)}\n" }
            @heroes_sent = true
          end
          heroes = +''
          party.roster.all.each do |a|
            heroes << "A #{a.id} #{LCF.utf8_to_cp932(a.name.to_s)}\n"
            heroes << "K #{a.id} #{a.states.join(' ')}\n"
          end
          heroes << "P #{party.actors.map { |a| a.id }.join(' ')}\n"
          if heroes != @party
            @party = heroes
            out << heroes
          end
          out
        end

        def apply(reply, variables, switches)
          handled = false
          reply.split("\n").each do |line|
            kind, a, b = line.split(' ')
            id = a.to_i
            case kind
            when 'V'
              variables[id] = b.to_i
              @variables[id] = variables[id]
            when 'S'
              switches[id] = b == '1'
              @switches[id] = switches[id]
            when 'H'
              handled = a == '1'
            end
          end
          handled
        end
      end
    end

    # One parsed parameter: +type+ is NUMBER (an Integer; a fraction or exponent is dropped), STRING or TOKEN
    # (downcased, spaces removed). `V12` / `VV12` read a variable (NUMBER), `N3` / `NV3` an actor name (STRING).
    class Param
      attr_reader :type, :value

      def initialize(type, value)
        @type = type
        @value = value
      end

      def number?; @type == NUMBER; end
      def string?; @type == STRING; end
      def token?;  @type == TOKEN;  end
    end

    @handlers = {}
    @warned = {}
    @new_game_hooks = []
    @frame_hooks = []

    class << self
      # DynRPG's onNewGame and onFrame (the latter once per map-scene update); the block gets the state. Blocks,
      # not methods on a plugin object: a pruned build refuses a send of a name no class defines.
      def on_new_game(&block)
        @new_game_hooks << block
      end

      def on_frame(&block)
        @frame_hooks << block
      end

      def new_game(state)
        Game::DynRPG::Bridge.new_game(state)
        @new_game_hooks.each { |h| h.call(state) }
      end

      # DynRPG's onSaveGame / onLoadGame, for native plugins only.
      def save(state, slot)
        Game::DynRPG::Bridge.save(state, slot)
      end

      def load(state, slot)
        Game::DynRPG::Bridge.load(state, slot)
      end

      def frame(state)
        @frame_hooks.each { |h| h.call(state) }
      end

      # Registers +block+ for `@name`; it gets `(params, interpreter)` and may call any Interpreter reader.
      def register(name, &block)
        @handlers[name.to_s.downcase] = block
      end

      def registered?(name)
        @handlers.key?(name.to_s.downcase)
      end

      # Drops every handler, for tests.
      def clear
        @handlers = {}
        @warned = {}
        @new_game_hooks = []
        @frame_hooks = []
      end

      # Runs the comment +text+ (lines joined by "\n"). Returns true when a plugin handled it; a plain comment, or
      # an @command nobody registered, returns false (the latter logged once per name, so a game written for a
      # plugin this build lacks is visible in the log).
      def dispatch(text, interp)
        return false unless text.start_with?('@')

        name, params = parse(text, interp)
        handler = @handlers[name]
        unless handler
          return true if Game::DynRPG::Bridge.comment(text, interp)

          unless @warned[name]
            @warned[name] = true
            $stderr.puts "[RPG2k] DynRPG: no plugin claimed @#{name}"
          end
          return false
        end
        handler.call(params, interp)
        true
      end

      # => [lowercased command name, [Param]]. A parameter ends at a comma outside quotes; newlines outside a
      # string are ignored, as the DynRPG guidelines ask.
      def parse(text, interp)
        i = 1
        n = text.size
        i += 1 while i < n && !blank?(text[i])
        name = text[1, i - 1].downcase
        params = []
        raw = +''
        quoted = false
        while i <= n
          c = i < n ? text[i] : nil
          if quoted
            if c == '"' && text[i + 1] == '"'
              raw << '"'
              i += 1
            elsif c == '"'
              quoted = false
              raw << c
            elsif c
              raw << c
            end
          elsif c == '"'
            quoted = true
            raw << c
          elsif c.nil? || c == ','
            params << make_param(raw, interp) unless raw.strip.empty? && c.nil? && params.empty?
            raw = +''
          elsif c != "\n" && c != "\r"
            raw << c
          end
          i += 1
        end
        [name, params]
      end

      def blank?(c)
        c == ' ' || c == "\t" || c == "\n" || c == "\r"
      end

      def make_param(raw, interp)
        s = raw.strip
        return Param.new(STRING, s[1, s.size - 2]) if s.size >= 2 && s.start_with?('"') && s.end_with?('"')

        t = s.delete(' ').downcase
        return Param.new(NUMBER, to_int(t)) if numeric?(t)

        ref = reference(t, interp)
        ref || Param.new(TOKEN, t)
      end

      # `N`? `V`* digits.
      def reference(t, interp)
        i = 0
        i += 1 if t[0] == 'n'
        name = i == 1
        v = 0
        v += 1 while t[i + v] == 'v'
        digits = t[i + v, t.size]
        return nil if digits.nil? || digits.empty? || !digits.each_char.all? { |ch| ch >= '0' && ch <= '9' }
        return nil if !name && v.zero?

        id = digits.to_i
        # `V` reads a variable, so it takes one dereference fewer than the same count of `V`s before an actor id.
        (name ? v : v - 1).times { id = interp.variables[id] || 0 }
        return Param.new(NUMBER, interp.variables[id] || 0) unless name

        actor = interp.party.roster[id]
        Param.new(STRING, actor ? actor.name : '')
      end

      def numeric?(t)
        i = 0
        i += 1 if t[0] == '-' || t[0] == '+'
        return false unless t[i] && t[i] >= '0' && t[i] <= '9'

        t[i, t.size].each_char.all? { |ch| (ch >= '0' && ch <= '9') || ch == '.' || ch == 'e' || ch == '+' || ch == '-' }
      end

      # Integer part of a decimal literal; the exponent shifts it, so `5.5e+6` is 5_500_000.
      def to_int(t)
        mant, exp = t.split('e', 2)
        whole, frac = mant.split('.', 2)
        frac ||= ''
        e = exp ? exp.to_i : 0
        e -= frac.size
        neg = whole.start_with?('-')
        v = (whole.to_s.delete('+-') + frac).to_i
        v = e > 0 ? v * (10**e) : v / (10**-e)
        neg ? -v : v
      end
      private :blank?
      private :make_param
      private :reference
      private :numeric?
      private :to_int
    end
  end
end
