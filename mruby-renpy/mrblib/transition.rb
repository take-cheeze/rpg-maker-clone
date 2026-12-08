# Transitions beyond Dissolve/Fade (renpy.org/doc/html/transitions.html):
# MoveTransition and its move/ease/movein/moveout family, the CropMove and
# PushMove wipes, slides and irises, screen punches, and the approximated
# Pixellate/ComposeTransition/MultipleTransition. runtime.rb's
# start_transition hands every kind but dissolve and fade to start_motion.
module Renpy
  # Ren'Py's offscreen* enter/leave transforms, by direction.
  OFFSCREEN = { "offscreenleft" => "left", "offscreenright" => "right",
                "offscreentop" => "top", "offscreenbottom" => "bottom" }.freeze
  CROP_MODES = %w[wipeleft wiperight wipeup wipedown slideleft slideright slideup slidedown
                  slideawayleft slideawayright slideawayup slideawaydown irisin irisout].freeze
  PUSH_MODES = %w[pushleft pushright pushup pushdown].freeze

  # The built-in names as the calls 00definitions.rpy defines them with.
  MORE_TRANSITIONS = {
    "move" => "MoveTransition(0.5)",
    "ease" => "MoveTransition(0.5, time_warp=_warper.ease)",
    "pixellate" => "Pixellate(1.0, 5)",
    "vpunch" => "Punch(0.275, y)",
    "hpunch" => "Punch(0.275, x)"
  }
  %w[left right top bottom].each do |d|
    MORE_TRANSITIONS["movein#{d}"] = "MoveTransition(0.5, enter=offscreen#{d})"
    MORE_TRANSITIONS["moveout#{d}"] = "MoveTransition(0.5, leave=offscreen#{d})"
    MORE_TRANSITIONS["easein#{d}"] = "MoveTransition(0.5, enter=offscreen#{d}, time_warp=_warper.ease)"
    MORE_TRANSITIONS["easeout#{d}"] = "MoveTransition(0.5, leave=offscreen#{d}, time_warp=_warper.ease)"
  end
  (CROP_MODES - %w[irisin irisout]).each { |m| MORE_TRANSITIONS[m] = "CropMove(1.0, \"#{m}\")" }
  MORE_TRANSITIONS["irisin"] = 'CropMove(1.0, "irisin")'
  MORE_TRANSITIONS["irisout"] = 'CropMove(1.0, "irisout")'
  PUSH_MODES.each { |m| MORE_TRANSITIONS[m] = "PushMove(1.0, \"#{m}\")" }
  MORE_TRANSITIONS.freeze

  # Positional and keyword arguments of a call's argument text.
  def self.transition_args(src)
    pos = []
    kw = {}
    split_args(src).each do |a|
      km = a.match(/\A([A-Za-z_]\w*)\s*=\s*(.*)\z/m)
      if km.nil?
        pos.push(a)
      else
        kw[km[1]] = km[2].strip
      end
    end
    [pos, kw]
  end

  # transition_spec for everything but Dissolve/Fade: { kind: "move",
  # frames:, warp:, enter:, leave: }, { kind: "crop", frames:, mode: },
  # { kind: "punch", frames:, axis: }; :approx carries the log line of a
  # transition only approximated. nil for anything else.
  def self.motion_spec(src)
    m = src.match(/\A(MoveTransition|CropMove|PushMove|Pixellate|Punch|ComposeTransition|MultipleTransition)\s*\((.*)\)\z/m)
    return nil if m.nil?
    pos, kw = transition_args(m[2])
    case m[1]
    when "MoveTransition"
      f = transition_frames(pos[0] || kw["time"])
      return nil if f.nil?
      warp = kw["time_warp"].to_s.sub(/\A_warper\./, "")
      warp = "linear" unless ATL::WARPERS.include?(warp)
      { kind: "move", frames: f, warp: warp, enter: OFFSCREEN[kw["enter"].to_s],
        leave: OFFSCREEN[kw["leave"].to_s] }
    when "CropMove", "PushMove"
      f = transition_frames(pos[0] || kw["time"])
      mode = literal_of(pos[1] || kw["mode"]) || (m[1] == "CropMove" ? "slideright" : "pushright")
      return nil if f.nil? || !(CROP_MODES.include?(mode) || PUSH_MODES.include?(mode))
      { kind: "crop", frames: f, mode: mode }
    when "Pixellate"
      f = transition_frames(pos[0] || kw["time"])
      return nil if f.nil?
      { kind: "dissolve", frames: f, approx: "Pixellate approximated as a dissolve" }
    when "Punch"
      { kind: "punch", frames: transition_frames(pos[0]), axis: pos[1] }
    when "ComposeTransition"
      inner = transition_spec(pos[0] || kw["trans"])
      return nil if inner.nil? || inner[:kind] == "none"
      inner.merge(approx: "ComposeTransition: before/after not applied")
    else
      # MultipleTransition([False, t1, scene, t2, True]): the transitions sit
      # at the odd places; the intermediate scenes are not drawn here.
      list = pos[0].to_s.strip.match(/\A\[(.*)\]\z/m)
      return nil if list.nil?
      items = split_args(list[1])
      return nil if items.size < 3
      inner = transition_spec(items[items.size - 2])
      return nil if inner.nil? || inner[:kind] == "none"
      inner.merge(approx: "MultipleTransition: intermediate scenes skipped; last transition only")
    end
  end

  # Frames a spec runs for; 0 for none.
  def self.transition_total(spec)
    return 0 if spec[:kind] == "none"
    return spec[:out] + spec[:hold] + spec[:in] if spec[:kind] == "fade"
    spec[:frames]
  end

  # Where an image of size w x h sits off the screen edge `dir`, keeping
  # the other coordinate of `at`.
  def self.offscreen(dir, at, w, h, scr_w, scr_h)
    case dir
    when "left" then [-w, at[1]]
    when "right" then [scr_w, at[1]]
    when "top" then [at[0], -h]
    else [at[0], scr_h]
    end
  end

  # Old- and new-screen still placement for a crop/push mode at progress p
  # (0..1): [[old x, y, src x, y, w, h], [new ...]], either nil when that
  # still is not drawn (the live screen shows through instead).
  def self.crop_frame(mode, p, w, h)
    px = (w * p).round
    py = (h * p).round
    full = ->(x, y) { [x, y, 0, 0, w, h] }
    case mode
    when "wiperight" then [[px, 0, px, 0, w - px, h], nil]
    when "wipeleft" then [[0, 0, 0, 0, w - px, h], nil]
    when "wipedown" then [[0, py, 0, py, w, h - py], nil]
    when "wipeup" then [[0, 0, 0, 0, w, h - py], nil]
    when "slideright" then [full.call(0, 0), full.call(px - w, 0)]
    when "slideleft" then [full.call(0, 0), full.call(w - px, 0)]
    when "slidedown" then [full.call(0, 0), full.call(0, py - h)]
    when "slideup" then [full.call(0, 0), full.call(0, h - py)]
    when "slideawayright" then [full.call(px, 0), nil]
    when "slideawayleft" then [full.call(-px, 0), nil]
    when "slideawaydown" then [full.call(0, py), nil]
    when "slideawayup" then [full.call(0, -py), nil]
    when "pushright" then [full.call(px, 0), full.call(px - w, 0)]
    when "pushleft" then [full.call(-px, 0), full.call(w - px, 0)]
    when "pushdown" then [full.call(0, py), full.call(0, py - h)]
    when "pushup" then [full.call(0, -py), full.call(0, h - py)]
    when "irisout"
      # A centred rectangle of the new screen grows over the old one.
      rw = px
      rh = py
      [full.call(0, 0), [(w - rw) / 2, (h - rh) / 2, (w - rw) / 2, (h - rh) / 2, rw, rh]]
    else
      # irisin: the old screen shrinks into the centre over the new one.
      rw = w - px
      rh = h - py
      [[(w - rw) / 2, (h - rh) / 2, (w - rw) / 2, (h - rh) / 2, rw, rh], nil]
    end
  end

  # vpunch/hpunch's Move((0, 10), (0, -10), .10, bounce=True, repeat=True):
  # the offset bouncing between +10 and -10 pixels every 0.1s.
  def self.punch_offset(frame)
    leg = TRANSITION_FPS / 10
    ph = frame % (2 * leg)
    ph < leg ? 10 - 20 * ph / leg : -10 + 20 * (ph - leg) / leg
  end
