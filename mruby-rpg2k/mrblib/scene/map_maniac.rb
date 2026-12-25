class RPG2k
  module Scene
    class Map
      # What the Maniac Patch's commands ask of the map (Game::Interpreter#maniac_save and its neighbours).
      def maniac_save(slot); parent.save_game(@state, slot) end

      # True when that save exists: the game goes on from it after this frame.
      def maniac_load(slot); parent.load_after_frame(slot) end

      # Date, time, and the leader's level and HP, or nil with no such save.
      def maniac_save_info(slot)
        path = parent.lsd_path(slot)
        return nil unless path && File.exist?(path)

        state = parent.load_save_state(slot)
        return [8_991_230, 0, 0, 0] unless state

        leader = state.party.leader
        at = File::Stat.new(path).mtime
        [at.year % 100 * 10_000 + at.month * 100 + at.day, at.hour * 10_000 + at.min * 100 + at.sec,
         leader ? leader.level : 0, leader ? leader.hp : 0]
      end

      def maniac_tileset; @map ? @map.chipset_id : 0 end

      # A picture's image, or nil: the whole sheet, without its tone unless +toned+.
      def maniac_picture_source(pic, toned)
        src = Game::Maniac.text_image(self, pic) || pic.image || picture_src(pic.name, pic.use_transparent_color)
        return src if src.nil? || !toned || !toned?(pic)

        toned_picture_src(pic, src, pic.image_key || pic.name) || src
      end

      # Names an image that is no file's among the toned copies.
      def maniac_new_image_key
        @maniac_images = (@maniac_images || 0) + 1
        "\0image #{@maniac_images}"
      end

      # The System image that draws text and boxes: the game's own, or the one named, for the caller to dispose.
      def maniac_skin(name)
        name.empty? ? @windowskin : Bitmap.try_load("System/#{name}", true)
      end

      # A line's text codes read: [text, colour] for each run.
      def maniac_message_runs(line)
        names = ->(id) { actor_name(id) }
        Game::Message.scan(Game::Maniac.expand_strings(line, @state), @state.variables, names).segments
                     .map { |seg| [seg.text, seg.color] }
      end

      def maniac_draw_text(bmp, x, y, w, h, text, skin, color)
        draw_system_text(bmp, x, y, w, h, text, skin, color)
      end
    end
  end
end
