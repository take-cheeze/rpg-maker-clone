# frozen_string_literal: true

module Game
  # DynRPG's event-comment protocol (https://github.com/CherryDT/DynRPG, "Event comments"): a Comment whose text
  # starts with `@command p1, p2, ...` is a call into a plugin. DynRPG plugins are x86 Windows DLLs loaded into
  # RPG_RT.exe, which cannot run here; a plugin is instead a Ruby handler registered under its command name.
  module DynRPG
    NUMBER = 0
    STRING = 1
    TOKEN  = 2

    # What the plugins draw, on top of everything: the engine's screen goes to them and the pixels they changed come
    # back, both in RPG_RT's 16-bit colours.
    module Overlay
      Z = 10_000

      @sprite = nil
      @shown = []

      class << self
        # The screen without the overlay, or nil where it cannot be read.
        def capture
          return nil unless RGSS.respond_to?(:bitmap_hex565)

          @sprite.visible = false if @sprite
          screen = RGSS::Graphics.snap_to_bitmap
          return nil unless screen

          hex = RGSS.bitmap_hex565(screen)
          screen.dispose
          hex
        end

        # `runs` of pixels as "y x hex".
        def show(runs)
          return hide if runs.empty?

          unless @sprite
            @sprite = RGSS::Sprite.new
            @sprite.z = Z
            @sprite.bitmap = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
          end
          @sprite.visible = true
          return if runs == @shown

          @shown = runs
          @sprite.bitmap.clear
          runs.each do |run|
            y, x, hex = run.split(' ')
            RGSS.bitmap_put_hex565(@sprite.bitmap, x.to_i, y.to_i, hex)
          end
        end

        def hide
          @sprite.visible = false if @sprite
        end
      end
    end

    # Plugins that run outside the engine (RGSS.plugin_host_request -> tools/dynrpg-host). The host keeps its own
    # copy of the variables, switches and party, so each request carries what changed since the last one.
    module Bridge
      @transport = nil
      @variables = {}
      @switches = {}
      @party = ''
      @heroes_sent = false
      @frames = false
      @screen = false
      @state = nil
      @warned_flags = false
      @revisions = nil
      @drawn = []

      # The numbers of an `L` line (tools/dynrpg-host/layout.hpp): these, six differences from the stats the level,
      # class and equipment give, five equipped items, four flags, then the six stats in all.
      LEVEL = 0
      EXP = 1
      HP = 2
      MP = 3
      DIFFERENCES = 4
      EQUIPMENT = 10
      FLAGS = 15

      class << self
        # Replaces RGSS as the object answering `plugin_host_request`, for tests.
        attr_writer :transport

        # Forgets what the host was told, so the next request sends everything.
        def reset
          @variables = {}
          @switches = {}
          @party = ''
          @heroes_sent = false
          @frames = false
          @screen = false
          @revisions = nil
          Overlay.hide
        end

        def new_game(state)
          reset
          @state = state
          return false unless available?

          request("R\n", "N\n", state.variables, state.switches, state.party)
        end

        def save(state, slot)
          return false unless available?

          request('', "W #{slot}\n", state.variables, state.switches, state.party)
        end

        def load(state, slot)
          reset
          @state = state
          return false unless available?

          request("R\n", "O #{slot}\n", state.variables, state.switches, state.party)
        end

        # DynRPG's onFrame, if a plugin has one: a new game or a loaded one asks.
        # +scene+ is RPG_RT's number for the one on screen, nil for none of a running game.
        def frame(scene)
          return unless @frames

          state = @state
          return Overlay.hide unless scene && state

          screen = @screen ? Overlay.capture : nil
          @drawn = []
          request('', "#{"I #{screen}\n" if screen}T #{scene}\n", state.variables, state.switches, state.party)
          Overlay.show(@drawn)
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
          # Without a host, no hero is worth building.
          return false unless @heroes_sent || transport.plugin_host_request(".\n")

          body = changes(variables, switches, party)
          reply = transport.plugin_host_request("#{prefix}#{body}#{action}.\n")
          # nil: no host, or it just failed; what it was told is lost either way.
          unless reply
            reset
            return false
          end

          apply(reply, variables, switches, party)
        end

        def changes(variables, switches, party)
          out = +''
          revisions = [variables.revision, switches.revision]
          if revisions != @revisions
            @revisions = revisions
            now = variables.to_h
            now.each { |id, v| out << "V #{id} #{v}\n" if @variables[id] != v }
            @variables.each_key { |id| out << "V #{id} 0\n" unless now.key?(id) }
            @variables = now.dup
            on = switches.to_h
            on.each { |id, v| out << "S #{id} #{v ? 1 : 0}\n" if @switches[id] != v }
            @switches.each_key { |id| out << "S #{id} 0\n" unless on.key?(id) }
            @switches = on.dup
          end
          unless @heroes_sent
            party.roster.database_names.each { |id, name| out << "D #{id} #{LCF.utf8_to_cp932(name.to_s)}\n" }
            party.roster.unmet.each { |a| out << "K #{a.id} #{a.states.join(' ')}\n" << numbers(a) }
            @heroes_sent = true
          end
          heroes = +''
          party.roster.all.each do |a|
            heroes << "A #{a.id} #{LCF.utf8_to_cp932(a.name.to_s)}\n"
            heroes << "K #{a.id} #{a.states.join(' ')}\n" << numbers(a)
          end
          heroes << "P #{party.actors.map { |a| a.id }.join(' ')}\n"
          if heroes != @party
            @party = heroes
            out << heroes
          end
          out
        end

        def differences(actor)
          curve = actor.base_stats(actor.level)
          Array.new(curve.size) { |i| actor.base_raw[i] - curve[i] }
        end

        def numbers(actor)
          flags = [actor.double_hand?, actor.equipment_fixed?, actor.force_ai?, actor.strong_defence?]
          all = [actor.level, actor.exp, actor.hp, actor.mp] + differences(actor) + actor.equipment +
                flags.map { |f| f ? 1 : 0 } +
                [actor.max_hp, actor.max_mp, actor.atk, actor.def, actor.int, actor.agi]
          "L #{actor.id} #{all.join(' ')}\n"
        end

        def apply_states(actor, states)
          (actor.states - states).each { |id| actor.remove_state(id) }
          states.each { |id| actor.add_state(id) }
        end

        # What the plugins set, HP and MP last: the rest moves their limits. Written as RPG_RT's memory would be, so
        # new experience brings no level and a new item leaves the bag alone.
        def apply_numbers(actor, changed)
          actor.set_level(Game.clamp(changed[LEVEL], 1, actor.max_level)) if changed[LEVEL]
          actor.exp = Game.clamp(changed[EXP], 0, actor.exp_max) if changed[EXP]
          had = differences(actor)
          had.size.times do |i|
            to = changed[DIFFERENCES + i]
            actor.change_param(i, to - had[i]) if to
          end
          worn = Array.new(actor.equipment.size) { |i| changed[EQUIPMENT + i] || actor.equipment[i] }
          actor.equip(worn) if worn != actor.equipment
          actor.hp = Game.clamp(changed[HP], 0, actor.max_hp) if changed[HP]
          actor.mp = Game.clamp(changed[MP], 0, actor.max_mp) if changed[MP]
          return if @warned_flags || !changed.keys.any? { |i| i >= FLAGS }

          @warned_flags = true
          $stderr.puts '[RPG2k] DynRPG: a plugin changed a hero\'s two weapons, equipment lock, AI or guard; ignored'
        end

        def apply(reply, variables, switches, party)
          handled = false
          heroes = {}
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
            when 'K'
              actor = party.roster[id]
              apply_states(actor, line.split(' ').drop(2).map { |s| s.to_i }) if actor
            when 'L'
              (heroes[id] ||= {})[b.to_i] = line.split(' ')[3].to_i
            when 'I'
              @drawn << line[2, line.size]
            when 'G'
              @screen = true
            when 'F'
              @frames = true
            when 'H'
              handled = a == '1'
            end
          end
          heroes.each do |id, changed|
            actor = party.roster[id]
            apply_numbers(actor, changed) if actor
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

      # For handlers in Ruby; Bridge.frame serves the DLLs.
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