end

class RenpyVN
  class PlayScene
    # Where each tagged sprite is before a change, for a move transition:
    # tag => [x, y, bitmap, z, zoom_x, zoom_y, opacity].
    def sprite_snapshot
      out = {}
      @shown.each do |tag, spr|
        out[tag] = [spr.x.to_i, spr.y.to_i, spr.bitmap, spr.z, spr.zoom_x, spr.zoom_y, spr.opacity]
      end
      out
    end

    # Sets up a move, crop or punch transition; true when it is running.
    def start_motion(name, spec, old, total)
      before = @trans_pos || {}
      @trans_pos = nil
      t = { spec: spec, frame: 0, total: total, motion: true, temps: [], moves: [] }
      if spec[:kind] == "move"
        old.dispose unless old.nil?
        plan_moves(t, spec, before)
        if t[:moves].empty?
          $stderr.puts "[RENPY-WITH] #{name}: nothing moved (instant)"
          return false
        end
      else
        cur = RGSS::Graphics.snap_to_bitmap
        if cur.nil?
          old.dispose unless old.nil?
          $stderr.puts "[RENPY-WITH] #{name}: no screen snapshot on this backend; instant cut"
          return false
        end
        if spec[:kind] == "punch"
          # The shaken new screen over black, as Ren'Py's uncovered edge.
          old.dispose unless old.nil?
          w = RGSS::Graphics.width
          h = RGSS::Graphics.height
          old = RGSS::Bitmap.new(w, h)
          old.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
        end
        t[:old] = still(old || cur, TRANSITION_Z)
        t[:new] = still(cur, TRANSITION_Z + 1)
      end
      @trans = t
      draw_motion
      what = spec[:kind] == "move" ? "#{spec[:warp]}#{move_ends(spec)}" : spec[:mode] || "#{spec[:axis]} punch"
      $stderr.puts "[RENPY-WITH] #{spec[:kind]} #{what} #{total} frames#{[spec[:kind], spec[:mode]].include?(name) ? '' : " (#{name})"}"
      true
    end

    def move_ends(spec)
      (spec[:enter].nil? ? "" : " enter #{spec[:enter]}") + (spec[:leave].nil? ? "" : " leave #{spec[:leave]}")
    end

    def still(bitmap, z)
      spr = RGSS::Sprite.new
      spr.bitmap = bitmap
      spr.z = z
      spr
    end

    # Sprites whose position changed slide; with enter/leave, ones that
    # appeared come in from, and ones that went away leave through, that
    # screen edge (others cut, as in Ren'Py). ATL-driven sprites keep
    # their own motion.
    def plan_moves(t, spec, before)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      @shown.each do |tag, spr|
        next if @atl.key?(tag)
        to = [spr.x.to_i, spr.y.to_i]
        o = before[tag]
        if o.nil?
          next if spec[:enter].nil?
          b = spr.bitmap
          from = Renpy.offscreen(spec[:enter], to, b.width, b.height, w, h)
        else
          from = [o[0], o[1]]
          next if from == to
        end
        add_move(t, tag, spr, from, to)
      end
      return if spec[:leave].nil?
      before.each do |tag, o|
        next if @shown.key?(tag) || o[2].nil?
        ghost = RGSS::Sprite.new(@viewport)
        ghost.bitmap = o[2]
        ghost.z = o[3]
        ghost.zoom_x = o[4]
        ghost.zoom_y = o[5]
        ghost.opacity = o[6]
        t[:temps].push(ghost)
        from = [o[0], o[1]]
        add_move(t, tag, ghost, from, Renpy.offscreen(spec[:leave], from, o[2].width, o[2].height, w, h))
      end
    end

    def add_move(t, tag, spr, from, to)
      t[:moves].push([spr, from, to])
      $stderr.puts "[RENPY-MOVE] #{tag} #{from[0]},#{from[1]} -> #{to[0]},#{to[1]}"
    end

    def draw_motion
      t = @trans
      sp = t[:spec]
      f = t[:frame]
      case sp[:kind]
      when "move"
        k = Renpy::ATL.warp(sp[:warp], f.to_f / t[:total])
        t[:moves].each do |m|
          m[0].x = m[1][0] + ((m[2][0] - m[1][0]) * k).round
          m[0].y = m[1][1] + ((m[2][1] - m[1][1]) * k).round
        end
      when "punch"
        d = Renpy.punch_offset(f)
        t[:new].x = sp[:axis] == "x" ? d : 0
        t[:new].y = sp[:axis] == "x" ? 0 : d
      else
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        place_still(t[:old], Renpy.crop_frame(sp[:mode], f.to_f / t[:total], w, h)[0])
        place_still(t[:new], Renpy.crop_frame(sp[:mode], f.to_f / t[:total], w, h)[1])
      end
    end

    def place_still(spr, at)
      if at.nil?
        spr.visible = false
        return
      end
      spr.visible = true
      spr.x = at[0]
      spr.y = at[1]
      spr.src_rect = RGSS::Rect.new(at[2], at[3], at[4], at[5])
    end

    # The end of a motion: moved sprites land where the change put them;
    # leaving ghosts and the stills go away.
    def finish_motion(t)
      t[:moves].each do |m|
        m[0].x = m[2][0]
        m[0].y = m[2][1]
      end
      t[:temps].each(&:dispose)
      stills = [t[:old], t[:new]].compact
      # With no held old screen both stills share the one snapshot.
      stills.map(&:bitmap).uniq.each(&:dispose)
      stills.each(&:dispose)
    end
  end
end
