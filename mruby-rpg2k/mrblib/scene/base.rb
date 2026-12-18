class RPG2k
  module Scene
    class Base
      # `parent` is always the one real `RPG2k` runtime object -- checked
      # against every `Scene::*.new` site in the whole closed world, not
      # assumed from the name: mruby-rpg2k/mrblib/main.rb passes a bare
      # `self` (`Scene::Title.new self`, `Scene::GameOver.new(self, state)`,
      # `Scene::Map.new(self, state)`, `Scene::MapViewer.new(self, state,
      # ...)`, `Scene::ChipsetEditor.new(self, state, ...)`) from inside
      # `class RPG2k`'s own body, and every other site (scene/menu.rb,
      # scene/map.rb, scene/debug_menu.rb, scene/title.rb) forwards the
      # `@parent`/`parent` it was handed, so the same object just travels
      # one level further down. `RPG2k` itself is never subclassed anywhere
      # (grepped) and is only ever instantiated natively, by name, from
      # src/main.cxx's own two `mrb_obj_new(M, mrb_class_get(M, "RPG2k"),
      # ...)` boot paths -- so `mrb_obj_class(parent) == RPG2k` really is
      # exact, not merely "kind_of".
      # The parent is held weakly: it is the one RPG2k object, which lives as long as the game, and a scene and its parent
      # refer to each other, a cycle that reference counting does not free. WeakRef is builtin in mrbbc; the closed build and
      # the VM have the shim in weakref.rb, which holds the object.
      def initialize parent
        @parent_ref = WeakRef.new(parent)
        @db = parent.db
        @map_tree = parent.map_tree
      end
      def update ; end
      def dispose ; end

      def parent
        @parent_ref.__getobj__
      end

      attr_reader :db, :map_tree

      # Load the System/ windowskin declared in the database (nil when missing,
      # so Window falls back to a plain panel). Colour-keyed, matching the map
      # and title scenes' own loads of the same file: the skin's palette entry 0
      # is transparent, and every menu built on this would otherwise draw the
      # cursor and frame corners on opaque blocks.
      def make_windowskin
        name = @db[:system][:system_graphic]
        return nil if name.nil? || name.empty?
        Bitmap.new "System/#{name}", true
      rescue StandardError => e
        $stderr.puts "[RGSS] windowskin load failed, using plain panel: #{e.message}"
        nil
      end

      # Pixel of the System image whose colour RPG_RT paints the whole screen
      # with behind a field menu: the top-left of the 16x16 cell at (0, 32),
      # the one between the cursor blocks and the text-colour swatches.
      FIELD_BACKDROP_X = 0
      FIELD_BACKDROP_Y = 32

      # Full-screen backdrop for the field menu scenes (Menu and its Item/
      # Skill/Equip/Status sub-screens, the Enter Hero Name screen), which
      # have no map of their own behind them. RPG_RT fills the whole screen
      # with one solid colour read from the windowskin -- NOT the 32x32
      # background chip every RPG2k::Window stretches over its own interior,
      # which is what this used to stretch over the full 320x240. Measured on
      # genuine RPG_RT.exe under wine (cycle #239): both Nepheshel's main
      # menu and its New Game name prompt sit on a flat (16,117,99) teal
      # while every window interior shows the chip's blue gradient, and that
      # teal is exactly the System image's (0, 32) pixel (21,116,103) after
      # the 16-bit display's RGB565 quantisation. Given a nil skin (load
      # failed) this is a plain black sprite, matching Window's own fallback
      # panel look. z sits above the map's own tiles, characters, pictures
      # and animations (Scene::Map tops out at 250 for its picture layer) so
      # none of them show through, but below its screen-wide weather/flash/
      # fade effects (430/450/500) and the menu's own windows (400) --
      # Scene::Map is never popped while a menu sits on top of it, so all of
      # that keeps rendering regardless of scene.
      def build_field_background(skin)
        sprite = Sprite.new
        sprite.z = 300
        bmp = Bitmap.new(RPG2k::WIDTH, RPG2k::HEIGHT)
        bmp._defer # one fill, kept as a draw (DEFERRED_BITMAP)
        colour = if skin
                   skin.get_pixel(FIELD_BACKDROP_X, FIELD_BACKDROP_Y)
                 else
                   Color.new(0, 0, 0, 255)
                 end
        bmp.fill_rect 0, 0, RPG2k::WIDTH, RPG2k::HEIGHT, colour
        sprite.bitmap = bmp
        sprite
      end

      # ---- scrolling-list scroll arrows -------------------------------------
      #
      # Every RPG_RT list longer than its own box shows a pair of blinking
      # windowskin arrow cells, centred horizontally on the box's own top and
      # bottom edge, each on only while a row is hidden in that direction.
      # Four screens in this port draw them (the file-select list, the field
      # Item and Skill grids, and the in-battle Skill / Item lists), so the
      # cells, the blink and the sticky scroll rule live here rather than in
      # four private copies.
      #
      # The cells are the same System-graphic block `RPG2k::Window` already
      # blits its "waiting for input" pause arrow from: the down arrow *is*
      # the pause arrow's own cell (`Window::ARROW_SRC_Y`, y=16) and the up
      # arrow is the block one row above it (y=8).
      #
      # The 20-on/20-off blink is measured, not assumed. Independently
      # confirmed on a *list* (not just the pause arrow) against genuine
      # RPG_RT.exe under wine, cycle #249: the in-battle Skill list of a
      # 26-skill leader, burst-captured at ~55 samples/second for 12s and
      # thresholded on each arrow's own glyph rect, gave 18 rising edges
      # spanning 0.4867s..11.8211s -- a mean on-to-on period of **0.6667s**,
      # exactly the 40 frames (20 on + 20 off) at RPG_RT's confirmed 60fps
      # this constant already coded, with ~0.323s on runs and
      # ~0.332s off runs. The screen's two arrows share one phase: the up and
      # down arrows' rising edges were the *same* sample indices in that
      # burst, never offset. The field Item grid re-measured the same period
      # (0.6755s over 4 cycles, a shorter burst).
      LIST_ARROW_W = Window::ARROW_W
      LIST_ARROW_H = Window::ARROW_H
      LIST_ARROW_SRC_X = Window::ARROW_SRC_X
      LIST_UP_ARROW_SRC_Y = 8
      LIST_DOWN_ARROW_SRC_Y = Window::ARROW_SRC_Y
      LIST_ARROW_BLINK_FRAMES = Window::ARROW_BLINK_FRAMES

      # One arrow sprite at (`x`, `y`), drawn from `skin`'s `src_y` cell (or a
      # plain triangle when the project has no windowskin). Starts hidden --
      # every caller sets `visible` from its own blink/hidden-row state right
      # after building it.
      def build_list_arrow_sprite(skin, src_y, x, y, z = 450)
        sprite = Sprite.new
        sprite.z = z
        sprite.x = x
        sprite.y = y
        bmp = Bitmap.new(LIST_ARROW_W, LIST_ARROW_H)
        bmp._defer # one blit of the windowskin, kept as a draw (DEFERRED_BITMAP) like Window's pause arrow
        if skin
          bmp.blt 0, 0, skin,
                  Rect.new(LIST_ARROW_SRC_X, src_y, LIST_ARROW_W, LIST_ARROW_H)
        else
          draw_list_arrow_fallback(bmp, src_y == LIST_UP_ARROW_SRC_Y)
        end
        sprite.bitmap = bmp
        sprite.visible = false
        sprite
      end

      # No windowskin to take the arrow art from -- a small solid triangle,
      # mirroring Window#draw_arrow_fallback's own shape (narrowing toward the
      # point) but in either direction, since a list needs both.
      def draw_list_arrow_fallback(bmp, pointing_up)
        color = Color.new(232, 232, 248, 255)
        LIST_ARROW_H.times do |row|
          r = pointing_up ? LIST_ARROW_H - 1 - row : row
          w = LIST_ARROW_W - r * 2
          next if w <= 0
          bmp.fill_rect r, row, w, 1, color
        end
      end

      # A window's contents bitmap, kept as its draws (text runs, and blits
      # from their sources) rather than ARGB pixels: Bitmap#_defer,
      # DEFERRED_BITMAP in mruby-rgss/src/lib.cxx. Nothing reads it back.
      def contents_bitmap(w, h)
        bmp = Bitmap.new(w, h)
        bmp._defer
        bmp
      end

      # Window#dispose leaves the contents to the GC, which falls behind on the Wio's heap when redraws replace windows,
      # so they go with the window. Only for a window that owns its contents.
      def drop_window(win)
        return unless win
        contents = win.contents
        win.dispose
        contents.dispose if contents
      end

      # A cleared contents bitmap of w x h for `win`: its own while the size holds, else a new one (the old is disposed).
      def redraw_contents(win, w, h)
        c = win.contents
        if c && c.width == w && c.height == h
          c.clear
          return c
        end
        c.dispose if c
        contents_bitmap(w, h)
      end

      # `win` while it has this rect, else a new window in its place.
      def window_at(win, x, y, w, h, z, skin)
        return win if win && win.x == x && win.y == y && win.width == w && win.height == h
        drop_window(win)
        win = Window.new(x, y, w, h)
        win.z = z
        win.windowskin = skin
        win
      end

      # Draw `text` the way RPG_RT draws every piece of window text: a shadow
      # glyph one pixel down and right filled from the System image's shadow
      # block, then the glyph itself filled from colour `idx`'s 16x16 swatch, so
      # the text carries the windowskin's own gradient. Falls back to the flat
      # font colour when there is no windowskin (or the colour index is out of
      # range), which is all `draw_text` can do.
      def draw_system_text(bmp, x, y, w, h, text, skin, idx = 0, align = 0)
        unless skin && Game::MessagePalette.valid?(idx)
          bmp.draw_text x, y, w, h, text, align
          return
        end
        cell = Game::MessagePalette::CELL
        off = Game::MessagePalette::SHADOW_OFFSET
        shx, shy = Game::MessagePalette.shadow_origin
        bmp.blend_text x + off, y + off, w, h, text, skin, shx, shy, cell, cell,
                       align
        sx, sy = Game::MessagePalette.cell_origin(idx)
        bmp.blend_text x, y, w, h, text, skin, sx, sy, cell, cell, align
      end

      # Slice `text` down to however many leading characters fit within `w`
      # pixels of `c`'s own font metrics, dropping the rest outright -- RPG_RT
      # truncates an overlong run rather than wrapping it. Walks one character
      # (not byte) at a time so a multi-byte codepoint is never split mid-way.
      #
      # Neither `Bitmap#draw_text` nor `#blend_text` (mruby-rgss/src/lib.cxx)
      # clip to the `w`/`h` they are given -- those only ever feed centre/right
      # alignment math -- so nothing stops an overflowing run from drawing
      # straight past its own column's boundary and onto whatever sits beyond
      # it. Originally written for the message window's face-graphic margin
      # (Scene::Map#draw_message_run, where an overflowing line used to draw
      # straight over the portrait instead of stopping at the text column's own
      # edge); shared here because the battle status panel's fixed name/state/
      # HP/MP columns (Scene::Battle#battle_status_window) hit the exact same
      # gap -- an oversized name or a 3-digit HP/MP pair drawing unclipped
      # straight into its neighbour's column, rather than the neighbour's own
      # text simply overlapping it.

      def clip_text_to_width(c, text, w)
        return '' if w <= 0
        return text if c.text_size(text).width <= w
        out = ''
        text.each_char do |ch|
          candidate = out + ch
          break if c.text_size(candidate).width > w
          out = candidate
        end
        out
      end

      # Whether String#length / #[] / #chars count codepoints here. CRuby
      # (the check harnesses) always does; this project's mruby is built
      # without MRB_UTF8_STRING (see build/mruby/host/include/mrbconf.h), so
      # in the game itself they all count *bytes*, and a two-kana name is six
      # "characters" of one unrenderable byte each.
      UTF8_AWARE_STRINGS = ('あ'.length == 1)

      # `str` split into one string per UTF-8 codepoint, on either kind of
      # string. Written for the Enter Hero Name field, whose per-slot drawing
      # and six-kana limit both went wrong natively (the seeded リト drew as
      # an empty field with its cursor past the last slot) while the CRuby
      # harness, whose strings are UTF-8 aware, saw every glyph -- exactly
      # the mruby/CRuby divergence docs/AGENTS.md warns the harnesses cannot
      # see. Any per-character walk over game text belongs here, not on
      # String#length/#[] directly.
      def utf8_chars(str)
        UTF8_AWARE_STRINGS ? str.chars : utf8_chars_bytewise(str)
      end

      # The byte-walking half of #utf8_chars: the lead byte of each UTF-8
      # sequence says how many bytes follow it. `str[i, n]` is a byte range
      # on a byte-counted string (mruby here, or a CRuby binary string, which
      # is how the harness exercises this branch).
      def utf8_chars_bytewise(str)
        out = []
        i = 0
        while i < str.length
          b = str.getbyte(i)
          n = b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4
          out << str[i...(i + n)]
          i += n
        end
        out
      end

      # The condition a battler carrying `states` shows, as [text, palette colour
      # index]: the significant state's name in its own colour, or the database's
      # "normal" term when there is none. A state the database does not name
      # falls back to its id, so an unnamed one still reads as *something* rather
      # than silently as normal.
      #
      # The single place the state table's display side is read, so the battle
      # status panel (which lays its own columns out and needs the pieces) and
      # the field windows (which draw straight) cannot drift apart.
      # The database's status-condition table (the `situation` array), or nil for
      # a scene built on a fixture database that has none.
      def state_table
        LCF.field(db, :situation)
      end

      def state_display(states)
        table = state_table
        id = Game::States.significant(states, table)
        return [normal_status_term, 0] unless id
        [Game::States.name(id, table) || "state #{id}",
         Game::States.color(id, table)]
      end

      # Draw an actor's condition, the same field-window fixture every
      # database-driven scene shows it in -- the menu party list, the item /
      # skill target list and the status screen. Ported from a reference
      # implementation's source, NOT independently confirmed against
      # genuine RPG_RT under wine.
      def draw_actor_state(bmp, actor, x, y, w, h, skin, align = 0)
        text, color = state_display(actor.states)
        draw_system_text bmp, x, y, w, h, text, skin, color, align
      end

      # The palette colour index an actor's live HP/SP figure draws in --
      # ported verbatim from a reference implementation's live font-color
      # routine, NOT independently confirmed against genuine RPG_RT under
      # wine -- the shared routine behind drawing an actor's HP/SP:
      # knockout gray (5) at exactly 0 with `can_knockout` set
      # (HP only -- the SP path always passes false, so SP never shows this
      # colour even at 0), else critical red/orange (4) at or below a quarter
      # of `max`, else the ordinary default (0). These are `\c[n]`-style
      # system-palette indices, the same ones #state_display already returns
      # for a status condition's own name.

      def value_font_color(have, max, can_knockout)
        return 5 if can_knockout && have == 0
        return 4 if max && max > 0 && have <= max / 4
        0
      end

      # One "LABEL cur/max" run starting at `x`: `label` and the `/max` suffix
      # draw in the default palette colour, `cur` alone through
      # #value_font_color (`can_knockout` true only for HP, matching
      # `DrawActorHp`'s own call -- `DrawActorSp` never passes it). Returns the
      # x position just past the drawn run, so a caller can chain another stat
      # after it. Shared by every screen that shows a party member's live HP/MP
      # figures next to their max as flowing (not fixed-column) text -- the
      # field Status screen originally had this to itself; promoted here
      # (cycle #205) so the main menu's own party list and the Item/Skill
      # target-actor lists pick up the identical recolouring instead of each
      # carrying a private copy or, as before, none at all. The battle status
      # panel's `#draw_battle_stat_segment` (Scene::Battle) stays a separate,
      # not-shared implementation since its fixed-width columns need the
      # `#clip_text_to_width` treatment this flowing-text version does not.

      def draw_stat_segment(c, x, y, w, h, label, cur, max, can_knockout, skin)
        draw_system_text c, x, y, w - x, h, label, skin
        x += c.text_size(label).width
        color = value_font_color(cur, max, can_knockout)
        cur_s = cur.to_s
        draw_system_text c, x, y, w - x, h, cur_s, skin, color
        x += c.text_size(cur_s).width
        rest = "/#{max}"
        draw_system_text c, x, y, w - x, h, rest, skin
        x + c.text_size(rest).width
      end

      # The database's word for "no condition" (RPG_RT shows it rather than
      # leaving the column blank). Empty when the database leaves it unset --
      # genuine RPG_RT draws that blank too, it never substitutes English.
      def normal_status_term
        term(:normal_status)
      end

      # `db.term.<name>` as-is, or '' when the field doesn't exist or the
      # scene is built on a fixture database that carries no term table at
      # all -- genuine RPG_RT draws a blank database term blank, it never
      # substitutes English. Shared by every scene that draws vocabulary the
      # database lets a project rename (menu commands, stat abbreviations,
      # equipment slots, ...).
      def term(name)
        t = LCF.field(db, :term)
        s = t && LCF.field?(t, name) ? t[name] : nil
        s.to_s
      end

      # RPG2000 system-sound slots (Change System SFX / 10670 stores overrides by
      # these indices; the same order backs the database defaults). Shared by
      # every scene that can play a system SE: Scene::Map (message choices,
      # Change System SFX, the battle-related slots) and the field menu screens
      # (Menu and its Item/Skill/Equip/Status/SaveLoad sub-screens).
      SFX_CURSOR = 0
      SFX_DECISION = 1
      SFX_CANCEL = 2
      SFX_BUZZER = 3
      # The slots keep the database's own order (System fields 41..52), so slot 4
      # is Battle Start and slot 5 Escape — the sound RPG_RT plays when someone
      # runs from a fight (Force Flee, 1006).
      SFX_BATTLE = 4
      SFX_ESCAPE = 5
      # The rest of that same run of fields (47..52): the per-hit sounds a fight
      # itself plays. Slot numbers keep counting up through the database's own
      # field order (field - 41) even for the one left unplayed below, since a
      # Change System SFX command's slot argument is that same raw index and has
      # to land on the right entry whichever slot it names -- skipping a number
      # here would silently mis-target every slot after it.
      SFX_ENEMY_ATTACK = 6
      SFX_ENEMY_DAMAGE = 7
      SFX_ACTOR_DAMAGE = 8
      SFX_DODGE = 9
      SFX_ENEMY_DEATH = 10
      SFX_ITEM = 11
      DB_SE_FIELD = { SFX_CURSOR => :cursor_se, SFX_DECISION => :decision_se,
                      SFX_CANCEL => :cancel_se, SFX_BUZZER => :buzzer_se,
                      SFX_BATTLE => :battle_se, SFX_ESCAPE => :escape_se,
                      SFX_ENEMY_ATTACK => :enemy_attack_se,
                      SFX_ENEMY_DAMAGE => :enemy_damaged_se,
                      SFX_ACTOR_DAMAGE => :actor_damaged_se,
                      SFX_DODGE => :dodge_se, SFX_ENEMY_DEATH => :enemy_death_se,
                      SFX_ITEM => :item_se }.freeze
      # `enemy_attack_se` (slot 6) is played from
      # Scene::Map#play_battle_action_se, gated on Battle#deal_attack's
      # `attacker_ally: false` (an enemy's own plain Attack, never a
      # skill/item hit -- a reference implementation's own battle-algorithm
      # code returns this SE only for an enemy source, and only for the
      # normal attack algorithm). Ported from a reference implementation's
      # source, NOT independently confirmed against genuine RPG_RT under
      # wine: its action-usage step plays the start SE before the action's
      # animation and execution steps -- the very start of the action,
      # before any sprite swing or hit/miss/damage resolution -- and, for a
      # repeated (dual-attack) action, its action-finished step re-enters at
      # the execute step rather than usage, so it plays once per action, not
      # once per swing (mirrored here by nilling `attacker_ally` on the dual
      # attack's second entry, see #enemy_basic_action).
      #
      # This build's round has no separate wind-up beat to hang that lead-in
      # on -- a plain attack still resolves hit/miss/damage in the one step
      # that builds the log entry -- so the SE plays at the top of
      # #play_battle_action_se for that entry, ahead of the dodge/damage/
      # death cues the same call already fires for it. That collapses
      # RPG_RT's swing-then-impact gap to nothing, but keeps the one thing
      # that gap is *for*: the attack cue is heard before, never alongside
      # or after, the resolution it precedes.

      # Play a system sound effect by slot, preferring a Change System SFX
      # override held on the game state and falling back to the database's own
      # sound. A no-op when neither names a file (or no audio backend is present),
      # or when this scene has no `@state` at all (a bare fixture instance built
      # without one, e.g. some host test harnesses).
      def play_system_se(slot)
        se = system_se(slot)
        return unless se
        Audio.se_play se[:name], se[:volume] || 100, se[:tempo] || 100,
                      se[:balance] || 50
      rescue StandardError => e
        $stderr.puts "[RPG2k] system SE '#{slot}' playback failed: #{e.message}"
      end

      # The audio for a system slot as { name:, volume:, tempo:, balance: } —
      # the state override (set by Change System SFX) first, then the
      # database default for that slot, or nil when neither names a file.
      def system_se(slot)
        ov = state_system_se(slot)
        return ov if ov && ov[:name] && !ov[:name].empty?
        db_system_se(slot)
      end

      # The Change System SFX override for a slot. Title, GameOver and SaveLoad
      # keep no @state and override this, so @state is read only on scenes whose
      # #initialize always stores a Game::State (its declaration has no `?`).
      def state_system_se(slot)
        @state && @state.respond_to?(:system_sfx) ? @state.system_sfx[slot] : nil
      end

      def db_system_se(slot)
        field = DB_SE_FIELD[slot]
        return nil unless field && LCF.field?(db[:system], field)
        se = db[:system][field]
        name = LCF.field(se, :file)
        # Ported from a reference implementation's actual C++ source, NOT
        # independently confirmed against genuine RPG_RT under wine
        # (matching the identical, already-disclosed convention
        # `Interpreter#play_audio` carries for the Play SE/Play BGM event
        # commands, see there): treats blank *and* the literal "(OFF)"
        # sentinel identically as "nothing to play."
        return nil if name.nil? || name.empty? || name == '(OFF)'
        # balance (cycle #221): the database's own SE struct carries it (LCF
        # schema field 5, the same field id `#do_change_system_sfx`'s own
        # override hash already tracks below), but this DB-default path never
        # read it at all until now -- see #play_system_se's own citation.
        { name: name, volume: (LCF.field(se, :volume, 100)),
          tempo: (LCF.field(se, :pitch, 100)),
          balance: (LCF.field(se, :balance, 50)) }
      end

      # Plays a battle_anime row's own sound effect -- ported from
      # a reference implementation's actual C++ source, NOT independently
      # confirmed against genuine RPG_RT under wine: it walks the
      # animation's own `timings` and plays only the *first* one with a
      # real SE, then returns; it never plays every timing's SE, and never
      # draws the animation itself (no Show Battle Animation flash/shake/
      # sprite here -- this is the field item/skill success cue, which real
      # RPG_RT plays as sound only). A no-op for a nil/dangling animation
      # id, an animation with no timings, or (mirroring
      # `#play_skill_sound_effect`'s own simpler convention elsewhere in
      # this codebase) every timing's SE being blank -- or, per that
      # reference implementation's own stop-sound-filename guard, the
      # literal "(OFF)" sentinel, which is not a blank string but liblcf's
      # own "no sound set"
      # default: a timing left at that default is skipped exactly like a
      # blank one, so the scan correctly falls through to a *later* timing's
      # genuine sound instead of trying (and failing) to play a file
      # literally named "(OFF)".
      def play_animation_se(anim_id)
        return unless anim_id
        table = LCF.field(db, :battle_anime)
        anim = table && table[anim_id]
        return unless anim && anim[:timings]
        anim[:timings].each do |_id, t|
          se = LCF.field(t, :se)
          name = se && se[:file]
          next if name.nil? || name.empty? || name == '(OFF)'
          Audio.se_play name, se[:volume], se[:pitch], se[:balance]
          return
        end
      rescue StandardError => e
        $stderr.puts "[RPG2k] animation ##{anim_id} SE playback failed: #{e.message}"
      end
    end

    # Adapter that exposes the running map to the movement engine
    # (Game::MoveRoute / Game::MoveType). It bridges their small `world` protocol
    # — passability, hero position, switch and sound side effects, randomness —
    # onto the owning Scene::Map and its Game::State.
    class MapWorld
      # Same two proven argument classes as VehicleWorld's own annotation
      # below, and for the same reason: the only construction site in the
      # whole closed world is Scene::Map#map_world's `MapWorld.new(self, @rng)`
      # (mruby-rpg2k/mrblib/scene/map.rb), where `@rng` is the
      # `Game::Rng.new(0x2000)` that #initialize builds, and `self` is inside
      # `class RPG2k; module Scene; class Map` -- which nothing in this
      # codebase subclasses (grepped). The adapter is built per use, not stored.
      def initialize(scene, rng)
        @scene = scene
        @rng = rng
      end

      def passable?(character, dir)
        @scene.char_passable?(character, dir)
      end

      # Whether a jump may land on (x, y) — only the destination is tested, the
      # tiles crossed on the way are not (see Game::MoveRoute#do_jump).
      def can_land?(character, x, y)
        @scene.char_can_land?(character, x, y)
      end

      def hero_position
        s = @scene.state
        [s.x, s.y]
      end

      # Whether `character` is on screen (plus a two-tile margin) -- gates
      # Move Type Approach/Away from Player's own randomness, see
      # Scene::Map#char_in_sight?'s own citation. Only ever asked of a map
      # event/the hero, never a vehicle -- Approach/Away is not a valid
      # Move Type for a vehicle's own Set Move Route, so VehicleWorld below
      # needs no counterpart.
      def in_sight?(character)
        @scene.char_in_sight?(character)
      end

      def set_switch(id, on)
        @scene.state.switches[id] = on
      end

      # Ported from a reference implementation's actual C++ source, NOT
      # independently confirmed against genuine RPG_RT under wine: a Move
      # Route "Play SE" sub-command skips playback for either of two
      # sentinel strings, not just a blank name: "(OFF)" (liblcf's own "no
      # sound set" default) and "(Brak)" (Polish for "missing" -- a legacy
      # artifact unique to this one command in the whole reference
      # codebase, found nowhere else in it).
      # `balance` (cycle #221) was accepted and immediately discarded here
      # (a `_balance` parameter) until RGSS::Audio.se_play grew a native pan
      # argument to forward it to -- see that method's own doc comment.
      def play_sound(name, volume, tempo, balance)
        return if name.nil? || name.empty? || name == '(OFF)' || name == '(Brak)'
        RGSS::Audio.se_play(name, volume, tempo, balance)
      rescue StandardError => e
        $stderr.puts "[RPG2k] event SE '#{name}' playback failed: #{e.message}"
        nil
      end

      def random(n)
        @rng.random(n)
      end
    end

    # The same `world` protocol as MapWorld, for a Move Event / Set Move Route
    # driving a vehicle (boat/ship/airship) rather than the hero or a map
    # event. Passability routes through Scene::Map#vehicle_passable? (terrain
    # boat_pass/ship_pass/airship_pass plus the vehicle-specific Through-Mode
    # event-blocking rule) instead of the hero's on-foot #char_passable? —
    # the only difference from MapWorld.
    class VehicleWorld
      def initialize(scene, rng, type)
        @scene = scene
        @rng = rng
        @type = type
      end

      def passable?(character, dir)
        @scene.vehicle_char_passable?(character, dir, @type)
      end

      def can_land?(character, x, y)
        @scene.vehicle_char_can_land?(character, x, y, @type)
      end

      def hero_position
        s = @scene.state
        [s.x, s.y]
      end

      def set_switch(id, on)
        @scene.state.switches[id] = on
      end

      # Ported from a reference implementation's actual C++ source, NOT
      # independently confirmed against genuine RPG_RT under wine: a Move
      # Route "Play SE" sub-command skips playback for either of two
      # sentinel strings, not just a blank name: "(OFF)" (liblcf's own "no
      # sound set" default) and "(Brak)" (Polish for "missing" -- a legacy
      # artifact unique to this one command in the whole reference
      # codebase, found nowhere else in it).
      # `balance` (cycle #221) was accepted and immediately discarded here
      # (a `_balance` parameter) until RGSS::Audio.se_play grew a native pan
      # argument to forward it to -- see that method's own doc comment.
      def play_sound(name, volume, tempo, balance)
        return if name.nil? || name.empty? || name == '(OFF)' || name == '(Brak)'
        RGSS::Audio.se_play(name, volume, tempo, balance)
      rescue StandardError => e
        $stderr.puts "[RPG2k] event SE '#{name}' playback failed: #{e.message}"
        nil
      end

      def random(n)
        @rng.random(n)
      end
    end

    # Resolves the command list a Call Event refers to. Common events are looked
    # up by id; a map event's page is fetched from the loaded map unit (best
    # effort — the page index follows the LCF page numbering).
    class EventResolver
      def initialize(common_by_id, map_events)
        @common = common_by_id || {}
        @map_events = map_events || {}
      end

      # `@common[id]` is a Game::CommonEvent.load record, whose #commands
      # decodes its list on first use (LAZY_COMMON_EVENTS). With
      # RPG2K_EAGER_COMMON_EVENTS a CALLED-only one has none yet and keeps
      # its row in `lcf_chunk`, decoded and kept here on first resolution.
      def common_event_commands(id)
        entry = @common[id]
        return nil unless entry
        entry.commands ||= entry.lcf_chunk && entry.lcf_chunk[:event]
      end

      def map_event_commands(id, page_index)
        ev = @map_events[id]
        return nil unless ev
        pages = ev[:pages]
        return nil unless pages
        page = pages[page_index]
        page && page[:event_commands]
      rescue StandardError => e
        $stderr.puts "[RPG2k] Call Event: map event #{id} page #{page_index} unreadable: #{e.class}: #{e.message}"
        nil
      end
    end

    # The battle scene class for a fight in `db`'s edition: the RPG2003 scene
    # (RPG2k3::Scene::Battle, mruby-rpg2k/mrblib/scene/battle_rpg2k3.rb) when
    # the database was authored in 2003, else the plain RPG2000 turn-based
    # scene. The 2003 scene subclasses the 2000 one and only overrides #update
    # to advance the active-time gauge when battle_type == 2, so routing every
    # 2003 fight through it is safe even for the traditional (0) and
    # alternative (1) presentations, which inherit the unchanged turn-based
    # machine. Referenced at call time (not load time), so the RPG2k3 constant
    # resolves however the files happen to be loaded.
    def self.battle_scene_class(db)
      if Game.rpg2003_database?(db)
        RPG2k3::Scene::Battle
      else
        Battle
      end
    end
  end
end
