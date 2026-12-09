# Transitions beyond Dissolve/Fade (renpy.org/doc/html/transitions.html):
# MoveTransition and its move/ease/movein/moveout family, the CropMove and
# PushMove wipes, slides and irises, screen punches, Pixellate,
# ImageDissolve, ComposeTransition and MultipleTransition. runtime.rb's
# run_transition hands every kind but dissolve and fade to start_motion.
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

  # AlphaDissolve's soft edge, as an ImageDissolve ramp.
  ALPHA_RAMP = 128

  # Widest an ImageDissolve mask is inverted at: the inversion is a Ruby
  # pixel loop, and _transition_alpha samples the mask stretched anyway.
  MASK_INVERT_WIDTH = 256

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

  # A built-in or `define`d transition name as the call it stands for;
  # anything else unchanged. The cap stops a define loop.
  def self.defined_transition(src, defs)
    8.times do
      src = TRANSITIONS[src] || MORE_TRANSITIONS[src] || src
      break if defs.nil? || !defs.key?(src)
      src = defs[src].to_s.strip
    end
    src
  end

  # transition_spec for everything but Dissolve/Fade: { kind: "move",
  # frames:, warp:, enter:, leave: }, { kind: "crop", frames:, mode: },
  # { kind: "punch", frames:, axis: }, { kind: "pixellate", frames:,
  # steps: }, { kind: "imagedissolve", frames:, mask:, ramp:, reverse: },
  # { kind: "compose", frames:, trans:, before:, after: } and
  # { kind: "multiple", frames:, phases: [[spec, screen, source], ...] };
  # :approx carries the log line of a transition only approximated. nil for
  # anything else.
  def self.motion_spec(src, defs = nil)
    m = src.match(/\A(MoveTransition|CropMove|PushMove|Pixellate|Punch|ComposeTransition|MultipleTransition|ImageDissolve|AlphaDissolve)\s*\((.*)\)\z/m)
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
      n = (pos[1] || kw["steps"]).to_s.strip
      return nil if f.nil? || !n.match?(/\A\d+\z/) || n.to_i < 1
      { kind: "pixellate", frames: f, steps: n.to_i }
    when "Punch"
      { kind: "punch", frames: transition_frames(pos[0]), axis: pos[1] }
    when "ImageDissolve"
      f = transition_frames(pos[1] || kw["time"])
      ramp = (pos[2] || kw["ramp"] || "5").to_s.strip
      return nil if f.nil? || !ramp.match?(/\A\d+\z/)
      { kind: "imagedissolve", frames: f, mask: (pos[0] || kw["image"]).to_s, ramp: ramp.to_i,
        reverse: (pos[3] || kw["reverse"]) == "True" }
    when "AlphaDissolve"
      # The control's animation is not played: its first frame's brightness
      # shapes an ImageDissolve, a plain dissolve when it does not draw.
      f = transition_frames(pos[1] || kw["delay"] || "0.0")
      return nil if f.nil?
      { kind: "imagedissolve", frames: f, mask: (pos[0] || kw["control"]).to_s, ramp: ALPHA_RAMP,
        reverse: (pos[3] || kw["reverse"]) == "True", approx: "AlphaDissolve: control drawn as a still mask" }
    when "ComposeTransition"
      compose_spec(pos[0] || kw["trans"], pos[1] || kw["before"], pos[2] || kw["after"], defs)
    else
      multiple_spec(pos[0] || kw["args"], defs)
    end
  end

  # ComposeTransition(trans, before, after) with before/after a move or a
  # dissolve under a dissolving trans; a move or wipe/slide trans takes
  # the sides' moves (compose_inner); any other mix runs trans alone.
  def self.compose_spec(trans, before, after, defs)
    inner = transition_spec(trans, defs)
    return nil if inner.nil?
    return inner if before.nil? && after.nil?
    sides = [before, after].map do |x|
      sp = x.nil? ? nil : transition_spec(x, defs)
      !sp.nil? && %w[move dissolve].include?(sp[:kind]) ? sp : nil
    end
    unless inner[:kind] == "dissolve" && !(sides[0].nil? && sides[1].nil?)
      return nil if inner[:kind] == "none"
      mixed = compose_inner(inner, sides)
      return mixed unless mixed.nil?
      return inner.merge(approx: "ComposeTransition: before/after not applied")
    end
    f = ([inner] + sides.compact).map { |sp| sp[:frames] }.max
    { kind: "compose", frames: f, trans: inner, before: sides[0], after: sides[1] }
  end

  # MultipleTransition([False, t1, scene1, t2, True]): screens at the even
  # places, the transition into each at the odd place before it. An
  # unknown transition is an instant phase; a nested MultipleTransition
  # runs only its last phase, so sequences never nest.
  def self.multiple_spec(arg, defs)
    list = arg.to_s.strip.match(/\A[\[(](.*)[\])]\z/m)
    return nil if list.nil?
    items = split_args(list[1])
    return nil if items.size < 3 || items.size % 2 == 0
    phases = []
    nested = false
    i = 1
    while i < items.size
      sp = transition_spec(items[i], defs) || { kind: "none" }
      if sp[:kind] == "multiple"
        nested = true
        sp = sp[:phases].last[0]
      end
      phases.push([sp, items[i + 1], items[i]])
      i += 2
    end
    out = { kind: "multiple", frames: phases.inject(0) { |a, ph| a + transition_total(ph[0]) }, phases: phases }
    out[:approx] = "MultipleTransition: a nested MultipleTransition runs its last phase only" if nested
    out
  end

  # A move or crop trans under move sides: the move takes their enter and
  # leave, the crop moves the live sprites under its stills. Dissolve
  # sides are dropped (logged). nil when no side moves.
  def self.compose_inner(inner, sides)
    return nil unless %w[move crop].include?(inner[:kind])
    mv = compose_move({ before: sides[0], after: sides[1] })
    return nil if mv.nil?
    note = sides.compact.any? { |sp| sp[:kind] == "dissolve" } ? "; dissolve side not applied" : ""
    out = if inner[:kind] == "move"
            inner.merge(enter: inner[:enter] || mv[:enter], leave: inner[:leave] || mv[:leave])
          else
            inner.merge(move: mv)
          end
    out.merge(approx: "ComposeTransition: #{inner[:kind]} with the before/after moves#{note}")
  end

  # Frames a spec runs for; 0 for none.
  def self.transition_total(spec)
    return 0 if spec[:kind] == "none"
    return spec[:out] + spec[:hold] + spec[:in] if spec[:kind] == "fade"
    spec[:frames]
  end

  # Pixellate's [new screen?, block size] at frame f: blocks of 2**1 up to
  # 2**steps over the old screen in the first half, then back down over
  # the new one, as Ren'Py's Pixellate steps them.
  def self.pixellate_block(f, total, steps)
    k = total <= 0 ? 2 * steps : f * 2 * steps / total + 1
    k = 2 * steps if k > 2 * steps
    e = k > steps ? 2 * steps - k + 1 : k
    # Past 2**10 every block covers the whole screen anyway.
    [k > steps, 1 << (e > 10 ? 10 : e)]
  end

  def self.progress(f, total)
    return 1.0 if total <= 0 || f >= total
    f.to_f / total
  end

  # How much of the old screen a compose shows at frame f. trans crosses
  # from what `before` shows to what `after` shows; None is the old screen
  # before and the new one after, a dissolve crosses over, and a move is
  # its sprites moving on the live (new) layer.
  def self.compose_old_weight(spec, f)
    p = progress(f, spec[:trans][:frames])
    (1.0 - p) * side_old_weight(spec[:before], f, 1.0) + p * side_old_weight(spec[:after], f, 0.0)
  end

  def self.side_old_weight(side, f, none)
    return none if side.nil?
    side[:kind] == "dissolve" ? 1.0 - progress(f, side[:frames]) : 0.0
  end

  # The move a compose runs on the live sprites: its leave from before,
  # its enter from after; nil when neither side moves.
  def self.compose_move(spec)
    b = spec[:before]
    a = spec[:after]
    b = nil unless !b.nil? && b[:kind] == "move"
    a = nil unless !a.nil? && a[:kind] == "move"
    return nil if a.nil? && b.nil?
    one = a || b
    { kind: "move", frames: [a, b].compact.map { |sp| sp[:frames] }.max, warp: one[:warp],
      enter: (a && a[:enter]) || (b && b[:enter]), leave: (b && b[:leave]) || (a && a[:leave]) }
  end

  # A `renpy.with_statement(t)` / `renpy.transition(t)` python line as
  # [function, transition text]; nil for any other line.
  def self.transition_call(text)
    m = text.to_s.strip.match(/\Arenpy\.(with_statement|transition)\((.*)\)\z/m)
    return nil if m.nil?
    pos, kw = transition_args(m[2])
    [m[1], pos[0] || kw["trans"] || "None"]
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

  # A slide/push's old still minus the part the new screen (full-size at
  # nx, ny, sliding along one axis) covers, for the live-layer slide; nil
  # when nothing of it shows.
  def self.clip_old(at, nx, ny, w, h)
    x0 = at[0]
    y0 = at[1]
    x1 = x0 + at[4]
    y1 = y0 + at[5]
    if nx > 0
      x1 = nx if x1 > nx
    elsif nx < 0
      x0 = nx + w if x0 < nx + w
    elsif ny > 0
      y1 = ny if y1 > ny
    elsif ny < 0
      y0 = ny + h if y0 < ny + h
    else
      return nil
    end
    return nil if x1 <= x0 || y1 <= y0
    [x0, y0, at[2] + x0 - at[0], at[3] + y0 - at[1], x1 - x0, y1 - y0]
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

    # Sets up every kind but dissolve and fade; true when it is running.
    def start_motion(name, spec, old, total)
      return start_sequence(name, spec, old) if spec[:kind] == "multiple"
      before = @trans_pos || {}
      @trans_pos = nil
      t = { spec: spec, frame: 0, total: total, motion: true, temps: [], moves: [], bmps: [] }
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
        t[:bmps] = [old, cur].compact
        start_stills(t, spec, old || cur, cur, before)
      end
      @trans = t
      draw_motion
      what = motion_what(t)
      $stderr.puts "[RENPY-WITH] #{spec[:kind]} #{what} #{total} frames#{[spec[:kind], spec[:mode]].include?(name) ? '' : " (#{name})"}"
      true
    end

    # The sprites a still-based kind draws over the live screen: old is
    # the screen before the change, cur the screen after it.
    def start_stills(t, spec, old, cur, before)
      z = TRANSITION_Z
      case spec[:kind]
      when "punch"
        # The shaken new screen over black, as Ren'Py's uncovered edge.
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        black = RGSS::Bitmap.new(w, h)
        black.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
        t[:bmps].push(black)
        t[:old] = still(black, z)
        t[:new] = still(cur, z + 1)
      when "pixellate"
        work = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
        t[:bmps].push(work)
        t[:src] = [old, cur]
        t[:old] = still(work, z)
      when "imagedissolve"
        t[:map] = transition_mask(spec)
        t[:bmps].push(t[:map]) unless t[:map].nil?
        t[:old] = still(old, z)
      when "compose"
        t[:move] = Renpy.compose_move(spec)
        plan_moves(t, t[:move], before) unless t[:move].nil?
        t[:old] = still(old, z)
      else
        unless spec[:move].nil?
          t[:move] = spec[:move]
          plan_moves(t, t[:move], before)
        end
        t[:old] = still(old, z)
        if live_slide?(spec[:mode])
          # The live layer slides in under the clipped old still, so its
          # ATL keeps playing; windows outside the layer stay put.
          t[:live] = true
        else
          t[:new] = still(cur, z + 1)
        end
      end
    end

    def motion_what(t)
      sp = t[:spec]
      case sp[:kind]
      when "move" then "#{sp[:warp]}#{move_ends(sp)}"
      when "punch" then "#{sp[:axis]} punch"
      when "pixellate" then "#{sp[:steps]} steps"
      when "imagedissolve" then "#{sp[:mask]} ramp #{sp[:ramp]}#{sp[:reverse] ? ' reverse' : ''}"
      when "compose"
        "dissolve before #{side_name(sp[:before])} after #{side_name(sp[:after])}"
      else "#{sp[:mode]}#{t[:live] ? ' live layer' : ''}#{t[:move].nil? ? '' : ' + ' + side_name(t[:move])}"
      end
    end

    def side_name(side)
      return "None" if side.nil?
      side[:kind] == "move" ? "move#{move_ends(side)}" : "dissolve"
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

    # A slide or push over a layer with ATL playing draws the layer itself
    # as the new screen, so the sprites keep animating.
    def live_slide?(mode)
      return false unless mode.to_s.match?(/\A(slide|push)(left|right|up|down)\z/)
      @atl.each_value { |pl| return true unless pl.done? }
      false
    end

    # ImageDissolve's control image as a _transition_alpha map. That map
    # gives way dark-first, Ren'Py's ImageDissolve white-first unless
    # reverse, so the default inverts it. nil (a plain dissolve) when it
    # does not load.
    def transition_mask(spec)
      ds = Renpy.displayable_spec(@project, spec[:mask], 0)
      bad = Renpy.image_unsupported(ds)
      unless bad.nil?
        $stderr.puts "[RENPY-WITH] ImageDissolve #{spec[:mask]}: #{bad}; dissolving instead"
        return nil
      end
      map = build_image(ds, RGSS::Graphics.width, RGSS::Graphics.height)
      spec[:reverse] ? map : inverted_mask(map)
    rescue StandardError => e
      $stderr.puts "[RENPY-WITH] ImageDissolve #{spec[:mask]} failed to load: #{e.message}; dissolving instead"
      nil
    end

    def inverted_mask(map)
      return map if map.width < 1 || map.height < 1
      w = map.width > Renpy::MASK_INVERT_WIDTH ? Renpy::MASK_INVERT_WIDTH : map.width
      h = map.height * w / map.width
      h = 1 if h < 1
      out = RGSS::Bitmap.new(w, h)
      out.stretch_blt(RGSS::Rect.new(0, 0, w, h), map, RGSS::Rect.new(0, 0, map.width, map.height))
      map.dispose
      h.times do |y|
        w.times do |x|
          v = 255 - out.get_pixel(x, y).red.to_i
          out.set_pixel(x, y, RGSS::Color.new(v, v, v, 255))
        end
      end
      out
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
        draw_moves(t, sp, f)
      when "punch"
        d = Renpy.punch_offset(f)
        t[:new].x = sp[:axis] == "x" ? d : 0
        t[:new].y = sp[:axis] == "x" ? 0 : d
      when "pixellate"
        # mosaic_blt is a full-screen pass, so only when the block changes.
        blk = Renpy.pixellate_block(f, t[:total], sp[:steps])
        return if t[:block] == blk
        t[:block] = blk
        t[:old].bitmap.mosaic_blt(t[:src][blk[0] ? 1 : 0], blk[1])
      when "imagedissolve"
        p = Renpy.progress(f, t[:total])
        if !t[:map].nil? && !t[:old].bitmap._transition_alpha(t[:map], p, sp[:ramp] / 256.0)
          $stderr.puts "[RENPY-WITH] ImageDissolve: the snapshot has no alpha to shape; dissolving instead"
          t[:map] = nil
        end
        t[:old].opacity = 255 - (255 * p).to_i if t[:map].nil?
      when "compose"
        draw_moves(t, t[:move], f) unless t[:move].nil?
        t[:old].opacity = (255 * Renpy.compose_old_weight(sp, f)).round
      else
        draw_moves(t, t[:move], f) unless t[:move].nil?
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        at = Renpy.crop_frame(sp[:mode], f.to_f / t[:total], w, h)
        if t[:live]
          @viewport.ox = -at[1][0]
          @viewport.oy = -at[1][1]
          place_still(t[:old], Renpy.clip_old(at[0], at[1][0], at[1][1], w, h))
        else
          place_still(t[:old], at[0])
          place_still(t[:new], at[1])
        end
      end
    end

    def draw_moves(t, spec, f)
      k = Renpy::ATL.warp(spec[:warp], Renpy.progress(f, spec[:frames]))
      t[:moves].each do |m|
        m[0].x = m[1][0] + ((m[2][0] - m[1][0]) * k).round
        m[0].y = m[1][1] + ((m[2][1] - m[1][1]) * k).round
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
    # leaving ghosts, the stills and their bitmaps go away.
    def finish_motion(t)
      t[:moves].each do |m|
        m[0].x = m[2][0]
        m[0].y = m[2][1]
      end
      if t[:live]
        @viewport.ox = 0
        @viewport.oy = 0
      end
      t[:temps].each(&:dispose)
      [t[:old], t[:new]].compact.each(&:dispose)
      t[:bmps].uniq.each(&:dispose)
    end

    # MultipleTransition: each phase runs as its own transition from the
    # screen the last one ended on to a cover sprite showing its scene (the
    # live screen for True). Confirm skips the rest of the sequence.
    def start_sequence(name, spec, old)
      @trans_seq = { phases: spec[:phases], idx: 0, cover: nil, pos: @trans_pos }
      @trans_pos = nil
      $stderr.puts "[RENPY-WITH] multiple #{spec[:phases].size} phases #{spec[:frames]} frames#{name == 'multiple' ? '' : " (#{name})"}"
      # Taken before the first cover goes up, or the first phase would start
      # from its own scene.
      run_phase(old || RGSS::Graphics.snap_to_bitmap)
    end

    # Runs the current phase from `old`, passing over instant ones; true
    # while one is running.
    def run_phase(old)
      seq = @trans_seq
      loop do
        spec, screen, src = seq[:phases][seq[:idx]]
        set_cover(screen)
        @trans_old = old
        @trans_pos = seq[:idx] == seq[:phases].size - 1 ? seq[:pos] : nil
        return true if run_transition(src, spec)
        seq[:idx] += 1
        break if seq[:idx] >= seq[:phases].size
        old = RGSS::Graphics.snap_to_bitmap
      end
      end_sequence
      false
    end

    # After a transition ends (update_transition): the sequence's next
    # phase, if any; true when one is running.
    def next_phase(skip)
      seq = @trans_seq
      return false if seq.nil?
      seq[:idx] += 1
      if skip || seq[:idx] >= seq[:phases].size
        $stderr.puts "[RENPY-WITH] multiple: rest skipped" if skip && seq[:idx] < seq[:phases].size
        end_sequence
        return false
      end
      run_phase(RGSS::Graphics.snap_to_bitmap)
    end

    def end_sequence
      set_cover("True")
      @trans_seq = nil
      @trans_pos = nil
    end

    # Shows a sequence's intermediate scene over everything but the
    # transition stills; True drops it for the live screen.
    def set_cover(screen)
      seq = @trans_seq
      cov = seq[:cover]
      unless cov.nil?
        cov.bitmap.dispose
        cov.dispose
        seq[:cover] = nil
      end
      s = screen.to_s.strip
      return if s == "True"
      seq[:cover] = still(cover_bitmap(s), TRANSITION_Z - 1)
    end

    # A scene displayable (an image name, a file, Solid(...)) stretched over
    # a black screen-size bitmap; one that cannot be drawn stays black.
    def cover_bitmap(src)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      b = RGSS::Bitmap.new(w, h)
      b.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
      ds = src == "False" ? [:unsupported, "the old screen mid-sequence"] : Renpy.displayable_spec(@project, src, 0)
      bad = Renpy.image_unsupported(ds)
      unless bad.nil?
        $stderr.puts "[RENPY-WITH] multiple: scene #{src}: #{bad}; black"
        return b
      end
      begin
        art = build_image(ds, w, h)
        b.stretch_blt(RGSS::Rect.new(0, 0, w, h), art, RGSS::Rect.new(0, 0, art.width, art.height))
        art.dispose
        $stderr.puts "[RENPY-WITH] multiple: scene #{src}"
      rescue StandardError => e
        $stderr.puts "[RENPY-WITH] multiple: scene #{src} failed to load: #{e.message}; black"
      end
      b
    end

    # `$ renpy.with_statement(t)` runs t now, as a `with` statement;
    # `$ renpy.transition(t)` holds the screen now and runs t when the next
    # interaction (say, menu, pause) shows. True when the step must wait.
    def run_transition_call(call)
      fn, arg = call
      return start_transition(arg) if fn == "with_statement"
      @trans_next = arg
      snap_old if @trans_old.nil? && blend?(arg)
      $stderr.puts "[RENPY-WITH] renpy.transition(#{arg}) queued for the next interaction"
      false
    end

    def start_queued_transition
      return if @trans_next.nil? || @trans || done?
      arg = @trans_next
      @trans_next = nil
      start_transition(arg)
    end
  end
end
