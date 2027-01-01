class RPG2k
  module Scene
    # RPG2000's save-select screen: a scrollable list of the MAX_SAVE_SLOTS
    # file slots, each its own bordered box (not rows in one shared list
    # window) showing the party leader, level and HP when the slot holds a
    # save, or just the file label when it does not -- confirmed against
    # genuine RPG_RT under wine (see VISIBLE_SLOTS/SLOT_BOX_H below for the
    # specifics this ports). Pushed in two shapes:
    #
    #   * `:save`, from Scene::Menu's Save command, with the running
    #     Game::State to write out. Every slot -- occupied or not -- is
    #     selectable; confirming one calls RPG2k#save_game(state, slot) and
    #     pops straight back to the menu the same frame, no feedback of any
    #     kind either way -- independently confirmed against a genuine
    #     RPG_RT.exe under wine (cycle #126, see #confirm_selection's own
    #     fuller writeup below), not just a reference implementation's own
    #     save-confirm handling, which discards `Save`'s own boolean result
    #     outright.
    #   * `:load`, from Scene::Title's Continue entry, with `state` nil (there
    #     is no running game yet). Only an occupied slot is selectable;
    #     confirming one calls RPG2k#continue_game(slot), which tears down the
    #     whole scene stack (this screen included) and enters the map -- the
    #     same transition Continue always performed, just now aimed at
    #     whichever slot the player picked instead of a hardcoded one.
    #
    # Cancelling (B) always just pops back to whichever scene pushed this one.
    #
    # Every slot's preview is read once, up front, from the save's title
    # chunk (LCF::SaveData.title) -- the record RPG_RT's own file-select screen
    # draws from -- without decoding the rest of the file. A save whose title
    # chunk lacks a field the box draws falls back to RPG2k#load_save_state,
    # the lookup #continue_game itself uses, so the list shows what Continue
    # would resume.
    class SaveLoad < Base
      # What a slot's box draws, kept instead of the Game::State it came from:
      # fifteen of those are far more than the Wio's heap holds.
      class Preview
        attr_reader :name, :level, :hp, :faces, :rpg2003

        def initialize(name, level, hp, faces, rpg2003)
          @name = name
          @level = level
          @hp = hp
          @faces = faces
          @rpg2003 = rpg2003
        end

        # The title chunk's own snapshot, or nil when it does not hold every
        # field the box draws (a save from tooling that never filled them).
        # Mirrors Game::State.from_lsd's reading of the same chunk.
        def self.of_title(title, rpg2003)
          name = title[:hero_name]
          level = title[:hero_level]
          hp = title[:hero_hp]
          return nil if name.nil? || name.empty? || level.nil? || hp.nil?
          faces = [[title[:face1_name], title[:face1_index]],
                   [title[:face2_name], title[:face2_index]],
                   [title[:face3_name], title[:face3_index]],
                   [title[:face4_name], title[:face4_index]]].map do |n, i|
            n && !n.empty? ? [n, i] : nil
          end
          return nil unless faces.any?
          new(name, level, hp, faces, rpg2003)
        end

        # A loaded slot: the title-chunk snapshot (`State#preview_level`/
        # `#preview_hp`, `#preview_faces`) when the save carries one, falling
        # back to the live leader and party only for a state that never had a
        # snapshot to read (a state built directly, not loaded).
        def self.of_state(state, max_faces)
          return nil unless state
          leader = state.party.leader
          has_preview = state.respond_to?(:preview_level) && !state.preview_level.nil?
          level = has_preview ? state.preview_level : (leader ? leader.level : 0)
          hp = has_preview ? state.preview_hp : (leader ? leader.hp : 0)
          faces = state.respond_to?(:preview_faces) ? state.preview_faces : nil
          faces ||= state.party.actors.first(max_faces).map do |actor|
            [actor.respond_to?(:faceset_name) ? actor.faceset_name : nil,
             actor.respond_to?(:faceset_index) ? actor.faceset_index : 0]
          end
          rpg2003 = state.party.respond_to?(:rpg2003?) && state.party.rpg2003?
          new(leader ? leader.name.to_s : '', level, hp, faces, rpg2003)
        end
      end

      SCREEN_W = RPG2k::WIDTH
      SCREEN_H = RPG2k::HEIGHT
      SLOT_COUNT = RPG2k::MAX_SAVE_SLOTS
      LINE_H = 16
      HEADER_H = LINE_H + Window::BORDER * 2

      # Each visible slot is its own bordered window, three text lines tall
      # (file label, leader name, level+HP) -- confirmed against genuine
      # RPG_RT under wine, which draws File 1/2/3 as three separate boxes
      # stacked below the header, not rows inside one shared list window
      # (scripts/rpg2k/scene_check.rb's fixtures aside, a real screenshot
      # showed each box's own purple border independently). An empty slot's
      # box shows only the label line, the other two blank -- no "No Data"
      # placeholder text at all, the same class of gap the Item/Skill empty-
      # list placeholders turned out to be (see docs/TODO.md).
      SLOT_LINES = 3
      SLOT_BOX_H = LINE_H * SLOT_LINES + Window::BORDER * 2

      # RPG2000 FaceSet geometry (mirrors Scene::Map's own FACE_SIZE): a
      # 48x48 cell cropped straight out of a member's FaceSet sheet, never
      # scaled. `SLOT_BOX_H`'s own content height (LINE_H * SLOT_LINES = 48)
      # already matches this exactly, which is why a slot box fits one row
      # of faces with no extra vertical space to spare.
      FACE_SIZE = 48
      # The 56px pitch between face slots (48px cell + 8px gap) -- confirmed
      # against a genuine RPG_RT.exe under wine: a synthetic save whose title
      # chunk pointed all four face slots at the same FaceSet sheet at
      # indices 0-3 showed them at x=96/152/208/264 (logical, i.e. screen
      # pixels) on the real screen, an exact 56px stride.
      FACE_SPACING = 56
      MAX_SLOT_FACES = 4

      # The list-scroll indicator: two independent blinking arrow sprites
      # (not a scrollbar/track -- there is no such thing anywhere in
      # RPG_RT), pinned in the two 8px strips of bare backdrop above and
      # below the slot boxes and shown only while a slot is hidden in that
      # direction. Confirmed against genuine RPG_RT under wine (cycle #242):
      # scrolled to File 10, the up arrow's glyph sat at logical x=155..165,
      # y=32..38 -- the 16x8 cell at (152, 32), i.e. `HEADER_H`, directly
      # under the header window -- and the down arrow's at x=155..165,
      # y=233..239 -- the cell at (152, 232) = `SCREEN_H - ARROW_H`, in the
      # strip under the third box; at File 15 only the up arrow showed, at
      # File 1 only the down one. It reuses the identical windowskin cells
      # and 20-frame on/off blink this build's own `Window` already tracks
      # for its "waiting for input" pause arrow (`Window::ARROW_*` -- RPG_RT
      # draws both from the same System graphic block, the pause arrow and
      # this screen's down arrow sharing one cell). The up arrow is the same
      # block one row up (y=8 vs. y=16), which nothing in this codebase
      # needed a constant for until now. The on/off blink itself is the one
      # part still taken from the shared pause-arrow timing rather than
      # re-measured on this screen.
      ARROW_W = Window::ARROW_W
      ARROW_H = Window::ARROW_H
      ARROW_SRC_X = Window::ARROW_SRC_X
      UP_ARROW_SRC_Y = 8
      DOWN_ARROW_SRC_Y = Window::ARROW_SRC_Y
      ARROW_BLINK_FRAMES = Window::ARROW_BLINK_FRAMES

      # Top of the first slot box: the header window (y=0..31) is followed
      # by an 8px strip of bare backdrop (the up arrow's home) before the
      # boxes start at y=40 -- measured on genuine RPG_RT under wine (cycle
      # #242, 640x480 capture halved): the header's frame spans rows 0..31,
      # rows 32..39 are the flat backdrop colour, and the three slot boxes'
      # frames span 40..103 / 104..167 / 168..231 (64px each, no gap between
      # them), leaving rows 232..239 for the down arrow. This screen used to
      # butt the first box straight against the header (y=32), landing every
      # box 8px too high and leaving a 16px strip at the bottom instead of 8.
      SLOT_TOP = HEADER_H + ARROW_H

      # How many slot boxes fit between the two 8px arrow strips -- 3 on
      # RPG2000's 320x240 screen (40 + 3*64 = 232 = SCREEN_H - ARROW_H).
      # Matches the genuine capture exactly: three boxes on screen, the
      # rest reached by scrolling.
      VISIBLE_SLOTS = (SCREEN_H - SLOT_TOP - ARROW_H) / SLOT_BOX_H

      # Width of the selection cursor over a slot's "File N" label, in
      # contents pixels -- and the right edge the slot number is aligned
      # to. Measured on genuine RPG_RT under wine (cycle #242): the cursor
      # frame spans logical x=4..74 (71px) on File 1, File 10 and File 15
      # alike, i.e. a fixed contents rect 63px wide once the skin cursor's
      # 4px overhang on each side is taken off (`Game::WindowCursor`) --
      # NOT sized to the label text, as this screen used to do via
      # `text_size`. The label term ("ファイル", 4 full-width cells) draws
      # from contents x=0, and the slot number is right-aligned to x=63: a
      # one-digit number's cell sat at x=57..62 (screen 65..70) and a
      # two-digit one's at 51..62 (screen 59..70), for a 3px gap after the
      # term that no plain "term + space + number" string would produce.
      LABEL_W = 63

      # The level/HP line's fixed contents columns, measured on genuine
      # RPG_RT under wine (cycle #242) from the 6px half-width cell grid:
      # `LV` at x=0 (cells 8/14 on screen), the level right-aligned in a
      # 2-cell field at x=12..23 (Lv50 filled cells 20/26; a title chunk
      # edited to Lv7 put the lone `7` in cell 26 with cell 20 blank), `HP`
      # at x=42 (cells 50/56) and the HP right-aligned in a 3-cell field at
      # x=54..71 (600 filled cells 62/68/74; HP 21 put `21` in cells 68/74
      # with 62 blank). This screen used to draw `LV` at x=4 and `HP` at
      # x=46, 4px right of the real columns.
      LEVEL_LABEL_X = 0
      LEVEL_X = 12
      HP_LABEL_X = 42
      HP_X = 54

      # System-palette colour indices the screen's text draws in, measured
      # on genuine RPG_RT under wine (cycle #242) against Nepheshel's own
      # System graphic swatches: the header prompt, an occupied slot's
      # label + number, the leader's name and the level/HP *values* all
      # carry swatch 0's white-to-blue gradient; the `LV`/`HP` labels carry
      # swatch 1's mid-blue; an empty slot's label + number carry swatch 3
      # (the same disabled swatch `Scene::Title`'s grayed Continue uses).
      TEXT_COLOR = 0
      STAT_LABEL_COLOR = 1
      DISABLED_COLOR = 3

      def initialize parent, state, mode, from_title: false
        super parent
        @game_state = state
        @mode = mode # :save or :load
        # Only the title screen's Continue fades the title BGM on load:
        # the in-map Open Load Menu (5001) shares this :load mode but must
        # not (see #confirm_selection).
        @from_title = from_title
        @skin = make_windowskin
        # One Preview (or nil for an empty slot) and title timestamp per slot,
        # read once so scrolling the list never re-touches disk.
        @slots = []
        @times = []
        (1..SLOT_COUNT).each { |slot| read_slot(slot) }
        @index = initial_index
        @top = [@index - VISIBLE_SLOTS + 1, 0].max
        @arrow_anim = 0
        @slot_windows = []
        @shown = []
        @boxes = []
        # The flat field backdrop behind everything, whichever scene pushed
        # this one -- confirmed against genuine RPG_RT under wine (cycle
        # #242): reached from the title's Continue, the 8px strips between
        # the header and the first box and under the third box are the
        # same flat System-graphic colour the field menu's gaps show
        # ((16,117,99) on the 16-bit reference display, the colour
        # `#build_field_background`'s stretched chip already produces for
        # Scene::Menu), not the title picture. This screen used to draw no
        # backdrop of its own, so the title picture showed through both
        # strips when opened from the title.
        @background = build_field_background(@skin)
        build_header_window
        build_slot_windows
        build_arrow_sprites
      end

      # The override of the state being saved (nil on a load screen opened
      # without one), held in @game_state so @state stays a Game::State
      # (Base#state_system_se).
      def state_system_se(slot)
        @game_state && @game_state.respond_to?(:system_sfx) ? @game_state.system_sfx[slot] : nil
      end

      def dispose
        @background.dispose if @background
        @header_window.dispose if @header_window
        @slot_windows.each(&:dispose)
        @boxes.each(&:dispose)
        @up_arrow.dispose if @up_arrow
        @down_arrow.dispose if @down_arrow
      end

      def update
        # Every live window needs its own #update called every frame to
        # advance its selection-cursor blink (RPG2k::Window#update) -- this
        # scene never called it at all, the same gap Scene::Menu's own
        # #update had (see its own citation).
        @header_window.update if @header_window
        @slot_windows.each { |w| w.update }
        tick_arrows

        if Input.trigger?(Input::B)
          play_system_se(SFX_CANCEL)
          parent.pop
        # Holding Down/Up auto-repeats the cursor after the initial delay, not
        # just a single step per tap -- `Input.repeat?`'s own timing (this
        # build's own `mruby-rgss/mrblib/lib.rb`) is independently measured
        # against the genuine RPG_RT.exe under wine, the same title/menu-
        # cursor timing every other list here gets wired the same way. This
        # list hand-rolls its own selection/scroll index rather than sharing
        # a generic list-cursor helper with item/skill/message lists, so it
        # needed that `|| #repeat?` wiring added by hand too.
        #
        # This list never wraps past the first/last slot at all, on a tap or a
        # held key alike -- independently confirmed against a genuine
        # RPG_RT.exe under wine (cycle #127): from the file-select screen's
        # opening cursor (File 1), a single Up tap left the captured frame
        # unchanged (still File 1, no scroll); walking Down to File 15 (the
        # last of MAX_SAVE_SLOTS) and tapping Down once more likewise left the
        # frame unchanged, as did a full ~1.5s hold of Down there and of Up
        # back at File 1. This replaces an earlier claim -- cited only to a
        # reference implementation's own update loop (wrapping
        # unconditionally on a fresh trigger, gated on staying below the max
        # index only on a bare repeat) -- that a fresh tap
        # wraps around while a held key stops at the boundary; real RPG_RT
        # does neither, matching this list's own siblings instead (e.g.
        # `Scene::ItemMenu#move_item_cursor`'s identical bounded, no-wrap
        # `return if target < 0 || target >= size`).
        elsif Input.trigger?(Input::DOWN) || Input.repeat?(Input::DOWN)
          move_selection(1)
        elsif Input.trigger?(Input::UP) || Input.repeat?(Input::UP)
          move_selection(-1)
        elsif Input.trigger?(Input::C)
          confirm_selection
        end
      end

      private

      # RPG_RT opens this screen with the cursor already on whichever slot
      # was saved most recently, not always slot 1 -- independently
      # confirmed against a genuine RPG_RT.exe under wine (cycle #123), not
      # just a reference implementation's source, whose `index =
      # latest_slot; ...` shape this was originally, and
      # still correctly, ported from. Two title-only `Save<N>.lsd` siblings
      # written directly into Nepheshel's game dir, differing only in chunk
      # 100 field 1 (`title.timestamp`): with slot 2 given the larger value,
      # a fresh RPG_RT.exe boot -> Continue landed the cursor on File 2, not
      # File 1; swapping which slot carried the larger timestamp swapped
      # which slot the cursor landed on too (File 1 the second time) --
      # ruling out "just the highest-numbered occupied slot" as an
      # alternative explanation for the first result. `Game::State#to_lsd`
      # already writes that exact field into each slot's exported
      # `Save<N>.lsd` sibling (`title[1] = timestamp.to_f`, defaulting to
      # the real save-time "now") -- reading it back here is the same
      # genuine on-disk field RPG_RT itself reads, not a filesystem-mtime
      # proxy.
      def initial_index
        best = 0
        best_time = nil
        (1..SLOT_COUNT).each do |slot|
          ts = @times[slot - 1]
          next unless ts && (best_time.nil? || ts > best_time)
          best_time = ts
          best = slot - 1
        end
        best
      end

      # Slot `slot`'s box content and timestamp, from its title chunk. A slot
      # with no `.lsd`, an unreadable one, or one whose title chunk is short of
      # a drawn field takes the full #load_save_state lookup instead.
      def read_slot(slot)
        title = slot_title(slot)
        @times << (title ? title[:timestamp] : nil) # double-field: only compared with the other slots' times
        preview = title ? Preview.of_title(title, Game.rpg2003_database?(@db)) : nil
        @slots << (preview || Preview.of_state(parent.load_save_state(slot), MAX_SLOT_FACES))
      end

      # A slot's title chunk (see LCF::SaveData.title), nil for a slot with no
      # `.lsd`, an unreadable one, or one with no title chunk at all (the same
      # defensive shape `RPG2k#load_save_state` uses for this exact file).
      def slot_title(slot)
        path = parent.lsd_path(slot)
        return nil unless path && File.exist?(path)
        # Closed here, not by the GC: a slot list of saves can outnumber the
        # files a port keeps open (the Wio's eight).
        File.open(path, "rb") { |f| LCF::SaveData.title(f) }
      rescue StandardError => e
        $stderr.puts "[RPG2k] save slot #{slot} title unreadable: #{e.class}: #{e.message}"
        nil
      end

      # Move the slot cursor by `delta`, clamped at the first/last slot -- see
      # #update's own citation for why this never wraps, on a tap or a held
      # key alike.

      def move_selection(delta)
        target = @index + delta
        return if target < 0 || target >= SLOT_COUNT
        @index = target
        @top = @index if @index < @top
        @top = @index - VISIBLE_SLOTS + 1 if @index >= @top + VISIBLE_SLOTS
        refresh_slot_windows
        refresh_arrows
        play_system_se(SFX_CURSOR)
      end

      # A :save confirm pops straight back to the menu the same frame, with
      # no feedback of any kind -- this was previously cited only to a
      # reference implementation's own save-confirm handling, mislabeled at
      # the time as "RPG_RT's own live source." Independently confirmed
      # (cycle #126, 2026-08-23)
      # against a genuine RPG_RT.exe under wine: with Change Save Access
      # forced on (a save's own system chunk field 123, edited directly --
      # the same class of scratch edit already established for switches),
      # opening the field menu's Save command, picking the already-occupied
      # File 1 and pressing Decision closed the file-select screen and
      # returned to the command list with no window/message of any kind in
      # between -- the very next captured frame already shows the plain
      # command list, and `Save01.lsd` on disk changed size and content in
      # that same step, confirming the save genuinely happened rather than
      # silently failing. There is no "Save failed."/"Game saved." path in
      # real RPG_RT at all -- a save pops back exactly the same way whether
      # or not the write actually succeeds.
      def confirm_selection
        slot = @index + 1
        case @mode
        when :save
          play_system_se(SFX_DECISION)
          parent.save_game(@game_state, slot)
          parent.pop
        when :load
          # An empty slot has nothing to resume -- refused (Buzzer), like the
          # selection key on a title screen Continue with no save at all
          # (Scene::Title#update).
          if @slots[@index]
            # Title Continue fades the BGM over 800ms before resuming,
            # matching New Game and the headless --rpg2k_continue path
            # (ported from a reference implementation, not independently
            # confirmed against genuine RPG_RT under wine); an in-map
            # Open Load Menu load must not fade, hence @from_title.
            Audio.bgm_fade(800) if @from_title
            play_system_se(SFX_DECISION)
            parent.continue_game(slot)
          else
            play_system_se(SFX_BUZZER)
          end
        end
      end

      # Tick the blink phase every frame (RPG_RT's own arrows keep animating
      # even while, say, this screen's save-result message is up, per a
      # reference implementation's own arrow-update logic -- NOT
      # independently confirmed against genuine RPG_RT under wine -- there
      # is nothing in it that gates the
      # blink on anything besides whether more slots are hidden) and refresh
      # visibility from it.
      def tick_arrows
        return unless @up_arrow
        @arrow_anim = (@arrow_anim + 1) % (ARROW_BLINK_FRAMES * 2)
        refresh_arrows
      end

      # An arrow shows only while blinking "on" *and* there is a slot hidden
      # in that direction -- `@top > 0` for up, and for down: whether the
      # viewport's last visible row (`@top + VISIBLE_SLOTS - 1`) is still
      # short of the last real slot (`SLOT_COUNT - 1`), i.e. `@top <
      # SLOT_COUNT - VISIBLE_SLOTS`. Confirmed against genuine RPG_RT under
      # wine (cycle #242): with the cursor on File 1 only the down arrow was
      # on screen, on File 10 (Files 8-10 showing) both were, and on File 15
      # only the up arrow was.
      def refresh_arrows
        return unless @up_arrow
        blink_on = @arrow_anim < ARROW_BLINK_FRAMES
        @up_arrow.visible = blink_on && @top > 0
        @down_arrow.visible = blink_on && @top < SLOT_COUNT - VISIBLE_SLOTS
      end

      # Two independent sprites (not part of any one slot's own Window),
      # pinned to the top and bottom edge of the whole slot viewport and
      # centred horizontally -- see the class comment above VISIBLE_SLOTS.
      def build_arrow_sprites
        @up_arrow = build_arrow_sprite(UP_ARROW_SRC_Y)
        @up_arrow.y = HEADER_H
        @down_arrow = build_arrow_sprite(DOWN_ARROW_SRC_Y)
        @down_arrow.y = SCREEN_H - ARROW_H
        refresh_arrows
      end


      def build_arrow_sprite(src_y)
        sprite = Sprite.new
        sprite.z = 450
        sprite.x = (SCREEN_W - ARROW_W) / 2
        bmp = Bitmap.new(ARROW_W, ARROW_H)
        bmp._defer # one blit of the windowskin, kept as a draw (DEFERRED_BITMAP)
        if @skin
          bmp.blt 0, 0, @skin, Rect.new(ARROW_SRC_X, src_y, ARROW_W, ARROW_H)
        else
          draw_arrow_fallback(bmp, src_y == UP_ARROW_SRC_Y)
        end
        sprite.bitmap = bmp
        sprite.visible = false
        sprite
      end

      # No windowskin to take the arrow art from -- a small solid triangle,
      # mirroring Window#draw_arrow_fallback's own shape (narrowing toward
      # the point) but in either direction, since this screen needs both.
      def draw_arrow_fallback(bmp, pointing_up)
        color = Color.new(232, 232, 248, 255)
        ARROW_H.times do |row|
          r = pointing_up ? ARROW_H - 1 - row : row
          w = ARROW_W - r * 2
          next if w <= 0
          bmp.fill_rect r, row, w, 1, color
        end
      end

      # The header prompt (`term.load_file_select` / `save_file_select`)
      # draws through the same windowskin-blended system text as every
      # slot line, in swatch 0 -- confirmed against genuine RPG_RT under
      # wine (cycle #242): its glyph pixels carry the identical
      # white-to-blue gradient and one-pixel shadow the leader-name line
      # does. This screen used to draw it flat white via `draw_text`.
      def build_header_window
        @header_window = Window.new(0, 0, SCREEN_W, HEADER_H)
        @header_window.z = 400
        @header_window.windowskin = @skin
        inner_w = SCREEN_W - Window::BORDER * 2
        c = contents_bitmap(inner_w, LINE_H)
        header = @mode == :save ? term(:save_file_select) :
                                   term(:load_file_select)
        draw_system_text c, 0, 0, inner_w, LINE_H, header, @skin, TEXT_COLOR
        @header_window.contents = c
      end

      def build_slot_windows
        VISIBLE_SLOTS.times do |i|
          w = Window.new(0, SLOT_TOP + i * SLOT_BOX_H, SCREEN_W, SLOT_BOX_H)
          w.z = 400
          w.windowskin = @skin
          w.owns_contents = false # the boxes move between windows and are disposed by this scene
          @slot_windows << w
        end
        refresh_slot_windows
      end

      # Show every visible slot box for the current scroll offset (`@top`) and
      # put the cursor on the selected one -- called whenever the selection
      # moves. A box's contents depend only on its slot, so one already drawn
      # for the previous offset is reused, and the ones scrolled out are
      # disposed rather than left to the GC.
      def refresh_slot_windows
        inner_w = SCREEN_W - Window::BORDER * 2
        shown = (0...VISIBLE_SLOTS).map { |i| @top + i }
        boxes = shown.map do |slot_index|
          at = @shown.index(slot_index)
          at ? @boxes[at] : draw_slot_box(inner_w, slot_index)
        end
        @boxes.each { |b| b.dispose unless boxes.include?(b) }
        @slot_windows.each_with_index do |win, i|
          win.contents = boxes[i] unless boxes[i].equal?(win.contents)
          # A fixed-width cursor over the label line (see LABEL_W), the same
          # 63px whether the slot number has one digit or two.
          win.cursor_rect = if shown[i] == @index
                               Rect.new(0, 0, LABEL_W, LINE_H)
                             else
                               Rect.new(0, 0, 0, 0)
                             end
        end
        @shown = shown
        @boxes = boxes
      end

      # A slot's label line: the `term.file` word from contents x=0 and the
      # 1-based slot number right-aligned to `LABEL_W`, both in `color` --
      # two separate draws, not one "File N" string, since the measured
      # number column (see LABEL_W) is not where any space-separated string
      # would put it.

      def draw_slot_label(c, slot_index, color)
        draw_system_text c, 0, 0, LABEL_W, LINE_H, term(:file), @skin, color
        draw_system_text c, 0, 0, LABEL_W, LINE_H, (slot_index + 1).to_s, @skin, color, 2
      end

      # `slot_index`'s box: the file label always, and -- when the slot holds
      # a save -- the leader's name and level+HP beneath it, plus up to four
      # party face thumbnails along the right edge (`#draw_slot_faces`,
      # reading the same title-chunk FaceSet data `Game::State#to_lsd`
      # already exports -- see docs/TODO.md). Confirmed against genuine
      # RPG_RT under wine: an empty slot shows only the label (no
      # placeholder text at all), and an occupied one shows neither gold nor
      # the current map, and HP with no `/max`, unlike this screen's own
      # previous single-list-window layout.
      #
      # Every line renders through `#draw_system_text` (the windowskin
      # system-colour swatch blend, with RPG_RT's own one-pixel shadow),
      # not a flat `draw_text` -- confirmed against genuine RPG_RT under
      # wine (cycle #242, see TEXT_COLOR/STAT_LABEL_COLOR/DISABLED_COLOR
      # for the per-element swatches measured): every text element in the
      # box carries a windowskin swatch's gradient and the one-pixel
      # shadow, never a raw colour, with an empty slot's label (number
      # included) taking the disabled swatch 3 -- the same disabled-swatch
      # convention `Scene::Title`'s own Continue entry already reads (see
      # docs/TODO.md). This screen used to draw every line flat white
      # regardless of a windowskin's own palette *or* whether the slot was
      # empty, so an empty slot's "File N" label never read as dimmed/
      # disabled the way a genuine RPG_RT save screen's does, and an
      # occupied slot's name/level/HP never took the windowskin's shading
      # at all.
      def draw_slot_box(inner_w, slot_index)
        c = contents_bitmap(inner_w, LINE_H * SLOT_LINES)
        pv = @slots[slot_index]
        draw_slot_label c, slot_index, pv ? TEXT_COLOR : DISABLED_COLOR
        if pv
          draw_system_text c, 0, LINE_H, inner_w, LINE_H, pv.name, @skin, TEXT_COLOR
          draw_level_hp(c, LINE_H * 2, pv.level, pv.hp, pv.rpg2003)
          draw_slot_faces(c, inner_w, pv)
        end
        c
      end

      # The level/HP line at RPG_RT's own fixed contents columns (see
      # LEVEL_LABEL_X/LEVEL_X/HP_LABEL_X/HP_X for the measurement), not
      # proportioned to the label text: four separate draws, the `LV`/`HP`
      # labels in swatch 1 and each number space-padded to a fixed width
      # (2 characters for the level, 3 for the HP) in swatch 0 -- so a
      # level 9 vs. 99 leader never shifts where "HP" sits on screen, unlike
      # a single interpolated string with a literal gap between the two
      # halves. The columns, the right-alignment of both numbers and the
      # two swatches are confirmed against genuine RPG_RT under wine (cycle
      # #242, RPG2000 only); the 4-character HP field for RPG2003 is the one
      # part still taken from a reference implementation's own slot-drawing
      # path, NOT independently confirmed -- no RPG2003 test-bed was driven.
      def draw_level_hp(c, y, level, hp, rpg2003)
        lvl_label = fixed_width_term(:level_short)
        hp_label = fixed_width_term(:hp_short)
        draw_system_text c, LEVEL_LABEL_X, y, c.width - LEVEL_LABEL_X, LINE_H, lvl_label,
                         @skin, STAT_LABEL_COLOR
        draw_system_text c, LEVEL_X, y, c.width - LEVEL_X, LINE_H, level.to_s.rjust(2),
                         @skin, TEXT_COLOR
        draw_system_text c, HP_LABEL_X, y, c.width - HP_LABEL_X, LINE_H, hp_label,
                         @skin, STAT_LABEL_COLOR
        draw_system_text c, HP_X, y, c.width - HP_X, LINE_H, hp.to_s.rjust(rpg2003 ? 4 : 3),
                         @skin, TEXT_COLOR
      end

      # Clamp a database term string to exactly 2 characters, space-padded
      # if shorter -- ported from a reference implementation's own
      # fixed-width term handling, NOT independently confirmed against
      # genuine RPG_RT under wine.
      def fixed_width_term(name)
        s = term(name)
        s.length > 2 ? s[0...2] : s.ljust(2)
      end

      # Up to `MAX_SLOT_FACES` party face thumbnails, right-anchored within
      # the slot box, at the same 56px pitch in seat order, flush against the
      # box's own right edge -- the last face's right edge lands exactly on
      # `inner_w`, with no trailing 56-48=8px gap past it (unlike the gap
      # between each pair of faces). Confirmed against a genuine RPG_RT.exe
      # under wine: a synthetic save's four same-sheet faces measured at
      # x=96/152/208/264 on the real screen, landing the fourth face's right
      # edge (264+48) exactly on this screen's own 312 = 320-8 content
      # boundary -- `inner_w - MAX_SLOT_FACES * FACE_SPACING` (this file's
      # prior formula) instead reserved a phantom fifth gap after the last
      # face, measurably landing the whole row 8px too far left (x=88 instead
      # of 96, confirmed against our own engine's screenshot of the same
      # save before this fix).
      #
      # The real screen also draws this row from the save's own title-chunk
      # snapshot (`Game::State#preview_faces`, see its own citation), not
      # from whatever the slot's party/actor data says -- so that is tried
      # first, falling back to deriving from the live party's own members
      # (`actors[0..3]`, the same per-member order `Game::State#to_lsd`
      # writes the snapshot in) only when a state never carried one (a state built
      # directly, not loaded from a save). A blank name -- no FaceSet set, or a snapshot slot the
      # save left empty -- simply leaves that slot empty, matching
      # `#draw_message_face`'s own "blank name -> no face" rule
      # (`Scene::Map#load_face_bitmap`).

      def draw_slot_faces(c, inner_w, pv)
        pairs = pv.faces
        start_x = inner_w - ((MAX_SLOT_FACES - 1) * FACE_SPACING + FACE_SIZE)
        pairs.first(MAX_SLOT_FACES).each_with_index do |(name, index), i|
          next if name.nil? || name.empty?
          sheet = load_face_bitmap(name)
          next unless sheet
          cell = build_face_cell(sheet, index || 0)
          c.blt start_x + i * FACE_SPACING, 0, cell, Rect.new(0, 0, FACE_SIZE, FACE_SIZE)
        end
      end

      # Load a FaceSet graphic by name, or nil for a missing file (the caller
      # then draws no thumbnail for that member). Mirrors
      # `Scene::Map#load_face_bitmap` exactly, including the colour-key
      # transparency every FaceSet sheet needs.
      def load_face_bitmap(name)
        Bitmap.new "FaceSet/#{name}", true
      rescue StandardError => e
        $stderr.puts "[RPG2k] face graphic '#{name}' load failed: #{e.message}"
        nil
      end

      # Crop one 48x48 cell out of a FaceSet sheet. Unlike
      # `Scene::Map#build_face_cell`, this screen never mirrors a face --
      # ported from a reference implementation's own face-drawing call for
      # the save-file screen, NOT independently confirmed against genuine
      # RPG_RT under wine: it always draws unmirrored, unlike a message
      # window's Change Face Graphic, the only place a mirror flag exists
      # in the data at all.
      def build_face_cell(sheet, index)
        src_x = (index % 4) * FACE_SIZE
        src_y = (index / 4) * FACE_SIZE
        cell = contents_bitmap(FACE_SIZE, FACE_SIZE)
        cell.blt 0, 0, sheet, Rect.new(src_x, src_y, FACE_SIZE, FACE_SIZE)
        cell
      end

    end
  end
end
