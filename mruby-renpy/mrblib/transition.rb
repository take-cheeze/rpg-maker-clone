# Transitions beyond Dissolve/Fade (renpy.org/doc/html/transitions.html):
# MoveTransition and its move/ease/movein/moveout family, the zooms, the
# CropMove and PushMove wipes, slides and irises, Move (the screen punches),
# Pixellate, ImageDissolve, AlphaDissolve, Swing, ComposeTransition,
# MultipleTransition and transitions written in Python. runtime.rb's
# run_transition hands every kind but dissolve and fade to start_motion.
module Renpy
  # The enter/leave transforms that only push an image over one screen edge
  # (Ren'Py's movein*/moveout* use the _move* ones), by direction. Any other
  # transform is kept by its text and read by PlayScene#edge_point.
  OFFSCREEN = { "_moveleft" => "left", "_moveright" => "right", "_movetop" => "top", "_movebottom" => "bottom",
                "offscreentop" => "top", "offscreenbottom" => "bottom" }.freeze
  EDGES = %w[left right top bottom].freeze
  CROP_MODES = %w[wipeleft wiperight wipeup wipedown slideleft slideright slideup slidedown
                  slideawayleft slideawayright slideawayup slideawaydown irisin irisout].freeze
  PUSH_MODES = %w[pushleft pushright pushup pushdown].freeze

  # The built-in names as the calls 00definitions.rpy defines them with.
  MORE_TRANSITIONS = {
    "move" => "MoveTransition(0.5)",
    "ease" => "MoveTransition(0.5, time_warp=_warper.ease)",
    "pixellate" => "Pixellate(1.0, 5)",
    "vpunch" => "Punch(0.275, y)",
    "hpunch" => "Punch(0.275, x)",
    "zoomin" => "OldMoveTransition(0.5, enter_factory=ZoomInOut(0.01, 1.0))",
    "zoomout" => "OldMoveTransition(0.5, leave_factory=ZoomInOut(1.0, 0.01))",
    "zoominout" => "OldMoveTransition(0.5, enter_factory=ZoomInOut(0.01, 1.0), leave_factory=ZoomInOut(1.0, 0.01))",
    "blinds" => 'ImageDissolve(Tile("_blindstile"), 1.0, 8)',
    "squares" => 'ImageDissolve(Tile("_squarestile"), 1.0, 256)',
    "swing" => "Swing()"
  }
  %w[left right top bottom].each do |d|
    MORE_TRANSITIONS["movein#{d}"] = "MoveTransition(0.5, enter=_move#{d})"
    MORE_TRANSITIONS["moveout#{d}"] = "MoveTransition(0.5, leave=_move#{d})"
    MORE_TRANSITIONS["easein#{d}"] = "MoveTransition(0.5, enter=_move#{d}, time_warp=_warper.ease, enter_time_warp=_warper.easein)"
    MORE_TRANSITIONS["easeout#{d}"] = "MoveTransition(0.5, leave=_move#{d}, time_warp=_warper.ease, leave_time_warp=_warper.easeout)"
  end
  (CROP_MODES - %w[irisin irisout]).each { |m| MORE_TRANSITIONS[m] = "CropMove(1.0, \"#{m}\")" }
  MORE_TRANSITIONS["irisin"] = 'CropMove(1.0, "irisin")'
  MORE_TRANSITIONS["irisout"] = 'CropMove(1.0, "irisout")'
  PUSH_MODES.each { |m| MORE_TRANSITIONS[m] = "PushMove(1.0, \"#{m}\")" }
  MORE_TRANSITIONS.freeze

  # hpunch and vpunch: Move((15, 0), (-15, 0), .10, bounce=True,
  # repeat=True, delay=.275) and the same with (0, 10).
  PUNCH_AMPLITUDE = { "x" => 15, "y" => 10 }.freeze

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

  MOTION_CALLS = %w[MoveTransition OldMoveTransition CropMove PushMove Pixellate Punch Move Swing NoTransition
                    ComposeTransition MultipleTransition ImageDissolve AlphaDissolve].freeze

  # A time_warp argument as ATL.warp's name for it: "linear", "ease", ...
  # for `_warper.ease`; "=text" for a function of the game's own.
  def self.warp_name(src)
    s = src.to_s.strip
    return "linear" if s.empty? || s == "None"
    s = { "_ease_time_warp" => "ease", "_ease_in_time_warp" => "easein", "_ease_out_time_warp" => "easeout" }[s] ||
        s.sub(/\A_warper\./, "")
    ATL::WARPERS.include?(s) ? s : "=#{src.to_s.strip}"
  end

  # An enter= or leave= argument: an edge name, a transform's text, or nil.
  def self.move_end(src)
    s = src.to_s.strip
    s.empty? || s == "None" || s == "False" ? nil : (OFFSCREEN[s] || s)
  end

  # A number or a pair or 4-tuple of them, evaluated; nil when it is not.
  def self.move_numbers(src)
    return nil if src.nil?
    v = Expr.value(src, PyRef.store || {})
    v.is_a?(Array) && v.all? { |n| n.nil? || n.is_a?(Numeric) } ? v : nil
  end

  # transition_spec for everything but Dissolve/Fade:
  #   { kind: "move", frames:, warp:, enter:, leave: } with, when given,
  #     enter_warp:, leave_warp:, old: (move the old image), stays: (an
  #     entering image without an enter shows at once, as the old
  #     MoveTransition does), zoom_in:, zoom_out: ([from, to] factors)
  #   { kind: "crop", frames:, mode: } (mode "custom": rects:, topnew:)
  #   { kind: "punch", frames:, axis: } (Move: axis nil, motion:)
  #   { kind: "pixellate", frames:, steps: }
  #   { kind: "imagedissolve", frames:, mask:, ramp:, reverse: }
  #   { kind: "alphadissolve", frames:, control:, reverse: }
  #   { kind: "swing", frames:, vertical:, reverse:, background: }
  #   { kind: "hold", frames: } (NoTransition: the new screen at once)
  #   { kind: "compose", frames:, trans:, before:, after: }
  #   { kind: "multiple", frames:, phases: [[spec, screen, source], ...] }
  # :approx carries the log line of a transition only approximated, :warp a
  # time warp. nil for anything else.
  def self.motion_spec(src, defs = nil)
    m = src.match(/\A(\w+)\s*\((.*)\)\z/m)
    return nil if m.nil? || !MOTION_CALLS.include?(m[1])
    pos, kw = transition_args(m[2])
    case m[1]
    when "MoveTransition", "OldMoveTransition" then move_spec(m[1], pos, kw)
    when "CropMove", "PushMove"
      f = transition_frames(pos[0] || kw["time"])
      mode = literal_of(pos[1] || kw["mode"]) || (m[1] == "CropMove" ? "slideright" : "pushright")
      return nil if f.nil?
      return custom_crop(f, pos, kw) if mode == "custom" && m[1] == "CropMove"
      return nil unless CROP_MODES.include?(mode) || PUSH_MODES.include?(mode)
      { kind: "crop", frames: f, mode: mode }
    when "Pixellate"
      f = transition_frames(pos[0] || kw["time"])
      n = (pos[1] || kw["steps"]).to_s.strip
      return nil if f.nil? || !n.match?(/\A\d+\z/) || n.to_i < 1
      { kind: "pixellate", frames: f, steps: n.to_i }
    when "Punch"
      { kind: "punch", frames: transition_frames(pos[0]), axis: pos[1] }
    when "Move" then shake_spec(pos, kw)
    when "NoTransition"
      f = transition_frames(pos[0] || kw["delay"])
      f.nil? ? nil : { kind: "hold", frames: f }
    when "Swing"
      f = transition_frames(pos[0] || kw["delay"] || "1.0")
      return nil if f.nil?
      { kind: "swing", frames: f, vertical: (pos[1] || kw["vertical"]) == "True",
        reverse: (pos[2] || kw["reverse"]) == "True", background: pos[3] || kw["background"] || '"#000"' }
    when "ImageDissolve"
      f = transition_frames(pos[1] || kw["time"])
      ramp = (pos[2] || kw["ramplen"] || kw["ramp"] || "8").to_s.strip
      return nil if f.nil? || !ramp.match?(/\A\d+\z/)
      out = { kind: "imagedissolve", frames: f, mask: (pos[0] || kw["image"]).to_s, ramp: ramp.to_i,
              reverse: kw["reverse"] == "True" }
      warped(out, kw["time_warp"])
    when "AlphaDissolve"
      f = transition_frames(pos[1] || kw["delay"] || "0.0")
      return nil if f.nil?
      { kind: "alphadissolve", frames: f, control: (pos[0] || kw["control"]).to_s, reverse: kw["reverse"] == "True" }
    when "ComposeTransition"
      compose_spec(pos[0] || kw["trans"], pos[1] || kw["before"], pos[2] || kw["after"], defs)
    else
      multiple_spec(pos[0] || kw["args"], defs)
    end
  end

  # spec with a :warp when src names one that is not linear.
  def self.warped(spec, src, key = :warp)
    w = warp_name(src)
    w == "linear" ? spec : spec.merge(key => w)
  end

  # MoveTransition(delay, enter, leave, old, layers, time_warp,
  # enter_time_warp, leave_time_warp), and the one before Ren'Py 6.14 with
  # its factory, enter_factory and leave_factory (OldMoveTransition now).
  def self.move_spec(fn, pos, kw)
    f = transition_frames(pos[0] || kw["delay"] || kw["time"])
    return nil if f.nil?
    out = { kind: "move", frames: f, warp: warp_name(kw["time_warp"]),
            enter: move_end(kw["enter"]), leave: move_end(kw["leave"]) }
    out = warped(warped(out, kw["enter_time_warp"], :enter_warp), kw["leave_time_warp"], :leave_warp)
    out[:old] = true if kw["old"] == "True"
    old_way = fn == "OldMoveTransition" || kw.key?("factory") || kw.key?("enter_factory") || kw.key?("leave_factory")
    return out unless old_way
    out[:stays] = true
    warp = factory_args(kw["factory"])
    out[:warp] = warp_name(warp[1]["time_warp"]) unless warp.nil?
    side_factory(out, kw["enter_factory"], :enter, :zoom_in, :enter_warp)
    side_factory(out, kw["leave_factory"], :leave, :zoom_out, :leave_warp)
    out
  end

  # [name, keyword args, positional args] of a factory's text.
  def self.factory_args(src)
    m = src.to_s.strip.match(/\A(\w+)\s*\((.*)\)\z/m)
    return nil if m.nil?
    pos, kw = transition_args(m[2])
    [m[1], kw, pos]
  end

  # An enter_factory/leave_factory into the spec: MoveIn/MoveOut(position)
  # and ZoomInOut(from, to); any other shows its image in place.
  def self.side_factory(out, src, side, zoom, warp)
    fa = factory_args(src)
    return if fa.nil?
    case fa[0]
    when "MoveIn", "MoveOut"
      out[side] = fa[2][0] || fa[1]["pos"]
    when "ZoomInOut"
      from = Expr.value(fa[2][0] || fa[1]["start"] || "0.0", {})
      to = Expr.value(fa[2][1] || fa[1]["end"] || "1.0", {})
      out[zoom] = [from.to_f, to.to_f] if from.is_a?(Numeric) && to.is_a?(Numeric)
    else
      out[:approx] = "#{fa[0]}: the image stays in place"
    end
    w = warp_name(fa[1]["time_warp"])
    out[warp] = w unless w == "linear"
  end

  # CropMove(time, "custom", startcrop, startpos, endcrop, endpos, topnew):
  # the image on top (the new one with topnew) cropped and placed between
  # two rectangles, all fractions of the screen.
  def self.custom_crop(frames, pos, kw)
    rects = [[pos[2] || kw["startcrop"], [0.0, 0.0, 0.0, 1.0]], [pos[3] || kw["startpos"], [0.0, 0.0]],
             [pos[4] || kw["endcrop"], [0.0, 0.0, 1.0, 1.0]], [pos[5] || kw["endpos"], [0.0, 0.0]]].map do |src, d|
      v = src.nil? ? d : move_numbers(src)
      return nil if v.nil? || v.size != d.size || v.any? { |n| n.nil? }
      v.map(&:to_f)
    end
    { kind: "crop", frames: frames, mode: "custom", rects: rects, topnew: (pos[6] || kw["topnew"]) != "False" }
  end

  # Move(startpos, endpos, time, bounce=, repeat=, delay=, time_warp=) on
  # the new screen, over black. With repeat and no delay Ren'Py's never ends
  # by itself; the caller sees None there and cuts.
  def self.shake_spec(pos, kw)
    a = move_numbers(pos[0] || kw["startpos"])
    b = move_numbers(pos[1] || kw["endpos"])
    leg = (pos[2] || kw["time"]).to_s
    rep = kw["repeat"] == "True"
    f = transition_frames(kw["delay"] && kw["delay"] != "None" ? kw["delay"] : (rep ? nil : leg))
    leg = transition_seconds(leg)
    return nil if a.nil? || b.nil? || leg.nil? || f.nil? || a.size < 2 || b.size < 2 || (a[0, 2] + b[0, 2]).any?(&:nil?)
    { kind: "punch", frames: f, axis: nil,
      motion: { from: a[0, 2], to: b[0, 2], time: leg, bounce: kw["bounce"] == "True", repeat: rep,
                warp: warp_name(kw["time_warp"]) } }
  end

  # Seconds as a literal; nil otherwise.
  def self.transition_seconds(src)
    s = src.to_s.strip
    s.match?(/\A(\d+\.?\d*|\.\d+)\z/) ? s.to_f : nil
  end

  # ComposeTransition(trans, before, after): trans from what before shows
  # to what after shows. Without a move in it every part is a picture of
  # the whole screen, and RenpyVN::Painter#draw_node draws it as Ren'Py does. A
  # move works on the sprites (Ren'Py takes it for whole layers only): a
  # dissolving trans crosses over them, a move or wipe trans takes the
  # sides' moves (compose_inner).
  def self.compose_spec(trans, before, after, defs)
    inner = transition_spec(trans, defs)
    return nil if inner.nil?
    before = nil if before == "None"
    after = nil if after == "None"
    return inner if before.nil? && after.nil?
    sides = [before, after].map { |x| x.nil? ? nil : transition_spec(x, defs) }
    sides = sides.map { |sp| sp.nil? || sp[:kind] == "none" ? nil : sp }
    return nil if inner[:kind] == "none"
    unread = (!before.nil? && sides[0].nil?) || (!after.nil? && sides[1].nil?)
    moves = ([inner] + sides).compact.any? { |sp| sp[:kind] == "move" }
    unless moves || (sides[0].nil? && sides[1].nil?)
      out = { kind: "compose", frames: transition_total(inner), trans: inner, before: sides[0], after: sides[1] }
      out[:approx] = "ComposeTransition: #{sides[0].nil? && !before.nil? ? 'before' : 'after'} not applied" if unread
      return out
    end
    sides = sides.map { |sp| !sp.nil? && %w[move dissolve].include?(sp[:kind]) ? sp : nil }
    unless inner[:kind] == "dissolve" && !(sides[0].nil? && sides[1].nil?)
      mixed = compose_inner(inner, sides)
      return mixed unless mixed.nil?
      return inner.merge(approx: "ComposeTransition: before/after not applied")
    end
    f = ([inner] + sides.compact).map { |sp| sp[:frames] }.max
    { kind: "compose", frames: f, trans: inner, before: sides[0], after: sides[1] }
  end

  # MultipleTransition([s0, t1, s1, t2, s2]): screens at the even places
  # (False the old one, True the new one), the transition into each at the
  # odd place before it. An unknown transition is an instant phase; a
  # nested MultipleTransition's phases run in its place.
  def self.multiple_spec(arg, defs)
    list = arg.to_s.strip.match(/\A[\[(](.*)[\])]\z/m)
    return nil if list.nil?
    items = split_args(list[1])
    return nil if items.size < 3 || items.size % 2 == 0
    phases = []
    i = 1
    while i < items.size
      sp = transition_spec(items[i], defs) || { kind: "none" }
      if sp[:kind] == "multiple"
        inner = sp[:phases]
        inner.each_with_index do |ph, k|
          last = k == inner.size - 1 && ph[1].to_s.strip == "True"
          phases.push(last ? [ph[0], items[i + 1], ph[2]] : ph)
        end
      else
        phases.push([sp, items[i + 1], items[i]])
      end
      i += 2
    end
    out = { kind: "multiple", frames: phases.inject(0) { |a, ph| a + transition_total(ph[0]) }, phases: phases }
    out[:first] = items[0] unless items[0].to_s.strip == "False"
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
            sides_warp = { enter_warp: mv[:enter_warp], leave_warp: mv[:leave_warp] }.reject { |_k, v| v.nil? }
            sides_warp.merge(inner).merge(enter: inner[:enter] || mv[:enter], leave: inner[:leave] || mv[:leave])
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
    out = { kind: "move", frames: [a, b].compact.map { |sp| sp[:frames] }.max, warp: one[:warp],
            enter: (a && a[:enter]) || (b && b[:enter]), leave: (b && b[:leave]) || (a && a[:leave]) }
    [b, a].compact.each { |sp| %i[enter_warp leave_warp zoom_in zoom_out stays].each { |k| out[k] = sp[k] if sp.key?(k) } }
    out
  end

  # A `renpy.with_statement(t)` / `renpy.transition(t)` python line as
  # [function, transition text]; nil for any other line.
  def self.transition_call(text)
    m = text.to_s.strip.match(/\Arenpy\.(with_statement|transition)\((.*)\)\z/m)
    return nil if m.nil?
    pos, kw = transition_args(m[2])
    [m[1], pos[0] || kw["trans"] || "None", literal_of(pos[1] || kw["layer"] || "None")]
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

  # crop_frame for any crop spec, a custom one included.
  def self.crop_at(spec, p, w, h)
    return crop_frame(spec[:mode], p, w, h) unless spec[:mode] == "custom"
    bottom, top = custom_frame(spec, p, w, h)
    # The bottom still covers everything, so a topmost old one needs the
    # new screen under it: nil shows the live one.
    spec[:topnew] ? [bottom, top] : [top, nil]
  end

  # Whether a compose is a dissolve between dissolves, whose old-screen
  # weight alone draws it (compose_old_weight).
  def self.fading_compose?(spec)
    [spec[:trans], spec[:before], spec[:after]].compact.all? { |sp| sp[:kind] == "dissolve" && !sp.key?(:warp) }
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
  # from +10 to -10 pixels and back again every 0.1s.
  def self.punch_offset(frame, amplitude = 10)
    leg = TRANSITION_FPS / 20
    ph = frame % (2 * leg)
    ph < leg ? amplitude - 2 * amplitude * ph / leg : -amplitude + 2 * amplitude * (ph - leg) / leg
  end

  # Move's [x, y] of the screen at frame f. The period covers the way there
  # and, with bounce, back; a Float position is a fraction of w or h.
  def self.shake_offset(mv, frames, f, w, h)
    t = f / TRANSITION_FPS.to_f
    total = frames / TRANSITION_FPS.to_f
    t = total if t > total
    t = mv[:repeat] ? t % mv[:time] : (t > mv[:time] ? mv[:time] : t)
    k = mv[:time] > 0 ? t / mv[:time] : 1.0
    k = ATL.warp(mv[:warp], k)
    if mv[:bounce]
      k *= 2
      k = 2.0 - k if k > 1.0
    end
    a = mv[:from]
    b = mv[:to]
    [[0, w], [1, h]].map do |i, size|
      p0 = a[i].is_a?(Float) ? a[i] * size : a[i]
      p1 = b[i].is_a?(Float) ? b[i] * size : b[i]
      (p0 + (p1 - p0) * k).round
    end
  end

  # A custom CropMove's stills at progress p, as crop_frame's.
  def self.custom_frame(spec, p, w, h)
    c0, p0, c1, p1 = spec[:rects]
    at = ->(a, b, i) { a[i] + (b[i] - a[i]) * p }
    cx = (at.call(c0, c1, 0) * w).to_i
    cy = (at.call(c0, c1, 1) * h).to_i
    cw = (at.call(c0, c1, 2) * w).to_i
    ch = (at.call(c0, c1, 3) * h).to_i
    [[0, 0, 0, 0, w, h], [(at.call(p0, p1, 0) * w).to_i, (at.call(p0, p1, 1) * h).to_i, cx, cy, cw, ch]]
  end
