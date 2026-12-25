# The Maniac Patch's common events of a battle (Game::Maniac::BattleEvents, docs/maniac-patch.md). The Wio Terminal's
# build has mrblib_limited/maniac_off.rb's empty ones instead.
class RPG2k
  module Scene
    class Battle
      def start_maniac_events
        own = Game::Maniac.open_battle(self, @ui.battle, @state, @owner.resolver, @map_scene)
        return if own.nil?
        @ui.events.map_info = @map_scene # for the patch's pictures
        own.start(db)
      end

      # Runs them for a frame. True while one that the battle called holds it, or when one ended it.
      def drive_maniac_events
        own = Game::Maniac.battle
        return false if own.nil? || @ui.phase == :result
        before = battlers_shown
        held = own.hold?
        own.restart unless held
        own.runners.each do |r|
          next if held && r.id > 0
          drive_maniac_event(r)
          return true if finish_terminated_battle
        end
        refresh_battle_status if before != battlers_shown
        held
      end

      # What the status window shows of the party.
      def battlers_shown
        @ui.allies.map { |a| [a.hp, a.mp, a.states.dup] }
      end

      def drive_maniac_event(runner)
        it = runner.it
        return unless it.running?
        it.reset_frame_steps
        if it.waiting?
          timer = @ui.event_timer
          window = @ui.event_win
          @ui.event_timer = runner.timer
          @ui.event_win = runner.window
          drive_battle_event_wait(it)
          runner.timer = @ui.event_timer
          runner.window = @ui.event_win
          @ui.event_timer = timer
          @ui.event_win = window
        else
          it.update
        end
        maniac_requests(it)
      end

      # What the commands of +it+ asked of the screen.
      def maniac_requests(it)
        it.take_revealed_monsters.each { |i| reveal_battle_monster(i) }
        it.take_fled_monsters.each { |i| remove_fled_monster(i) }
        it.take_monster_kills.each { play_monster_kill_se }
        name = it.take_battle_background
        rebuild_battle_back(name) unless name.nil?
      end

      # Where +b+ stands: a monster's place, or the middle of a hero's sprite.
      def maniac_place(b)
        foe = @ui.foes.index { |f| f.equal?(b) }
        return [b.x || 0, b.y || 0] if foe
        i = @ui.allies.index { |a| a.equal?(b) }
        spr = i && @ui.actor_sprites ? @ui.actor_sprites[i] : nil
        spr ? [spr.x + ACTOR_CHARSET_CELL / 2, spr.y + ACTOR_CHARSET_CELL / 2] : [0, 0]
      end

      # The number a hit or a cure would show over its target.
      def tell_maniac_number(entry)
        own = Game::Maniac.battle
        return if own.nil? || !own.hook?(Game::Maniac::BattleEvents::NUMBER)
        side = entry[:target_ally] ? @ui.allies : @ui.foes
        i = entry[:target_ally] ? side.index { |a| a.name == entry[:target] } : entry[:target_index]
        b = i ? side[i] : nil
        return if b.nil?
        if entry[:recover]
          own.number(b, 1, entry[:recover_hp]) if (entry[:recover_hp] || 0) > 0
        elsif entry[:missed]
          own.number(b, 2, 0)
        elsif entry[:damage]
          own.number(b, 0, entry[:damage])
        end
      end
    end
  end
end
