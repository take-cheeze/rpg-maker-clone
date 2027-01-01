# rpg2k-lint:allow Dynamic/CoreReopen -- mixes RGSS helpers into every Object (to be replaced by explicit calls)
class Object
  include RGSS
end

class RPG2k
  # RPG Maker 2000 style window. The visual is assembled from a "windowskin"
  # System graphic laid out in the classic 160x80 arrangement:
  #
  #   (0, 0, 32, 32)   background fill (stretched over the interior)
  #   (32, 0, 32, 32)  8px-thick frame border, split into 4 corners and 4 edges
  #
  # The window is a Viewport that clips its contents to the window rectangle.
  # Rather than compositing everything into one Bitmap, separate Sprites are
  # layered inside the viewport by their `z`: the windowskin (background +
  # frame), the selection cursor, the contents (text and other graphics drawn
  # by callers), and the blinking "waiting for input" arrow. Keeping them
  # apart means updating the cursor or the text no longer forces the skin to
  # be re-blitted.
  #
  # RPG2k::Window, not RGSS::Window: this is the RPG Maker 2000 window, and the
  # RGSS one is a different widget with a different windowskin layout that a
  # real XP/VX game's own scripts subclass (`Window_Base < Window`). Defining
  # this one under RGSS used to replace that native class for the whole process,
  # since mruby-rpg2k loads after mruby-rgss
  # Every use is inside `class RPG2k`, so the bare name still resolves here.
  class Window
    # Windows are drawn above ordinary background sprites (which default to
    # z == 0), so give the backing viewport a high z by default.
    DEFAULT_Z = 100

    # Thickness of the RPG2k frame border, in pixels.
    BORDER = 8

    # z of each layer within the window's viewport (skin at the back, text on
    # top, cursor highlight sandwiched between them, the pause arrow in front
    # of everything -- it overlays whatever contents happen to be under it).
    SKIN_Z = 0
    CURSOR_Z = 1
    CONTENTS_Z = 2
    ARROW_Z = 3

    # Geometry of the blinking "waiting for input" arrow: an 8px-tall strip
    # inside the frame block (32,0)-(64,32) of the System windowskin, blitted
    # centred at the bottom of the window. The source rect and the
    # 20-frames-on/20-frames-off blink were originally ported in with no
    # genuine-RPG_RT measurement behind them.
    # Independently re-verified since (2026-08-22): a synthetic autostart Show
    # Message event injected into a genuine Nepheshel map, resumed on real
    # RPG_RT.exe under wine from a genuine save, burst-captured while the
    # message sat paused -- the arrow's on/off runs and a 13-cycle average
    # full period of 0.654s land squarely on the 40-frame (20 on + 20 off)
    # cycle this engine already coded, at RPG_RT's confirmed 60fps,
    # and it starts in the "on" phase the instant the window pauses, exactly
    # as coded here. See scripts/rpg2k/scene_check.rb's "pause arrow blinks
    # on a 20-frame-on/20-frame-off cycle" check.
    # Re-confirmed once more on the *map* message window (cycle #257, a
    # synthetic autostart Show Message spliced onto a scratch Map0012, burst
    # captured while paused): transition midpoints 0.187 / 0.523 / 0.856 /
    # 1.190s give runs of 20.1, 19.97 and 20.05 frames at 60fps. The same
    # frames put the arrow's ink at native x 155..165 and y (window bottom
    # - 7)..(bottom - 2) of the 320x80 window, i.e. horizontally centred with
    # this 16x8 sprite at (width / 2 - ARROW_W / 2, height - ARROW_H) --
    # #position_arrow's own placement, confirmed rather than changed.
    ARROW_SRC_X = 40
    ARROW_SRC_Y = 16
    ARROW_W = 16
    ARROW_H = 8
    ARROW_BLINK_FRAMES = 20

    # The destination and source of every draw a window makes on its own layers, shared by all windows: a draw reads
    # them before returning and nothing keeps them.
    SCRATCH_DST = Rect.new(0, 0, 0, 0)
    SCRATCH_SRC = Rect.new(0, 0, 0, 0)

    def initialize(x = 0, y = 0, width = 0, height = 0)
      @x = x
      @y = y
      @width = width
      @height = height
      @contents = nil
      @owns_contents = true
      @windowskin = nil
      @cursor_rect = Rect.new(0, 0, 0, 0)
      @cursor_frame = 0
      @active = true
      @visible = true
      @pause = false
      @arrow_anim = 0
      # Open/close animation: RPG_RT unrolls a window from its horizontal
      # centre line rather than popping it in. @openness is 0 (closed,
      # nothing drawn) .. 1024 (fully open, 1024 == 1.0); everything but the skin/frame is
      # hidden until it reaches 1024, matching RGSS::Window's own openness
      # draw (mruby-rgss/src/lib.cxx) -- see #open_animation below. The
      # overall unroll-from-centre mechanic and frame counts are NOT
      # independently confirmed against genuine RPG_RT under wine.
      @openness = 1024
      @anim_frames_left = 0
      @anim_step = 0
      @anim_closing = false

      @z = DEFAULT_Z
      @asleep = false
      # Created before the first call on self, so no method ever reads any of them unset (nil).
      build_layers
    end

    # HIBERNATE: frees every layer (the viewport, the sprites and the skin, cursor and arrow bitmaps) of a window that
    # stays hidden for a while, keeping what it shows (contents, cursor rect, blink frames, pause state). #wake builds
    # the layers again from that state, so the window comes back as it was. Asleep, only #update, #wake and #dispose
    # may be called.
    def hibernate
      return if @asleep
      dispose_layers
      @asleep = true
    end

    def wake
      return unless @asleep
      @asleep = false
      build_layers
      @viewport.visible = @visible
    end

    attr_reader :x, :y, :width, :height, :contents, :windowskin, :cursor_rect
    attr_reader :active, :visible, :pause

    # False when the contents bitmap is shared with another owner, which then disposes it (Scene::SaveLoad's slot boxes).
    attr_writer :owns_contents

    def x=(v)
      @x = v
      update_rect
    end

    def y=(v)
      @y = v
      update_rect
    end

    def z=(v)
      @z = v
      @viewport.z = v
    end

    def width=(v)
      @width = v
      allocate_skin
      update_rect
    end

    def height=(v)
      @height = v
      allocate_skin
      update_rect
    end

    def windowskin=(bmp)
      @windowskin = bmp
      draw_skin
      draw_arrow
      bmp
    end

    # Draw the window with no frame or background (RPG2000's transparent message
    # window): only the contents layer shows. Setting it redraws the skin layer.
    def transparent=(v)
      @transparent = v ? true : false
      draw_skin
      v
    end

    def contents=(bmp)
      @contents = bmp
      bmp._pack if bmp
      @contents_sprite.visible = !bmp.nil? && fully_open?
      @contents_sprite.bitmap = bmp if bmp
      bmp
    end

    def cursor_rect=(rect)
      @cursor_rect = rect
      draw_cursor
      rect
    end

    def active=(v)
      @active = v
      draw_cursor
    end

    def visible=(v)
      @visible = v
      @viewport.visible = v if @viewport
    end

    # Start the window unrolling open over `frames` frames (0 opens instantly
    # -- believed to be RPG_RT's own battle-message behaviour, NOT
    # independently confirmed against genuine RPG_RT under wine). Marks the
    # window visible.
    def open_animation(frames)
      @visible = true
      @viewport.visible = true
      if frames > 0
        @openness = 0
        @anim_frames_left = frames
        @anim_step = 1024 / frames
        @anim_closing = false
      else
        @openness = 1024
        @anim_frames_left = 0
      end
      redraw_for_animation
    end

    # Start the window rolling shut over `frames` frames from its current
    # openness (0 hides it instantly). Unlike #open_animation this does not
    # dispose the window itself -- the caller drives #update until #closing?
    # goes false and disposes then, so the rest of the scene keeps running
    # while the box visibly shrinks. NOT independently confirmed against
    # genuine RPG_RT under wine.
    def close_animation(frames)
      if frames > 0 && @openness > 0
        @anim_frames_left = frames
        @anim_step = -@openness / frames
        @anim_closing = true
      else
        @openness = 0
        @anim_frames_left = 0
        self.visible = false
      end
      redraw_for_animation
    end

    # Mid-animation: true from #open_animation until the window reaches full
    # openness. Callers gate input/reveal progress on this.
    def opening?
      @anim_frames_left > 0 && !@anim_closing
    end

    # Mid-animation: true from #close_animation until the window reaches zero
    # openness. The caller (Scene::Map#update_closing_windows) disposes the
    # window once this turns false.
    def closing?
      @anim_frames_left > 0 && @anim_closing
    end

    # RPG2000's message-window "waiting for input" indicator: a small arrow
    # blinking at the bottom-centre of the window. Turning it on always starts
    # from a visible frame, matching RPG_RT.
    def pause=(v)
      v = v ? true : false
      return v if v == @pause
      @pause = v
      @arrow_anim = 0
      ensure_arrow_layer if v
      draw_arrow_visibility
      v
    end

    # Present so the game loop can drive per-frame behaviour: advances the
    # open/close animation while one is running, the selection-cursor blink
    # while the window is active, and the pause-arrow blink while `pause` is
    # set. `cursor_frame` advances by 1 every frame the window is active,
    # wrapping at 21, and #draw_cursor_skin blits from the windowskin's
    # `cursor1` block while `cursor_frame <= 10` or `cursor2` otherwise --
    # Game::WindowCursor::FRAME1_X/FRAME2_X already hold both source-rect
    # x-offsets (64/96), but only FRAME1_X was ever read here, so the
    # highlight never blinked at all -- invisible against the one bundled
    # test windowskin that happens to draw both blocks identically, but wrong
    # against any windowskin whose two blocks actually differ. This whole
    # blink cadence (21-frame wrap, 10/11 split) is NOT independently
    # confirmed against genuine RPG_RT under wine; fixing the FRAME1_X-only
    # bug is a straightforward internal-consistency correction (a constant
    # defined and never read) independent of that open question.
    def update
      if @active
        @cursor_frame += 1
        @cursor_frame = 0 if @cursor_frame > 20
        # Only the two actual transitions (steady -> alternate frame, and
        # back) need a redraw -- matches RPG_RT's own draw-time branch,
        # which reads the same source rect for every frame in between.
        draw_cursor if @cursor_frame == 0 || @cursor_frame == 11
      end
      if @anim_frames_left > 0
        @anim_frames_left -= 1
        if @anim_frames_left <= 0
          # Snap to the exact boundary on the last frame rather than trusting
          # the accumulated float sum to land on it: 1.0 / 7 added 7 times
          # comes out to 0.9999999999999999, one ULP short of 1.0, which would
          # leave #fully_open? false forever and contents/cursor/the pause
          # arrow permanently hidden behind an apparently-finished window.
          @openness = @anim_closing ? 0 : 1024
          self.visible = false if @anim_closing
        else
          @openness = [[@openness + @anim_step, 0].max, 1024].min
        end
        redraw_for_animation
      end
      return unless @pause
      @arrow_anim = (@arrow_anim + 1) % (ARROW_BLINK_FRAMES * 2)
      draw_arrow_visibility
    end

    # The contents bitmap goes with the window (see #owns_contents=): left to the GC, it can outlive many redraws on the
    # Wio's heap. #contents= leaves a replaced bitmap alone, which may move to another window.
    def dispose
      dispose_layers unless @asleep
      @contents.dispose if @contents && @owns_contents
    end

    # A cleared contents bitmap of w x h to draw into: the current one while the size holds, else a new one, which
    # replaces it (the old is disposed).
    def redraw_contents(w, h)
      old = @contents
      if old && old.width == w && old.height == h
        old.clear
        return old
      end
      bmp = Bitmap.new(w, h)
      bmp._defer
      self.contents = bmp
      old.dispose if old && @owns_contents
      bmp
    end

    private

    # The viewport groups and clips the layers to the window rect. The cursor and pause-arrow layers exist once
    # something draws on them (#ensure_cursor_layer, #ensure_arrow_layer): most windows never do.
    def build_layers
      @viewport = Viewport.new(@x, @y, [@width, 1].max, [@height, 1].max)
      @viewport.z = @z
      @skin_sprite = Sprite.new(@viewport)
      @skin_sprite.z = SKIN_Z
      @cursor_sprite = nil
      @cursor_bmp = nil
      @arrow_sprite = nil
      @arrow_bmp = nil
      # Contents are drawn inside the frame, so offset the sprite by the border.
      @contents_sprite = Sprite.new(@viewport)
      @contents_sprite.z = CONTENTS_Z
      @contents_sprite.x = BORDER
      @contents_sprite.y = BORDER
      @contents_sprite.visible = false
      allocate_layers
      install_skin
      # A window woken from hibernation shows what it showed.
      self.contents = @contents if @contents
      ensure_arrow_layer if @pause
    end

    def dispose_layers
      # Dispose the layers before the viewport so each Sprite tears its own
      # display node down; disposing the viewport then only frees the frame.
      @skin_sprite.dispose
      @cursor_sprite.dispose if @cursor_sprite
      @contents_sprite.dispose
      @arrow_sprite.dispose if @arrow_sprite
      @viewport.dispose
      # The layers' own bitmaps, which hold the windowskin they draw from; the contents stay for #wake.
      @skin_bmp.dispose
      @cursor_bmp.dispose if @cursor_bmp
      @arrow_bmp.dispose if @arrow_bmp
      @skin_sprite = nil
      @cursor_sprite = nil
      @contents_sprite = nil
      @arrow_sprite = nil
      @viewport = nil
      @cursor_bmp = nil
      @arrow_bmp = nil
    end

    # Move/resize the viewport to track the window rectangle.
    def update_rect
      @viewport.rect = Rect.new(@x, @y, [@width, 1].max, [@height, 1].max)
    end

    # (Re)create the skin and cursor bitmaps whenever the window is resized,
    # then redraw both layers and re-centre the (fixed-size) arrow sprite.
    def allocate_skin
      allocate_layers
      install_skin
    end

    # Both layers keep their draws rather than window-sized ARGB pixels
    # (Bitmap#_defer, DEFERRED_BITMAP in mruby-rgss/src/lib.cxx): they are only
    # blits of the windowskin and fills, and a window's pair is most of the
    # title screen's pixel heap on the Wio.
    def allocate_layers
      @skin_bmp = Bitmap.new([@width, 1].max, [@height, 1].max)
      @skin_bmp._defer
      return unless @cursor_sprite
      @cursor_bmp = new_cursor_bitmap
      @cursor_sprite.bitmap = @cursor_bmp
    end

    def new_cursor_bitmap
      bmp = Bitmap.new([@width, 1].max, [@height, 1].max)
      bmp._defer
      bmp
    end

    # The cursor layer, made the first time a cursor is to be drawn.
    def ensure_cursor_layer
      return if @cursor_sprite
      @cursor_sprite = Sprite.new(@viewport)
      @cursor_sprite.z = CURSOR_Z
      @cursor_sprite.visible = fully_open?
      @cursor_bmp = new_cursor_bitmap
      @cursor_sprite.bitmap = @cursor_bmp
    end

    # The pause arrow, made the first time the window pauses. Kept as its blit of the windowskin
    # (DEFERRED_BITMAP), like the other layers.
    def ensure_arrow_layer
      return if @arrow_sprite
      @arrow_sprite = Sprite.new(@viewport)
      @arrow_sprite.z = ARROW_Z
      @arrow_sprite.visible = false
      @arrow_bmp = Bitmap.new(ARROW_W, ARROW_H)
      @arrow_bmp._defer
      @arrow_sprite.bitmap = @arrow_bmp
      position_arrow
      draw_arrow
    end

    def install_skin
      @skin_sprite.bitmap = @skin_bmp
      position_arrow
      draw_skin
      @skin_bmp._pack
      draw_cursor
    end

    # Re-centre the arrow sprite at the bottom of the (possibly resized)
    # window. Viewport-local coordinates, like every other layer here.
    def position_arrow
      return unless @arrow_sprite
      @arrow_sprite.x = @width / 2 - ARROW_W / 2
      @arrow_sprite.y = @height - ARROW_H
    end

    # (Re)draw the arrow bitmap from the current windowskin, or a plain
    # fallback triangle when there is none to blit.
    def draw_arrow
      return unless @arrow_bmp
      @arrow_bmp.clear
      if @windowskin
        @arrow_bmp.blt 0, 0, @windowskin,
                       Rect.new(ARROW_SRC_X, ARROW_SRC_Y, ARROW_W, ARROW_H)
      else
        draw_arrow_fallback
      end
    end

    # No windowskin to take the arrow art from: a small solid triangle,
    # narrowing by a pixel on each side per row.
    def draw_arrow_fallback
      color = Color.new(232, 232, 248, 255)
      ARROW_H.times do |row|
        w = ARROW_W - row * 2
        next if w <= 0
        @arrow_bmp.fill_rect row, row, w, 1, color
      end
    end

    # Show the arrow sprite only while paused, fully open and in the "on" half
    # of the blink cycle -- RPG_RT's pause arrow never shows while the window
    # is still unrolling.
    def draw_arrow_visibility
      return unless @arrow_sprite
      @arrow_sprite.visible = @pause && fully_open? && @arrow_anim < ARROW_BLINK_FRAMES
    end

    def fully_open?
      @openness >= 1024
    end

    # How tall the skin/frame band currently is, centred vertically in the
    # window rect -- the fraction of @height the animation has revealed so
    # far. Mirrors RGSS::Window's own native openness draw (`full_h *
    # openness / 255`, mruby-rgss/src/lib.cxx, in its own 0..255 scale) so a fully-open window (the
    # default @openness of 1024) draws exactly as before.
    def drawn_height
      return @height if fully_open?
      h = @height * @openness / 1024
      h.negative? ? 0 : h
    end

    # Redraw the skin at the current animation frame and show/hide the layers
    # that only appear once fully open (contents, cursor, pause arrow) --
    # called from #update while an animation runs and from #open_animation /
    # #close_animation to reflect the frame the animation just jumped to.
    def redraw_for_animation
      draw_skin
      open = fully_open?
      @contents_sprite.visible = open && !@contents.nil?
      @cursor_sprite.visible = open if @cursor_sprite
      draw_arrow_visibility
    end

    # Redraw the windowskin layer (background + frame, or the fallback panel),
    # clipped to the currently-animated height and centred in the window rect.
    def draw_skin
      @skin_bmp.clear
      return if @transparent # transparent message window: no frame/background
      h = drawn_height
      return if h <= 0
      y_off = (@height - h) / 2
      if @windowskin
        draw_background(y_off, h)
        draw_frame(y_off, h)
      else
        draw_fallback(y_off, h)
      end
    end

    # blt and stretch_blt read their Rect arguments before returning, so one
    # destination and one source Rect per window serve every skin draw.
    def skin_dst(x, y, w, h)
      SCRATCH_DST.set(x, y, w, h)
    end

    def skin_src(x, y, w, h)
      SCRATCH_SRC.set(x, y, w, h)
    end

    # Stretch the 32x32 background tile over the [y_off, y_off+h) band; the
    # frame border is drawn on top of its outer edge afterwards.
    def draw_background(y_off, h)
      @skin_bmp.stretch_blt skin_dst(0, y_off, @width, h), @windowskin,
                            skin_src(0, 0, 32, 32)
    end

    def draw_frame(y_off, h)
      w = @width
      b = BORDER
      sk = @windowskin
      # Corner height clamped to half the drawn band so a barely-open window
      # (mid open/close animation) keeps a frame instead of its top and
      # bottom corners overlapping -- same clamp RGSS::Window's native draw
      # uses. Reduces to the plain 8px corner when h >= 2 * BORDER, i.e.
      # always, for a window that is not mid-animation.
      ch = [b, h / 2].min

      # Corners (8x8 source, top/bottom-clipped to `ch` rows when shrunk).
      @skin_bmp.blt 0, y_off, sk, skin_src(32, 0, b, ch)
      @skin_bmp.blt w - b, y_off, sk, skin_src(56, 0, b, ch)
      @skin_bmp.blt 0, y_off + h - ch, sk, skin_src(32, 24 + (b - ch), b, ch)
      @skin_bmp.blt w - b, y_off + h - ch, sk,
                    skin_src(56, 24 + (b - ch), b, ch)

      # Top/bottom edges (stretched horizontally, same `ch` clip as the
      # corners they sit between).
      @skin_bmp.stretch_blt skin_dst(b, y_off, w - 2 * b, ch), sk,
                            skin_src(40, 0, 16, ch)
      @skin_bmp.stretch_blt skin_dst(b, y_off + h - ch, w - 2 * b, ch), sk,
                            skin_src(40, 24 + (b - ch), 16, ch)

      # Left/right edges fill whatever is left between the corners.
      mid_h = h - 2 * ch
      return unless mid_h > 0
      @skin_bmp.stretch_blt skin_dst(0, y_off + ch, b, mid_h), sk,
                            skin_src(32, 8, b, 16)
      @skin_bmp.stretch_blt skin_dst(w - b, y_off + ch, b, mid_h), sk,
                            skin_src(56, 8, b, 16)
    end

    # Used when no windowskin could be loaded: a plain dark panel with a light
    # border so the window is still visible.
    def draw_fallback(y_off, h)
      @skin_bmp.fill_rect 0, y_off, @width, h, Color.new(8, 8, 40, 224)
      edge = Color.new(200, 200, 216, 255)
      @skin_bmp.fill_rect 0, y_off, @width, 1, edge
      @skin_bmp.fill_rect 0, y_off + h - 1, @width, 1, edge if h > 1
      @skin_bmp.fill_rect 0, y_off, 1, h, edge
      @skin_bmp.fill_rect @width - 1, y_off, 1, h, edge
    end

    # Highlight behind the selected item, on its own layer. cursor_rect is
    # expressed in contents coordinates, so it is offset by the border
    # thickness (the contents layer carries the same offset).
    #
    # RPG2000 draws the highlight from the windowskin's own 32x32 cursor block
    # rather than as a flat bar; Game::WindowCursor holds the geometry measured
    # off a genuine RPG_RT frame. Without a windowskin there is nothing to blit,
    # so the old solid bar stays as the fallback.
    #
    # An inactive window hides its cursor outright rather than freezing it on
    # whichever frame it last stopped at -- confirmed directly against real
    # gameplay (Scene::Menu's party-status panel left its actor-selection
    # highlight visibly stuck in place after backing out of Skill/Equip/
    # Status back to the command list, where genuine RPG_RT shows no cursor
    # at all once a window loses focus). A prior pass here removed this exact
    # gate on the theory that RPG_RT freezes instead of hides, believed
    # unconfirmed at the time; that theory does not hold up against a real
    # play session, so the gate is restored. `#active=` and `#cursor_rect=`
    # both already call this on every change, so hiding takes effect the
    # instant a window goes inactive, not just on its next blink tick.
    def draw_cursor
      return if @asleep
      r = @cursor_rect
      unless @active && r.width > 0 && r.height > 0
        @cursor_bmp.clear if @cursor_bmp
        return
      end
      ensure_cursor_layer
      @cursor_bmp.clear

      x, y, w, h =
        Game::WindowCursor.dest_rect(r.x, r.y, r.width, r.height, BORDER)
      if @windowskin
        draw_cursor_skin x, y, w, h
      else
        draw_cursor_fallback x, y, w, h
      end
    end

    # Blit the windowskin's cursor block as a 9-patch over [x, y, w, h]: 8x8
    # corners 1:1, the four edges stretched along their free axis, and the
    # centre stretched over what is left. A cursor shorter than two corners (the
    # common 16px menu row) simply has no vertical middle, so the corner strips
    # are clipped to half the height each.
    def draw_cursor_skin(x, y, w, h)
      c = Game::WindowCursor::CORNER
      sx = @cursor_frame <= 10 ? Game::WindowCursor::FRAME1_X : Game::WindowCursor::FRAME2_X
      sy = Game::WindowCursor::FRAME_Y
      sz = Game::WindowCursor::SIZE
      sk = @windowskin

      # Corner heights/widths, clipped when the destination is smaller than the
      # two corners together (then the stretched middles are empty).
      ch_top = [c, h / 2].min
      ch_bot = [c, h - ch_top].min
      cw_l = [c, w / 2].min
      cw_r = [c, w - cw_l].min
      mid_w = w - cw_l - cw_r
      mid_h = h - ch_top - ch_bot

      # Two scratch rects, set before each draw: blt and stretch_blt copy the fields and keep neither, so a redraw
      # allocates nothing.
      src = SCRATCH_SRC
      dst = SCRATCH_DST
      bmp = @cursor_bmp
      bmp.blt x, y, sk, src.set(sx, sy, cw_l, ch_top)
      bmp.blt x + w - cw_r, y, sk, src.set(sx + sz - cw_r, sy, cw_r, ch_top)
      bmp.blt x, y + h - ch_bot, sk, src.set(sx, sy + sz - ch_bot, cw_l, ch_bot)
      bmp.blt x + w - cw_r, y + h - ch_bot, sk, src.set(sx + sz - cw_r, sy + sz - ch_bot, cw_r, ch_bot)

      if mid_w > 0
        bmp.stretch_blt dst.set(x + cw_l, y, mid_w, ch_top), sk, src.set(sx + c, sy, sz - 2 * c, ch_top)
        bmp.stretch_blt dst.set(x + cw_l, y + h - ch_bot, mid_w, ch_bot), sk,
                        src.set(sx + c, sy + sz - ch_bot, sz - 2 * c, ch_bot)
      end
      return unless mid_h > 0
      bmp.stretch_blt dst.set(x, y + ch_top, cw_l, mid_h), sk, src.set(sx, sy + c, cw_l, sz - 2 * c)
      bmp.stretch_blt dst.set(x + w - cw_r, y + ch_top, cw_r, mid_h), sk,
                      src.set(sx + sz - cw_r, sy + c, cw_r, sz - 2 * c)
      return unless mid_w > 0
      bmp.stretch_blt dst.set(x + cw_l, y + ch_top, mid_w, mid_h), sk, src.set(sx + c, sy + c, sz - 2 * c, sz - 2 * c)
    end

    # No windowskin to take the cursor art from: a solid blue bar with a
    # brighter border, so the selection is still visible.
    def draw_cursor_fallback(x, y, w, h)
      @cursor_bmp.fill_rect x, y, w, h, Color.new(24, 40, 176, 255)
      border = Color.new(180, 200, 255, 255)
      @cursor_bmp.fill_rect x, y, w, 1, border
      @cursor_bmp.fill_rect x, y + h - 1, w, 1, border
      @cursor_bmp.fill_rect x, y, 1, h, border
      @cursor_bmp.fill_rect x + w - 1, y, 1, h, border
    end
  end

  WIDTH = 320
  HEIGHT = 240

  # RPG2000's save-select screen offers exactly 15 file slots -- the editor's
  # own Database has no setting to change it, and RPG_RT.exe hardcodes the
  # figure throughout (the file list, the Save<N>.lsd naming). Scene::SaveLoad
  # (the file-select UI) and every slot-path helper below share this constant
  # rather than repeating the literal.
  MAX_SAVE_SLOTS = 15

  attr_reader :db, :map_tree, :test_play, :title
  # Whether the title screen's background picture and command-window position
  # should follow HideTitle (see Scene::Title). Named with a `?` since it
  # answers a question, unlike the plain `test_play` value above.
  def hide_title?; @hide_title; end

  # The active scene's class name ("RPG2k::Scene::Title", "RPG2k::Scene::Map",
  # ... -- Class#name always returns the fully-qualified path), or
  # "none" if the stack is somehow empty (never true after #initialize, which
  # pushes Scene::Title before returning). Exposed so a native caller with no
  # other window into this object's state can tag a diagnostic snapshot with
  # what the player was looking at -- the PSP bring-up heartbeat
  # (app/psp/main.cxx) uses this to attribute its per-second memory numbers to
  # a scene instead of just a frame count.
  # `.to_s`, not `.name`: `Class#name` lives in the mruby-class-ext gem, which
  # this project's builds never pull in, so it raises NoMethodError
  # here (confirmed by a real psp-smoke-game CI run -- every heartbeat read
  # back "none" despite the scene stack never actually being empty). Core
  # mruby's `Module#to_s` (src/class.c's mrb_mod_to_s) resolves
  # through the identical mrb_class_path machinery and returns the same
  # qualified name ("RPG2k::Scene::Title") for free.
  # Hosts call it every frame, and a class's path is built from its symbols' names each time (MRB_NO_CLASS_PATH_CACHE
  # on the Wio), so the name is kept for as long as the top scene's class stays the same.
  def current_scene_name
    return "none" if @scenes.empty?

    klass = @scenes.last.class
    unless klass.equal?(@scene_name_class)
      @scene_name_class = klass
      @scene_name = klass.to_s
    end
    @scene_name
  end

  # RPG_RT.exe (and the RPG2000/2003 editor's own Test Play button) is launched
  # with bare positional words instead of --flag=value ones, e.g.
  # `Game.exe TestPlay HideTitle Window`. None of those look like a flag, so
  # src/main.cxx's gflags parsing leaves them untouched and they arrive here as
  # ordinary constructor args instead -- this is the one place that receives
  # them, so it is the one place that has to understand them:
  #
  # - TestPlay: the editor is running the game, not a player. Recorded on
  #   `test_play` for scenes to read; nothing here changes behaviour on it yet.
  # - HideTitle: read by Scene::Title, which skips the title picture and
  #   centres the command window instead of docking it to where the picture
  #   would have been.
  # - Window: RPG_RT defaults to fullscreen and this switches it to windowed.
  #   This build's SDL backend has no fullscreen mode to begin with (see the
  #   Toggle Fullscreen event command in interpreter.rb), so the word is
  #   accepted -- it must not be treated as an unknown/invalid argument -- but
  #   there is nothing left for it to switch.
  #
  # `test_play` is also true when src/main.cxx resolved this run as test play
  # some other way -- the project's own Game.ini `[Game] Test=1`, or an
  # explicit --test_play -- since a RPG_RT.exe launched by the real editor
  # always carries the TestPlay word too; TEST_PLAY only exists when this is
  # the native binary (see scripts/rpg2k/scene_check.rb, which loads this file
  # under plain CRuby and never defines it).
  def initialize args
    # @db first, before any call at all (#native_test_play?, the instance
    # #db_path, the graphics setup below): nothing can then read it unassigned.
    # None of the calls below reads @db, so the order changes nothing.
    @db = LCF::Database.new LCF.source(RPG2k.db_path)
    Game::Maniac.active = Game.rpg2003_database?(@db) && Game::Maniac.patched_game?(GAME_DIR)
    $stderr.puts '[RPG2k] a game for the Maniac Patch' if Game::Maniac.active?
    # Before any call on self too, so #current_scene_name and every other reader sees an Array, never nil.
    @scenes = []

    # An RPG2000/2003 project's graphics are resolved in RPG_RT.exe's own
    # order, which is not RGSS's: .bmp first, then .png, then .xyz, with no
    # JPEG candidate at all (measured under wine, see
    # RGSS::Bitmap::RPG2K_EXTENSIONS). The default list is png-first because
    # the RPG Maker XP RTP's title screens really are .jpg, so this is
    # installed per runtime rather than changed globally.
    RGSS::Bitmap.extensions = RGSS::Bitmap::RPG2K_EXTENSIONS
    # RPG2000/2003 text uses the built-in 12px shinonome bitmap font (matching
    # RPG_RT's MS Gothic metrics) regardless of any Fonts/ folder or bundled TTF.
    RGSS::Font.default_path = RGSS::Font::SHINONOME

    @test_play = args.include?('TestPlay') || native_test_play?
    @hide_title = args.include?('HideTitle')
    @map_tree = LCF::MapTree.new LCF.source("#{GAME_DIR}/RPG_RT.lmt")
    # Put the game's own name on the window (and on the browser tab in the web
    # build), the way RPG_RT.exe titles its own.
    @title = read_ini_title
    RGSS.window_title = @title
    boot_title_or_new_game
  end

  # System#show_title (LDB chunk 22 field 111, mruby-lcf/mrblib/schema.rb) --
  # the RPG2003 System tab's own "タイトル画面を表示させる" ("Show title screen")
  # checkbox, default true. This codebase has decoded the field since it was
  # named, but nothing ever read it: #initialize always pushed Scene::Title
  # unconditionally, the same "declared but never wired" shape cycle #165
  # found for Change Battle Background's own save field. When unchecked, the
  # documented editor behaviour is that RPG_RT skips the title screen (its
  # picture, its title BGM, and the New Game/Continue/Shutdown menu) entirely
  # and boots straight into a fresh New Game instead, as though the player
  # had already chosen it -- used by projects that open on a scripted intro
  # rather than a title menu. NOT independently confirmed against genuine
  # RPG_RT under wine this cycle (no wine session run); implemented from the
  # field's own well-documented, unambiguous editor semantics, the standard
  # this project already applies to every other database flag no wine
  # capture has directly probed (see e.g. mruby-lcf/mrblib/schema.rb's own
  # System#equipment_setting comment). Guarded with respond_to? so a
  # bare/synthetic database missing the field -- or the whole System table,
  # as scripts/rpg2k/scene_check.rb's fixtures do -- answers true, the
  # harmless default every real project's database also reads back until
  # this box is unchecked.
  def show_title?
    !(LCF.field?(@db, :system) && LCF.field?(@db[:system], :show_title) &&
      @db[:system][:show_title] == false)
  end

  # Split out of #initialize so #show_title?'s branch can be exercised
  # directly (RPG2k.allocate, with #start_new_game/#push_title_screen
  # stubbed) without a real RPG_RT.ldb/.lmt -- see
  # scripts/rpg2k/scene_check.rb.
  def boot_title_or_new_game
    if show_title?
      push_title_screen
    else
      $stderr.puts '[RPG2k] System#show_title is off: skipping the title ' \
                   'screen, booting straight into New Game'
      start_new_game
      # #start_new_game leaves @scenes untouched (so still empty here) if it
      # hits a data problem and rescues -- fall back to an ordinary title
      # rather than leave #main_loop's `@scenes.last.update` with nothing to
      # call, the same "never let a data problem crash the title screen"
      # rule its own rescue clause already documents for the normal path.
      push_title_screen if @scenes.empty?
    end
  end

  def push_title_screen
    push Scene::Title.new self
    Game::DynRPG::Bridge.title(@db[:system])
  end

  # See the TEST_PLAY comment on #initialize above.
  def native_test_play?
    TEST_PLAY
  rescue NameError
    false
  end
  private :native_test_play?

  # The game's name, from RPG_RT.ini's `[RPG_RT] GameTitle=` -- where RPG_RT.exe
  # reads the caption of its own window from; the .ldb carries no title of its
  # own. The value is written in the editor's own encoding (CP932, the same
  # encoding every string in the database is read back as), so it goes through
  # the same conversion those do; an ASCII title passes through unchanged.
  # Parsed with core string operations only -- this mruby build bundles neither
  # a regexp engine nor String#strip -- and best effort throughout: a missing or
  # garbled ini falls back to the folder name rather than stopping the boot.
  INI_TITLE_KEY = 'GameTitle='.freeze

  def read_ini_title
    path = "#{GAME_DIR}/RPG_RT.ini"
    return default_title unless File.exist? path
    File.open(path, 'r') do |f|
      f.each_line do |line|
        next unless line.size >= INI_TITLE_KEY.size &&
                    line[0...INI_TITLE_KEY.size] == INI_TITLE_KEY
        value = trim_ini_value line[INI_TITLE_KEY.size..-1]
        return LCF.cp932_to_utf8(value) unless value.empty?
      end
    end
    default_title
  rescue StandardError => e
    $stderr.puts "[RPG2k] RPG_RT.ini read failed: #{e.message}"
    default_title
  end
  private :read_ini_title

  # Strip trailing CR/LF/space/tab from an ini value without String#strip.
  def trim_ini_value s
    e = s.size
    while e > 0
      c = s[e - 1]
      break unless c == "\r" || c == "\n" || c == ' ' || c == "\t"
      e -= 1
    end
    s[0...e]
  end
  private :trim_ini_value

  def default_title
    File.basename GAME_DIR
  rescue NameError
    'RPG Maker 2000'
  end
  private :default_title

  # Push `scene` on top of the stack. The scene it covers gets a #suspend
  # call first (Scene::Menu uses it to hide its own command/status windows --
  # see the comment there) -- verified against genuine RPG_RT under wine:
  # opening Item/Skill/Equip/Status from the field menu shows only that
  # screen's own window, with none of the menu's own command list or status
  # panel drawn behind it. Optional (`respond_to?`-gated) since most scenes
  # have nothing of their own to hide from whatever gets pushed on top.
  # With a block instead, the scene is built after the suspend: the covered scene's windows have then given back
  # their layers, which the new one is about to need.
  def push scene = nil
    @scenes.last.suspend if @scenes.last && @scenes.last.respond_to?(:suspend)
    GC.start
    @scenes.push(scene || yield)
  end

  # Pop the top scene (e.g. closing the menu), disposing it, then #resume the
  # scene that becomes active again -- the counterpart to #push's #suspend
  # call. The base scene is never popped so the loop always has something to
  # update. Returns nil: callers end `#close` with it, and those are declared `-> nil`.
  def pop
    return if @scenes.size <= 1
    scene = @scenes.pop
    scene.dispose if scene.respond_to?(:dispose)
    # The popped scene's windows and bitmaps are garbage until collected, and the resumed scene rebuilds its layers
    # from the heap's top unless they are gone. This local would keep the scene itself through the collection.
    scene = nil
    GC.start
    @scenes.last.resume if @scenes.last.respond_to?(:resume)
    nil
  end

  # Pop every scene down to (and stopping at) the base `Scene::Map`, disposing
  # each in turn. Mirrors a reference implementation's own pop-until-map
  # helper: casting an Escape / Teleport field skill closes the whole menu
  # stack in one step rather than leaving the player to cancel out of it
  # manually -- ported from that reference implementation's source, NOT
  # independently confirmed against genuine RPG_RT under wine.
  def pop_to_map
    pop while @scenes.size > 1
  end

  # The base Scene::Map underneath whatever menus/debug tools are currently
  # pushed on top -- always @scenes.first, since only #return_to_title and
  # #show_game_over ever replace @scenes wholesale (both away from a running
  # game entirely), and only #push/#pop touch it otherwise. Debug tools that
  # need to reach into the live map scene itself (not just Game::State) go
  # through this -- e.g. Scene::DebugMenu's Animation page, which fires a
  # battle-animation preview by calling Scene::Map's own animation-player
  # methods directly, the same way Scene::Battle does.
  def map_scene
    @scenes.first
  end

  # Tear down all scenes and return to a fresh title screen.
  def return_to_title
    @scenes.each { |s| s.dispose if s.respond_to?(:dispose) }
    @scenes = [Scene::Title.new(self)]
    Game::DynRPG::Bridge.title(@db[:system])
  end

  # Tear down all scenes and show the Game Over screen; dismissing it returns to
  # the title. Replaces the stack the way return_to_title does rather than
  # pushing, so the map underneath is gone for good — the run is over.
  # `state` is the running Game::State (the map's own, when this is reached
  # through a battle/event game over); Scene::GameOver reads a Change System
  # BGM game-over override off it when one is present.
  def show_game_over(state = nil)
    @scenes.each { |s| s.dispose if s.respond_to?(:dispose) }
    @scenes = [Scene::GameOver.new(self, state)]
  end

  # Map0001.lmu, Map0002.lmu, ... -- shared by #load_map and the debug Map
  # Editor's own save-back-to-disk action (Scene::MapViewer), which needs the
  # same path a second time to write to rather than only to read from.
  def map_path(id)
    num = id.to_s
    num = "0#{num}" while num.size < 4
    "#{GAME_DIR}/Map#{num}.lmu"
  end

  # RPG_RT.ldb -- shared by #initialize's own @db load and
  # Scene::ChipsetEditor's save-back-to-disk action, the database's
  # counterpart to #map_path above. A class method so #initialize can name it
  # without a call on `self` before @db is assigned (see there).
  def self.db_path
    "#{GAME_DIR}/RPG_RT.ldb"
  end

  def db_path
    RPG2k.db_path
  end

  # Load one map (.lmu) by id.
  def load_map id
    path = map_path(id)
    # mrbbc reads the whole file at open, even when the platform already maps it.
    Game::Map.new id, LCF::MapUnit.new(LCF.source(path))
  end

  # New Game: build the initial party from the database, read the start
  # position from the map tree, load the starting map and enter the map scene.
  # The map/player renderer is not wired up yet, so this establishes the running
  # game state and transitions scenes without drawing the map.
  #
  # --rpg2k_preview_map overrides both the map and the start position with a
  # chosen map's centre tile (see #preview_map_id below) -- a quick way to
  # inspect one map's rendering, e.g. piped through --iterm, without a save
  # file positioned there.
  def start_new_game
    release_views
    init = map_tree[:initial]
    map_id = preview_map_id || init[:initial_map_id]
    map = RGSS::Profiler.section(:"map.transition.load") { load_map map_id }
    x, y = preview_map_id ? [map.width / 2, map.height / 2]
                           : [init[:initial_x], init[:initial_y]]
    # Game::State.new stays outside the section: CORE_ENUMERATOR_FREE cannot type
    # section's value (its native tables are unattributed), and the scenes'
    # blockless `state.map` calls need `state`'s class to rule out Array#map.
    party = RGSS::Profiler.section(:"map.transition.party") { Game::Party.new(@db) }
    state = Game::State.new party, map_id, x, y
    RGSS::Profiler.section(:"map.transition.seed") do
      # The database's System tab configures the six screen transitions a
      # "use the configured transition" (-1) Erase / Show Screen resolves against.
      state.seed_screen_transitions @db
      # The map tree's own boat/ship/airship starting positions, the editor's
      # counterpart to the hero's initial_map_id/x/y just above.
      state.seed_vehicle_positions map_tree
    end
    state.map = map
    Game::DynRPG.new_game(state)
    # The title scene itself goes only once the map is built, so a data problem
    # puts its view back (#restore_top_view) instead of leaving a blank screen.
    scene = Scene::Map.new(self, state)
    @scenes.each { |s| s.dispose if s.respond_to?(:dispose) }
    @scenes = [scene]
    # A machine-readable marker so a headless run (see --rpg2k_new_game and
    # scripts/compare/nepheshel-wine.bash) can assert the map scene was really
    # reached, not just the title.
    $stderr.puts "[RPG2k-MAP] map=#{state.map_id} x=#{state.x} y=#{state.y}"
    # --rpg2k_battle: jump straight from New Game into a fight against the
    # named troop (a headless battle-drive -- the 2003 test beds ship no
    # encounters, see the flag's own definition in src/main.cxx), so a real
    # project's battle path is exercised without input. The request rides the
    # map's own interpreter and opens on the map's next frame, exactly like a
    # random encounter's would; the battle then waits for input until the run
    # times out. A no-op when the flag is unset.
    if headless_battle_troop && view_test_picture
      scene.view_test(headless_battle_troop, view_test_picture)
    elsif headless_battle_troop
      scene.headless_battle(headless_battle_troop)
    end
    # --rpg2k_map_editor / --rpg2k_chipset_editor / --rpg2k_preview_animation:
    # jump straight to the named debug tool once the map is up, the same way
    # --rpg2k_battle_troop jumps straight to a fight -- skips navigating
    # there through F9 by hand. Each is independent and all three can combine
    # (a chipset editor pushed on top of a map editor, say); none touch the
    # others' own state.
    open_map_editor(state) if map_editor?
    open_chipset_editor(state) if chipset_editor?
    fire_preview_animation(scene) if preview_animation_id
  rescue StandardError => e
    # Never let a data problem crash the title screen; report and stay put.
    $stderr.puts "[RPG2k] Failed to start new game: #{e.message}"
    restore_top_view
  end

  # MAP_SWITCH (Scene::Title#release_view): the scenes a map is about to replace
  # drop their views first.
  def release_views
    @scenes.each { |s| s.release_view if s.respond_to?(:release_view) }
  end

  # The top scene takes its view back after a failed switch; one under it does
  # when it is resumed.
  def restore_top_view
    top = @scenes.last
    top.restore_view if top && top.respond_to?(:restore_view)
  end

  # --rpg2k_preview_animation: play the named battle animation back on `scene`
  # (the just-built map scene) screen-centred, through the same
  # build_animation/anim_target/map_animation= trio Scene::DebugMenu's own
  # Animation page and a real battle round both use. Unlike the two editors
  # above this pushes nothing -- the animation plays right on the field map,
  # which is still the top of the scene stack.
  def fire_preview_animation(scene)
    target = scene.anim_target(RPG2k::WIDTH / 2, RPG2k::HEIGHT / 2, height: nil,
                                                                     index: nil, flash_target: nil)
    scene.map_animation = scene.build_animation(preview_animation_id, [target], true)
  rescue StandardError => e
    $stderr.puts "[RPG2k] --rpg2k_preview_animation failed: #{e.message}"
  end

  # --rpg2k_battle: the troop id to open a headless battle against right after
  # New Game, or nil when unset (0, the default -- see src/main.cxx; troop ids
  # start at 1). Guarded the same way as #preview_map_id: an undefined
  # RPG2K_BATTLE_TROOP (the CRuby-only host harnesses that load this file
  # never define it) raises NameError, rescued to nil.
  def headless_battle_troop
    RPG2K_BATTLE_TROOP.zero? ? nil : RPG2K_BATTLE_TROOP
  rescue NameError
    nil
  end

  # --rpg2k_view_test: the picture Scene::Map#view_test shows, or nil when unset.
  def view_test_picture
    RPG2K_VIEW_TEST.empty? ? nil : RPG2K_VIEW_TEST
  rescue NameError
    nil
  end

  # Frames the battle-play probe drives the fight for before giving up. Not
  # an expected duration -- the probe reports the instant the battle actually
  # ends (see #maybe_battle_play_test) -- just a give-up bound generous
  # enough for a multi-round fight against a real project's troop to resolve
  # even under a slow (headless/software-render) run.
  BATTLE_PLAY_FRAMES = 3600

  # How often the battle-play probe taps confirm, in frames. Input.trigger?
  # reports a *trigger* on the key's edge (see RGSS::Input.press/.update in
  # mruby-rgss/mrblib/lib.rb), so the key has to be released between taps;
  # and the taps have to be slow enough that a window not yet ready for one
  # (mid-animation, mid-message) does not simply swallow it. Matches
  # mruby-mvjs/mrblib/mz.rb's own BATTLE_PLAY_TAP_PERIOD, which picked the
  # same value for the same reason on rmmz's own Input.
  BATTLE_PLAY_TAP_PERIOD = 12

  # Whether --rpg2k_battle_play was requested (a launcher constant set by
  # main.cxx). Meaningless without --rpg2k_battle_troop also set -- there is
  # no fight to play out otherwise -- but harmless either way, since
  # #maybe_battle_play_test only ever acts once a fight is actually seen
  # open.
  def battle_play_requested?
    (begin
      RPG2K_BATTLE_PLAY
    rescue NameError
      false
    end) == true
  end

  # When --rpg2k_battle_play is set (CI), once the fight --rpg2k_battle_troop
  # opened is up, *play* it: tap confirm until the enemy troop's HP falls and
  # the battle hands back to the map.
  #
  # --rpg2k_battle_troop alone only proves combat can be **entered** --
  # Scene::Battle's own [RPG2k-BATTLE] marker fires the instant its
  # backdrop/troop/actor sprites and status panel are built (see
  # Scene::Battle#start), before the party has been asked for a single
  # command. That is a much smaller claim than combat actually working.
  # Everything between the two is untested by it: the Battle/Auto
  # Battle/Escape options window, the per-actor Attack command, the
  # enemy-target cursor, the damage formula actually reaching a foe's HP, the
  # round animation, and the victory/defeat screen that hands the scene back
  # to the map.
  #
  # It drives that with real key presses -- RGSS::Input.press/.release, the
  # same synthetic-input mechanism RGSS::Input.trigger?/.press? already give
  # any RGSS-based scene (mruby-rgss/mrblib/lib.rb), and available here for
  # free since `Object.include RGSS` (this file's own first lines) makes the
  # bare `Input`/`Input::C` scene/battle.rb already calls *be*
  # RGSS::Input -- rather than by calling Scene::Battle's own methods
  # directly, unlike #headless_battle above: the command windows *are* what
  # is being tested here, so reaching past them into Game::Battle would test
  # only the part that already worked. Confirm is tapped rather than held
  # because Input.trigger? reports a trigger on the key's edge, so a held key
  # advances one window and then stalls on the next (see
  # mruby-mvjs/mrblib/mz.rb's own #maybe_battle_play_test, the MZ precedent
  # this is ported from).
  #
  # It relies on the default selections already landing on a valid action --
  # the options window's first row (Battle), each actor's first per-actor
  # command (Attack) and the target cursor's first entry (the first living
  # foe) -- rather than navigating there, exactly like the MZ precedent
  # relies on Attack/the default target. A project whose command order puts
  # something other than Attack first, or that reorders the options window,
  # would need a real driver, not this one.
  #
  # HP/alive are read off the live fight's own Game::Battle model's `enemies`
  # list (Game::Battle::Combatant#hp/#dead?), not the party's: what this
  # probe exists to prove is that the player's own attacks actually reduced
  # the *enemy* troop's HP -- a party that takes no damage from a weak troop
  # is still a real, working fight -- the same quantity MZ's own counterpart
  # sums off `$gameTroop.members()`.
  #
  # The report is one-shot, and lands the moment the battle actually ends
  # (Scene::Map#active_battle turns nil again, having been non-nil at least
  # once) rather than at the frame bound, so a fight that resolves early does
  # not stall the run.
  def maybe_battle_play_test
    return if @btl_play_done
    unless battle_play_requested?
      # The host sets RPG2K_BATTLE_PLAY once, before RPG2k.new (src/main.cxx, trace_host.cxx), so an unset or false
      # flag stays so: the per-frame lookup (a raised NameError where no host sets it) runs once.
      @btl_play_done = true
      return
    end

    scene = @scenes.last
    unless scene.is_a?(Scene::Map)
      # A defeat leaves the Map scene for the Game Over screen, so the
      # battle-nil report below never fires for a lost fight -- report it
      # here instead, once a fight has actually started.
      return unless @btl_play_started

      @btl_play_done = true
      RGSS::Input.release(RGSS::Input::C)
      $stderr.puts "[RPG2k-BTLPLAY] hp_before=#{@btl_play_hp0} " \
                   "hp_after=#{@btl_play_hp} alive=#{@btl_play_alive} " \
                   "damaged=#{@btl_play_damaged ? true : false} ended=true " \
                   "last_phase=#{@btl_play_last_phase.inspect} (left the map)"
      return
    end

    battle = scene.respond_to?(:active_battle) ? scene.active_battle : nil

    if battle.nil?
      # Either the fight has not opened yet -- #headless_battle_troop's
      # request rides the map's own interpreter and only actually opens on
      # the map's next #drive_battle call, same as a random encounter would
      # -- or it already has, and just closed. Only the latter is reportable;
      # the former is silently one more frame of waiting.
      return unless @btl_play_started

      @btl_play_done = true
      RGSS::Input.release(RGSS::Input::C)
      $stderr.puts "[RPG2k-BTLPLAY] hp_before=#{@btl_play_hp0} " \
                   "hp_after=#{@btl_play_hp} alive=#{@btl_play_alive} " \
                   "damaged=#{@btl_play_damaged ? true : false} ended=true " \
                   "last_phase=#{@btl_play_last_phase.inspect}"
      return
    end

    model = battle.ui.battle
    enemies = model.enemies
    hp = enemies.reduce(0) { |s, e| s + e.hp }
    alive = enemies.reject { |e| e.dead? }.size

    @btl_play_frame ||= 0
    if @btl_play_frame.zero?
      @btl_play_started = true
      @btl_play_hp0 = hp
      $stderr.puts "[RPG2k] auto battle play: troop hp #{@btl_play_hp0}"
    end
    @btl_play_frame += 1
    @btl_play_damaged ||= !@btl_play_hp0.nil? && @btl_play_hp0 > 0 && hp < @btl_play_hp0
    @btl_play_hp = hp
    @btl_play_alive = alive

    # Trace on change rather than on a timer: a fight that is progressing
    # prints a handful of lines (the phase moves along as each actor/round is
    # resolved), and one that is wedged prints nothing after the first --
    # which is the diagnosis (see mz.rb's identical reasoning).
    phase = battle.ui.phase
    if phase != @btl_play_last_phase
      @btl_play_last_phase = phase
      $stderr.puts "[RPG2k-BTLPLAY] phase #{phase}"
    end

    # Tap confirm: one frame down per period, released the rest of the time.
    RGSS::Input.release(RGSS::Input::C)
    RGSS::Input.press(RGSS::Input::C) if (@btl_play_frame % BATTLE_PLAY_TAP_PERIOD).zero?

    return if @btl_play_frame < BATTLE_PLAY_FRAMES

    @btl_play_done = true
    RGSS::Input.release(RGSS::Input::C)
    $stderr.puts "[RPG2k-BTLPLAY] hp_before=#{@btl_play_hp0} hp_after=#{@btl_play_hp} " \
                 "alive=#{@btl_play_alive} damaged=#{@btl_play_damaged ? true : false} " \
                 "ended=false last_phase=#{@btl_play_last_phase.inspect} " \
                 "(frame budget exhausted)"
  rescue StandardError => e
    $stderr.puts "[RPG2k] battle play error: #{e.message}"
  end

  # Frames between the walk probe's looks at the hero's tile: long enough for
  # a step at the slowest walking speed, so a tile that did not change means
  # the way is blocked.
  WALK_TEST_CHECK = 32

  # --rpg2k_walk_test=N: the frames to walk the map for, 0 when unset or
  # where no host sets the constant.
  def walk_test_frames
    RPG2K_WALK_TEST
  rescue NameError
    0
  end

  # --rpg2k_walk_test=N (test play): once the map is up, hold a direction
  # for N frames, turning to the next one whenever the hero's tile stops
  # changing, and tap confirm through any message or fight on the way, so a
  # headless run scrolls the map the way a player does. Reports once as
  # [RPG2k-WALK]: the tiles stepped and the frames the camera moved in.
  def maybe_walk_test
    return if @walk_done
    @walk_frames ||= walk_test_frames
    if @walk_frames <= 0
      @walk_done = true
      return
    end
    scene = @scenes.last
    return unless scene.is_a?(Scene::Map)

    # (not a constant: a host harness loads this file without RGSS::Input)
    dirs = (@walk_dirs ||= [RGSS::Input::RIGHT, RGSS::Input::DOWN, RGSS::Input::LEFT, RGSS::Input::UP])
    @walk_frame ||= 0
    @walk_dir ||= 0
    @walk_steps ||= 0
    @walk_scrolled ||= 0
    state = scene.state
    if @walk_frame.zero?
      @walk_at = [state.map_id, state.x, state.y]
      $stderr.puts "[RPG2k] walk test: #{@walk_frames} frames from map=#{state.map_id} x=#{state.x} y=#{state.y}"
    end
    @walk_frame += 1
    cam = scene.camera_position
    @walk_scrolled += 1 if @walk_cam && cam != @walk_cam
    @walk_cam = cam

    held = dirs[@walk_dir]
    RGSS::Input.release(RGSS::Input::C)
    if scene.message_window_open? || scene.active_battle
      RGSS::Input.release(held)
      @walk_held = nil
      RGSS::Input.press(RGSS::Input::C) if (@walk_frame % BATTLE_PLAY_TAP_PERIOD).zero?
    else
      if (@walk_frame % WALK_TEST_CHECK).zero?
        at = [state.map_id, state.x, state.y]
        if at == @walk_at
          RGSS::Input.release(held)
          @walk_held = nil
          @walk_dir = (@walk_dir + 1) % dirs.size
          held = dirs[@walk_dir]
        else
          @walk_steps += (at[1] - @walk_at[1]).abs + (at[2] - @walk_at[2]).abs if at[0] == @walk_at[0]
          @walk_at = at
        end
      end
      # (a press sets the key's trigger again: once a hold)
      RGSS::Input.press(held) unless @walk_held == held
      @walk_held = held
    end

    return if @walk_frame < @walk_frames

    @walk_done = true
    RGSS::Input.release(held)
    $stderr.puts "[RPG2k-WALK] frames=#{@walk_frame} steps=#{@walk_steps} scrolled=#{@walk_scrolled} " \
                 "map=#{state.map_id} x=#{state.x} y=#{state.y}"
  rescue StandardError => e
    @walk_done = true
    $stderr.puts "[RPG2k] walk test error: #{e.message}"
  end

  # --rpg2k_preview_map: the map id to preview, or nil when unset (0, the
  # default -- see src/main.cxx; map ids start at 1). Guarded the same way as
  # #native_test_play?: an undefined RPG2K_PREVIEW_MAP (the CRuby-only host
  # harnesses that load this file never define it) raises NameError, rescued
  # to nil.
  def preview_map_id
    RPG2K_PREVIEW_MAP.zero? ? nil : RPG2K_PREVIEW_MAP
  rescue NameError
    nil
  end

  # --rpg2k_map_editor / --rpg2k_chipset_editor: whether to open the named
  # debug tool right after New Game. Guarded the same way as #preview_map_id:
  # an undefined RPG2K_MAP_EDITOR/RPG2K_CHIPSET_EDITOR (the CRuby-only host
  # harnesses that load this file never define them) raises NameError,
  # rescued to false. Not given a value in this file: the compiled program
  # would keep that one, whatever src/main.cxx sets later.
  def map_editor?
    RPG2K_MAP_EDITOR
  rescue NameError
    false
  end

  def chipset_editor?
    RPG2K_CHIPSET_EDITOR
  rescue NameError
    false
  end

  # --rpg2k_preview_animation: the animation id to play back right after New
  # Game, or nil when unset (0, the default -- see src/main.cxx; animation
  # ids start at 1). Guarded the same way as #preview_map_id.
  def preview_animation_id
    RPG2K_PREVIEW_ANIMATION.zero? ? nil : RPG2K_PREVIEW_ANIMATION
  rescue NameError
    nil
  end

  # Path of an editor save slot, e.g. Save01.lsd. mruby here bundles no sprintf,
  # so the two-digit slot is zero-padded by hand. This is the one save file a slot
  # has: the engine's own Save<N>.lsd, on every build.
  def lsd_path slot = 1
    n = slot < 10 ? "0#{slot}" : "#{slot}"
    "#{GAME_DIR}/Save#{n}.lsd"
  end

  # Whether slot `slot` holds a save: its Save<N>.lsd, whether the engine wrote it or
  # a genuine editor did. Scene::Title's Continue asks this for slot 1 only; now that
  # Scene::SaveLoad lists all MAX_SAVE_SLOTS individually, each row asks about its own
  # slot through this same check -- see #any_save_exists? for "is there anything to
  # resume at all".
  def save_exists? slot = 1
    File.exist?(lsd_path(slot))
  rescue StandardError => e
    $stderr.puts "[RPG2k] save-slot check failed for slot #{slot}: #{e.message}"
    false
  end

  # Whether *any* of the MAX_SAVE_SLOTS slots holds a save -- what gates the
  # title screen's Continue entry (Scene::Title#continue_available?). Continue
  # opens the same Scene::SaveLoad file-select list New Game's sibling Save
  # command does, so it no longer matters *which* slot has the data, only that
  # at least one does.
  def any_save_exists?
    (1..MAX_SAVE_SLOTS).any? { |slot| save_exists?(slot) }
  end

  # Persist the running game state to a slot as Save<slot>.lsd.
  # A failed write fails the save,
  # so the player is told rather than silently keeping an older slot.
  def save_game state, slot = 1
    state.save_count += 1 # RPG2000 counts each save; written into the .lsd
    state.to_lsd(state.save_count, nil, slot, @db, @map_tree).save_to(lsd_path(slot))
    Game::DynRPG.save(state, slot)
    true
  rescue StandardError => e
    $stderr.puts "[RPG2k] Failed to save: #{e.message}"
    false
  end

  # Build a Game::State from a save slot, or nil when the slot is empty.
  #
  # Reads Save<slot>.lsd through the modelled LCF save schema (Game::State.from_lsd).
  # Native fields are authoritative; LegacyLsd migrates marked old saves
  # when loading. Old
  # Marshal `save<N>.mrb` saves are no longer read.
  #
  # Shared by #continue_game (which needs the one slot the player picked, or slot 1
  # for the event-triggered Open Load Menu -- see Scene::Map #perform_event_load) and
  # Scene::SaveLoad (which builds one of these per slot up front to show what each
  # row's Continue/overwrite target actually holds). Errors are logged and swallowed
  # rather than raised: a slot a caller merely wants to *preview* should degrade to
  # "empty" rather than crash the file-select screen over one unreadable file.
  # Continue save +slot+ once the scene has finished its frame; false when there is no such save.
  def load_after_frame(slot)
    return false unless File.exist?(lsd_path(slot))

    @load_after_frame = slot
    true
  end

  def load_save_state slot = 1
    return nil unless File.exist?(lsd_path(slot))
    save = File.open(lsd_path(slot), "rb") { |f| LCF::SaveData.new(f) }
    Game::State.from_lsd(@db, save)
  rescue StandardError => e
    $stderr.puts "[RPG2k] save slot #{slot} unreadable: #{e.message}"
    nil
  end

  # Continue: resume slot `slot`'s saved game and switch to its map. Defaults
  # to slot 1 for the event-triggered Open Load Menu (RPG2003's 5001, see
  # Scene::Map#perform_event_load), which -- unlike the title screen's own
  # Continue, routed through Scene::SaveLoad's file-select list -- targets a
  # single slot directly. Warns and stays put when the slot is empty.
  def continue_game slot = 1
    state = load_save_state(slot)
    unless state
      RGSS.warn_stub "Continue (no save data found)"
      return
    end
    Game::DynRPG.load(state, slot)
    release_views
    state.map = RGSS::Profiler.section(:"map.transition.load") { load_map state.map_id }
    # Reapply the Tile Substitution table the save carried for this map --
    # #load_map always builds a fresh, unsubstituted Game::Map (correct for
    # an ordinary map re-visit), but a genuine Continue on the same map
    # restores it, matching real RPG_RT's own SaveMapInfo.lower_tiles/
    # upper_tiles. See Game::State#tile_substitutions.
    state.map.restore_substitutions(*state.tile_substitutions)
    # apply_access: false -- a resumed save already carries its own
    # save/teleport/escape access (restored by Game::State.from_lsd
    # from whatever a prior Change Save/Teleport/Escape Access command left
    # it as), which re-deriving from the current map's tree here would
    # silently discard. See Scene::Map#initialize's own comment.
    scene = Scene::Map.new(self, state, apply_access: false)
    @scenes.each { |s| s.dispose if s.respond_to?(:dispose) }
    @scenes = [scene]
    # Same marker start_new_game emits, so a headless run resuming a save (see
    # --rpg2k_continue) can assert which map it landed on -- which for a save
    # comparison is the whole point: both runtimes must reach the same one.
    $stderr.puts "[RPG2k-MAP] map=#{state.map_id} x=#{state.x} y=#{state.y}"
  rescue StandardError => e
    $stderr.puts "[RPG2k] Failed to continue: #{e.message}"
    restore_top_view
  end

  # Fences around #bug_report_text so a reader (a human scrolling the log)
  # can tell exactly where the block starts and ends -- the same idea as
  # ERROR_DUMP_BEGIN/END (include/error_dump.hxx) for the crash-report path,
  # kept as distinct strings so the two kinds of report are never confused.
  BUG_REPORT_BEGIN = "----- BEGIN RPG MAKER CLONE BUG REPORT -----".freeze
  BUG_REPORT_END = "----- END RPG MAKER CLONE BUG REPORT -----".freeze

  # F8's report (see #main_loop): print the block between the fences above --
  # so a terminal player can copy it straight out -- and also save it to a
  # timestamped file next to the save data, for a player who cannot copy from
  # the log (a bundled window with no attached console). Best-effort: a
  # failure here must not take the game down over a report that only exists
  # to describe some *other* problem.
  def dump_bug_report
    report = bug_report_text
    $stderr.puts BUG_REPORT_BEGIN
    $stderr.puts report
    $stderr.puts BUG_REPORT_END
    path = "#{GAME_DIR}/bugreport_#{bug_report_stamp}.md"
    File.open(path, "w") { |f| f.write report }
    $stderr.puts "[RPG2k] Bug report written to #{path}"
  rescue StandardError => e
    $stderr.puts "[RPG2k] Failed to write bug report: #{e.message}"
  end

  # The Markdown body itself: which map the hero is standing on and where,
  # every live event on that map (Scene::Map#events -- id, position, facing,
  # graphic), and the recent runtime log (RGSS::ErrorReport.log_tail, the same
  # tee the crash-report path already carries -- see mruby-rgss/mrblib/
  # error_report.rb) for whatever led up to the moment F8 was pressed. Reads
  # `@scenes` for the current Scene::Map rather than assuming @scenes.last is
  # one, since a menu/battle/debug-menu screen can be on top of it; a title or
  # game-over screen has no Scene::Map at all, so that section is skipped
  # rather than raising. Each event line also carries its active page number
  # (Scene::Map#events' page_number:) and which interpreter, if any, is
  # currently running its commands (#bug_report_interp_text) -- a Parallel
  # Process's own background one (Scene::Map#parallel_interpreter_for) or the
  # foreground one (Scene::Map#interpreter) when this event is the one an On
  # Touch/On Talk/auto-start trigger most recently started; a plain marker
  # (page:, walking around) has neither and reads "idle". The foreground
  # interpreter also gets its own summary line, since it can be stuck on a
  # message/wait with no single event obviously to blame (a common event, a
  # battle-event page).
  def bug_report_text
    r = "# RPG Maker Clone bug report\n\n"
    r += "Paste this whole block into the bug report.\n\n"
    r += "## Run\n\n"
    r += "- game: #{@title}\n"
    r += "- test play: #{@test_play}\n\n"

    map_scene = @scenes.find { |s| s.is_a?(Scene::Map) }
    if map_scene
      state = map_scene.state
      r += "## Hero\n\n"
      r += "- map: #{state.map_id}"
      r += " (#{state.map.width}x#{state.map.height})" if state.map
      r += "\n"
      r += "- position: x=#{state.x} y=#{state.y} direction=#{state.direction}\n"
      state.party.actors.each do |a|
        r += "- #{a.name}: HP #{a.hp}/#{a.display_max_hp}" \
             " MP #{a.mp}/#{a.display_max_mp} Lv#{a.level}\n"
      end
      fg = map_scene.interpreter
      r += "\n## Interpreter\n\n"
      r += "- foreground: #{bug_report_interp_text(fg)}" \
           " event=#{fg.running? ? (fg.event_id || "(none)") : "-"}\n"
      r += "\n## Events on this map\n\n"
      if map_scene.events.empty?
        r += "(none)\n\n"
      else
        map_scene.events.each do |e|
          ch = e.char
          interp = map_scene.parallel_interpreter_for(e.id)
          kind = if interp
                   "parallel"
                 elsif fg.running? && fg.event_id == e.id
                   interp = fg
                   "foreground"
                 end
          r += "- id=#{e.id} x=#{ch.x} y=#{ch.y} direction=#{ch.direction}" \
               " graphic=#{ch.graphic_name.inspect}(#{ch.graphic_index})" \
               " page=#{e.page_number}" \
               " interpreter=#{kind ? "#{kind} #{bug_report_interp_text(interp)}" : "idle"}\n"
        end
        r += "\n"
      end
    else
      r += "## Hero\n\nNo map is active (current scene: #{@scenes.last.class}).\n\n"
    end

    log = RGSS::ErrorReport.log_tail
    r += "## Recent log\n\n```\n#{log}```\n\n" unless log.empty?
    r
  end

  # "running idx=4/12 call_depth=0", "waiting(:message) idx=..." or "idle" for
  # an interpreter that has never started / has nothing left to run --
  # Game::Interpreter#diagnostic_position's raw [index, size, call_depth]
  # turned into the one-line summary #bug_report_text puts next to the
  # foreground interpreter and each event that owns one.
  def bug_report_interp_text(interp)
    return "idle" unless interp && interp.running?
    pos = interp.diagnostic_position
    return "idle" unless pos
    state = interp.waiting? ? "waiting(#{interp.wait_kind})" : "running"
    "#{state} idx=#{pos.index}/#{pos.size} call_depth=#{pos.call_depth}"
  end

  # "YYYYMMDD_HHMMSS", filesystem-safe and sortable, so repeated F8 presses in
  # one session each get their own file instead of clobbering the last.
  def bug_report_stamp
    t = Time.now
    "%04d%02d%02d_%02d%02d%02d" % [t.year, t.month, t.day, t.hour, t.min, t.sec]
  end

  # RPG_RT's number for a scene (the DynRPG SDK's RPG::Scene), or nil. Its shop and hero naming
  # screens are part of the map here.
  def dynrpg_scene(scene)
    case scene
    when Scene::Map then 0
    when Scene::Menu, Scene::ItemMenu, Scene::SkillMenu, Scene::EquipMenu, Scene::StatusMenu, Scene::Order then 1
    when Scene::Battle then 2
    when Scene::SaveLoad then 5
    when Scene::Title then Game::DynRPG::Bridge::TITLE
    when Scene::GameOver then 7
    else scene.dynrpg_scene_id
    end
  end

  def main_loop
    RGSS::Profiler.frame do
      RGSS::Profiler.section(:"scene.update") do
        # F12 is RPG_RT's "return to title" hotkey: it works from any scene
        # (map, menu, game over, ...), not just ones that offer it as a menu
        # command, so it is checked here rather than in an individual scene.
        # Reuses the same teardown/rebuild return_to_title already does for
        # the "End Game" menu command and the Game Over screen.
        return_to_title if Input.trigger?(Input::F12)
        # F8 dumps a bug report -- checked here for the same reason as F12
        # above (works from any scene). Unlike F9/Ctrl/Shift (see
        # #try_open_debug_menu and Scene::Map's Test Play cheats) this is
        # NOT gated on test_play: a released game's players are exactly who
        # needs a way to hand over what the hero/map/events looked like when
        # something went wrong.
        dump_bug_report if Input.trigger?(Input::F8)
        # --rpg2k_battle_play (CI): tap confirm through the fight
        # --rpg2k_battle_troop opened, before the scene reads this frame's
        # input -- Input.trigger? needs the press set before #update runs,
        # not after (mruby-mvjs/mrblib/mz.rb's own driver instead sets it
        # after its own per-frame pump, because MZ's `Input` is a *copy*
        # `sync_input` pushes RGSS state into once a frame; rpg2k has no such
        # translation layer, `Input` here already *is* RGSS::Input, so the
        # press has to land before this same frame's #update, not the next
        # one's).
        maybe_battle_play_test
        maybe_walk_test
        @scenes.last.update
        if @load_after_frame
          slot = @load_after_frame
          @load_after_frame = nil
          continue_game(slot)
        end
        Game::DynRPG::Bridge.frame(dynrpg_scene(@scenes.last))
      end
      RGSS::Profiler.section(:"input.update") { Input.update }
      Graphics.update
    end
  end

  def start
    loop do
      main_loop
    end
  rescue RGSS::Timeout
  end
end