end

class RenpyVN
  class PlayScene
    # Where each tagged sprite is before a change, for a move transition:
    # tag => [x, y, bitmap, z, zoom_x, zoom_y, opacity, [x, y] anchor].
    def sprite_snapshot
      out = {}
      @shown.each do |tag, spr|
        out[tag] = [spr.x.to_i, spr.y.to_i, spr.bitmap, spr.z, spr.zoom_x, spr.zoom_y, spr.opacity, anchor_of(tag, spr)]
      end
      out
    end

    # The fraction of its size tag's sprite is placed by, which a zoom
    # keeps still.
    def anchor_of(tag, spr)
      b = Renpy::TRANSFORMS[@shown_at[tag]]
      return [b[1] / 2.0, b[3] / 2.0] unless b.nil?
      pl = @atl[tag]
      return [0.5, 1.0] if pl.nil? || spr.bitmap.nil?
      pd = pl.is_a?(Renpy::Nest) ? pl.placed(spr.bitmap.width, spr.bitmap.height) : Renpy::Nest.around(nil, pl, spr.bitmap.width, spr.bitmap.height)
      [["xanchor", spr.bitmap.width], ["yanchor", spr.bitmap.height]].map do |k, size|
        pd[k].nil? || size <= 0 ? 0.0 : Renpy::ATL.in_box(pd[k], size) / size.to_f
      end
    end

    # Sets up every kind but dissolve and fade; true when it is running.
    def start_motion(name, spec, old, total)
      return start_sequence(name, spec, old) if spec[:kind] == "multiple"
      before = @trans_pos || {}
      @trans_pos = nil
      t = { spec: spec, frame: 0, total: total, motion: true, temps: [], moves: [], late: [], bmps: [] }
      if spec[:kind] == "move"
        old.dispose unless old.nil?
        plan_moves(t, spec, before)
        if t[:moves].empty? && t[:late].empty?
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
      when "swing", "widget"
        start_painted(t, spec, old, cur)
      when "atl"
        # One of the two screens, as the transform's child, over black.
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        black = RGSS::Bitmap.new(w, h)
        black.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
        t[:bmps].push(black)
        t[:old] = still(black, z)
        t[:new] = still(cur, z + 1)
        t[:src] = [old, cur]
        t[:atl] = Renpy::ATL.new(spec[:instrs], "transition #{spec[:name]}", w, h, w, h)
      when "pixellate"
        work = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
        t[:bmps].push(work)
        t[:src] = [old, cur]
        t[:old] = still(work, z)
      when "imagedissolve"
        t[:map] = painter.mask_map(spec, true)
        t[:bmps].push(t[:map]) unless t[:map].nil?
        t[:old] = still(old, z)
      when "alphadissolve"
        # The control plays: its map is drawn again every frame.
        t[:control] = painter.control_of(spec)
        t[:old] = still(old, z)
      when "hold"
        t[:old] = still(cur, z)
      when "compose"
        return start_painted(t, spec, old, cur) if Renpy.compose_move(spec).nil? && !Renpy.fading_compose?(spec)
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

    # A transition drawn as a whole picture a frame, from bitmaps of the
    # old and the new screen (Painter#draw_node, displayable.rb).
    def start_painted(t, spec, old, cur)
      work = RGSS::Bitmap.new(RGSS::Graphics.width, RGSS::Graphics.height)
      t[:bmps].push(work)
      t[:src] = [old, cur]
      t[:node] = painter.node(spec)
      t[:old] = still(work, TRANSITION_Z)
    end

    # A transform that takes old_widget and new_widget is a transition
    # (`with spin`, `with spin(2.0)`): its `delay` is how long it runs, and
    # the two names as statements pick the screen it transforms.
    def atl_transition(src)
      m = src.match(/\A([A-Za-z_]\w*)\s*(?:\((.*)\))?\z/m)
      instrs = m.nil? ? nil : @project.transforms[m[1]]
      return nil if instrs.nil? || instrs.empty? || instrs[0][0] != :params
      names = Renpy.split_args(instrs[0][1]).map { |a| a.sub(/=.*\z/m, "").strip }
      return nil unless names.include?("old_widget") && names.include?("new_widget")
      pos, kw = Renpy.transition_args(m[2].to_s)
      vals = { "old_widget" => 0, "new_widget" => 0 }
      kw.each { |k, v| vals[k] = Renpy::Expr.value(v, @store) }
      bound = Renpy::ATL.bind(instrs, pos.map { |a| Renpy::Expr.value(a, @store) }, vals, m[1])
      delay = bound.find { |ins| ins[0] == :delay }
      if delay.nil?
        $stderr.puts "[RENPY-WITH] #{src}: ATL transition without a delay"
        return { kind: "atl", frames: 0 }
      end
      { kind: "atl", name: m[1], frames: (delay[1] * Renpy::TRANSITION_FPS).round,
        instrs: Renpy::ATL.expand(atl_screens(bound), @project.transforms) }
    end

    # old_widget / new_widget lines as the child steps they are.
    def atl_screens(instrs)
      instrs.map do |ins|
        if ins[0] == :inherit && (ins[1] == "old_widget" || ins[1] == "new_widget")
          [:child, ins[1] == "old_widget" ? :old : :new]
        else
          Renpy::ATL.map_bodies(ins) { |b| atl_screens(b) }
        end
      end
    end

    def motion_what(t)
      sp = t[:spec]
      case sp[:kind]
      when "atl" then "ATL"
      when "move" then "#{sp[:warp]}#{move_ends(sp)}"
      when "punch" then sp[:axis].nil? ? "Move" : "#{sp[:axis]} punch"
      when "swing" then "#{sp[:vertical] ? 'vertical' : 'horizontal'}#{sp[:reverse] ? ' reverse' : ''}"
      when "alphadissolve" then "#{sp[:control]}#{sp[:reverse] ? ' reverse' : ''}"
      when "hold" then "new screen"
      when "widget" then sp[:name].to_s
      when "pixellate" then "#{sp[:steps]} steps"
      when "imagedissolve" then "#{sp[:mask]} ramp #{sp[:ramp]}#{sp[:reverse] ? ' reverse' : ''}"
      when "compose"
        "#{sp[:trans][:kind]} before #{side_name(sp[:before])} after #{side_name(sp[:after])}"
      else "#{sp[:mode]}#{t[:live] ? ' live layer' : ''}#{t[:move].nil? ? '' : ' + ' + side_name(t[:move])}"
      end
    end

    def side_name(side)
      return "None" if side.nil?
      side[:kind] == "move" ? "move#{move_ends(side)}" : side[:kind]
    end

    def move_ends(spec)
      (spec[:enter].nil? ? "" : " enter #{spec[:enter]}") + (spec[:leave].nil? ? "" : " leave #{spec[:leave]}") +
        (spec[:zoom_in].nil? ? "" : " zoom in") + (spec[:zoom_out].nil? ? "" : " zoom out")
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

    # Sprites whose position changed slide; ones that appeared come in from
    # enter, and ones that went away leave through leave: an edge of the
    # screen, or where a transform puts them. A zoom_in/zoom_out grows or
    # shrinks them about their anchor. Without either, as in Ren'Py, an
    # appearing one waits for the end (spec[:stays]: shows at once) and a
    # leaving one goes. Sprites whose ATL still plays keep its motion.
    def plan_moves(t, spec, before)
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      @shown.each do |tag, spr|
        next if @atl.key?(tag) && !@atl[tag].done?
        to = [spr.x.to_i, spr.y.to_i]
        o = before[tag]
        b = spr.bitmap
        if o.nil?
          if !spec[:zoom_in].nil?
            add_zoom(t, tag, spr, spec[:zoom_in], spec[:enter_warp], anchor_of(tag, spr))
          elsif !spec[:enter].nil?
            from = edge_point(spec[:enter], to, b.width, b.height, w, h)
            add_move(t, tag, spr, from, to, spec[:enter_warp] || "linear")
          elsif !spec[:stays]
            spr.visible = false
            t[:late].push(spr)
          end
          next
        end
        from = [o[0], o[1]]
        # The new image moves from where its own size puts it at the old
        # place: Ren'Py interpolates positions and anchors, not corners.
        unless spec[:old] || o[2].nil? || b.nil? || (o[2].width == b.width && o[2].height == b.height)
          a0 = o[7]
          from = [(o[0] + a0[0] * (o[2].width - b.width)).round, (o[1] + a0[1] * (o[2].height - b.height)).round]
        end
        next if from == to
        t[:swap] = (t[:swap] || []).push([spr, b]) if spec[:old] && !o[2].nil?
        spr.bitmap = o[2] if spec[:old] && !o[2].nil?
        add_move(t, tag, spr, from, to, spec[:warp])
      end
      return if spec[:leave].nil? && spec[:zoom_out].nil?
      before.each do |tag, o|
        next if @shown.key?(tag) || o[2].nil?
        ghost = RGSS::Sprite.new(@viewport)
        ghost.bitmap = o[2]
        ghost.x = o[0]
        ghost.y = o[1]
        ghost.z = o[3]
        ghost.zoom_x = o[4]
        ghost.zoom_y = o[5]
        ghost.opacity = o[6]
        t[:temps].push(ghost)
        if !spec[:zoom_out].nil?
          add_zoom(t, tag, ghost, spec[:zoom_out], spec[:leave_warp], o[7])
        else
          from = [o[0], o[1]]
          add_move(t, tag, ghost, from, edge_point(spec[:leave], from, o[2].width, o[2].height, w, h),
                   spec[:leave_warp] || "linear")
        end
      end
    end

    # Where an enter/leave puts an image of w x h now at `at`: past an edge
    # of the screen, or as a transform or a MoveIn position (x, y, xanchor,
    # yanchor) says; what that leaves out stays.
    def edge_point(where, at, w, h, scr_w, scr_h)
      return Renpy.offscreen(where, at, w, h, scr_w, scr_h) if Renpy::EDGES.include?(where)
      b = Renpy::TRANSFORMS[where]
      return Renpy.place(where, w, h, scr_w, scr_h) unless b.nil?
      if transform_known?(where)
        pl = Renpy::ATL.new(transform_instrs(where), "transition #{where}", scr_w, scr_h, w, h).advance(0.0)
        pd = pl.placed(w, h)
        return [["xpos", "xanchor", "xoffset", w, 0], ["ypos", "yanchor", "yoffset", h, 1]].map do |p, a, off, size, i|
          pd[p].nil? ? at[i] : (pd[p] - Renpy::ATL.in_box(pd[a] || [:px, 0.0], size) + pd[off]).round
        end
      end
      pos = where.start_with?("(") ? Renpy.move_numbers(where) : nil
      if pos.nil? || pos.size != 4
        $stderr.puts "[RENPY-WITH] #{where}: not a transform known here; the image stays in place"
        return at
      end
      [[pos[0], pos[2], w, scr_w, 0], [pos[1], pos[3], h, scr_h, 1]].map do |p, a, size, scr, i|
        next at[i] if p.nil?
        p *= scr if p.is_a?(Float)
        a = (a || 0)
        a *= size if a.is_a?(Float)
        (p - a).round
      end
    end

    def add_move(t, tag, spr, from, to, warp = "linear")
      t[:moves].push([spr, from, to, warp])
      $stderr.puts "[RENPY-MOVE] #{tag} #{from[0]},#{from[1]} -> #{to[0]},#{to[1]}"
    end

    # A sprite scaled between two factors of its own zoom about its anchor.
    def add_zoom(t, tag, spr, factors, warp, anchor)
      b = spr.bitmap
      at = [spr.x.to_i, spr.y.to_i]
      zoom = { from: factors[0], to: factors[1], zx: spr.zoom_x, zy: spr.zoom_y,
               # A sprite scales about its middle; the anchor is what stays put.
               px: (anchor[0] - 0.5) * b.width * spr.zoom_x, py: (anchor[1] - 0.5) * b.height * spr.zoom_y }
      t[:moves].push([spr, at, at, warp || "linear", zoom])
      $stderr.puts "[RENPY-MOVE] #{tag} zoom #{factors[0]} -> #{factors[1]}"
    end

    def draw_motion
      t = @trans
      sp = t[:spec]
      f = t[:frame]
      case sp[:kind]
      when "move"
        draw_moves(t, sp, f)
      when "punch"
        if sp[:axis].nil?
          x, y = Renpy.shake_offset(sp[:motion], t[:total], f, RGSS::Graphics.width, RGSS::Graphics.height)
        else
          d = Renpy.punch_offset(f, Renpy::PUNCH_AMPLITUDE[sp[:axis]])
          x = sp[:axis] == "x" ? d : 0
          y = sp[:axis] == "x" ? 0 : d
        end
        t[:new].x = x
        t[:new].y = y
      when "pixellate"
        # mosaic_blt is a full-screen pass, so only when the block changes.
        blk = Renpy.pixellate_block(f, t[:total], sp[:steps])
        return if t[:block] == blk
        t[:block] = blk
        t[:old].bitmap.mosaic_blt(t[:src][blk[0] ? 1 : 0], blk[1])
      when "imagedissolve"
        c = warp_progress(sp, f, t[:total])
        # What stays of the old screen: the map is one less the mask.
        r = (sp[:ramp] < 1 ? 1 : sp[:ramp]) / 256.0
        shape_old(t, t[:map], (1.0 + r) * c - r, r, c)
      when "alphadissolve"
        map = painter.control_map(t[:control], f / Renpy::TRANSITION_FPS.to_f, !sp[:reverse])
        shape_old(t, map, 0.0, 1.0, Renpy.progress(f, t[:total]))
        map.dispose unless map.nil?
      when "hold"
        nil
      when "swing", "widget"
        painter.draw_node(t[:old].bitmap, t[:node], f, t[:src][0], t[:src][1])
      when "atl"
        pl = t[:atl].advance(f.zero? ? 0.0 : Renpy::ATL::FRAME)
        src = pl.take_child
        if src == :old || src == :new
          t[:new].bitmap = t[:src][src == :old ? 0 : 1]
        elsif !src.nil?
          swap_child(t[:new], src, "transition", pl.children)
        end
        @atl_pick = t[:src]
        apply_atl(t[:new], pl)
        @atl_pick = nil
      when "compose"
        return painter.draw_node(t[:old].bitmap, t[:node], f, t[:src][0], t[:src][1]) unless t[:node].nil?
        draw_moves(t, t[:move], f) unless t[:move].nil?
        t[:old].opacity = (255 * Renpy.compose_old_weight(sp, f)).round
      else
        draw_moves(t, t[:move], f) unless t[:move].nil?
        w = RGSS::Graphics.width
        h = RGSS::Graphics.height
        at = Renpy.crop_at(sp, f.to_f / t[:total], w, h)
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

    # Shapes the old still's alpha by map (from..from + span of it fades),
    # or fades it as a whole when there is no map.
    def shape_old(t, map, from, span, done)
      if !map.nil? && !t[:old].bitmap._transition_alpha(map, from, span)
        $stderr.puts "[RENPY-WITH] ImageDissolve: the snapshot has no alpha to shape; dissolving instead"
        t[:map] = nil
        map = nil
      end
      t[:old].opacity = 255 - (255 * done).to_i if map.nil?
    end

    def draw_moves(t, spec, f)
      done = Renpy.progress(f, spec[:frames])
      t[:moves].each do |spr, from, to, warp, zoom|
        k = warp_value(warp, done)
        unless zoom.nil?
          z = zoom[:from] + (zoom[:to] - zoom[:from]) * k
          spr.zoom_x = zoom[:zx] * z
          spr.zoom_y = zoom[:zy] * z
          spr.x = (from[0] + zoom[:px] * (1.0 - z)).round
          spr.y = (from[1] + zoom[:py] * (1.0 - z)).round
          next
        end
        spr.x = from[0] + ((to[0] - from[0]) * k).round
        spr.y = from[1] + ((to[1] - from[1]) * k).round
      end
    end

    def warp_value(name, k)
      painter.warp_value(name, k)
    end

    def warp_progress(spec, f, total)
      warp_value(spec[:warp] || "linear", Renpy.progress(f, total))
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
      t[:moves].each do |spr, _from, to, _warp, zoom|
        spr.x = to[0]
        spr.y = to[1]
        next if zoom.nil?
        spr.zoom_x = zoom[:zx]
        spr.zoom_y = zoom[:zy]
      end
      t[:late].each { |spr| spr.visible = true }
      (t[:swap] || []).each { |spr, b| spr.bitmap = b }
      painter.free_node(t[:node]) unless t[:node].nil?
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
      old ||= RGSS::Graphics.snap_to_bitmap
      @trans_seq[:start] = old.dup if spec[:phases].any? { |ph| ph[1].to_s.strip == "False" }
      unless spec[:first].nil? || old.nil?
        old.dispose
        old = cover_bitmap(spec[:first].to_s.strip)
      end
      run_phase(old)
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
      @trans_seq[:start].dispose unless @trans_seq[:start].nil?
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
    # False is the screen the sequence started from.
    def cover_bitmap(src)
      return @trans_seq[:start].dup if src == "False" && !@trans_seq[:start].nil?
      w = RGSS::Graphics.width
      h = RGSS::Graphics.height
      b = RGSS::Bitmap.new(w, h)
      b.fill_rect(0, 0, w, h, RGSS::Color.new(0, 0, 0))
      ds = Renpy.displayable_spec(@project, src, 0)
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
      fn, arg, layer = call
      return start_transition(arg) if fn == "with_statement"
      @trans_next = arg
      @trans_layer = layer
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
