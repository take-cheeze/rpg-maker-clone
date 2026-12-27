# encoding: UTF-8

# Ren'Py's 3D stage: images placed and turned in x, y and z, seen by the
# camera of a layer whose `camera` sets `perspective`.

module Renpy
  # Matrices are 4x4, row by row, and mul(a, b) applies b first, as in
  # ColorMatrix. x goes right, y down and z towards the viewer; an image lies
  # at z = 0, and the camera stands lens[1] in front of it.
  module Stage
    IDENTITY = ColorMatrix::IDENTITY
    # Transform properties whose value is no single number.
    VALUES = %w[orientation matrixanchor matrixtransform point_to perspective gl_depth gl_cull_face].freeze
    NUMBERS = %w[zpos xrotate yrotate zrotate].freeze
    MATRICES = %w[OffsetMatrix RotateMatrix ScaleMatrix].freeze
    CALLS = (MATRICES + %w[Camera SplineMatrix]).freeze

    def self.mul(a, b)
      ColorMatrix.mul(a, b)
    end

    def self.offset(x, y, z)
      [1.0, 0.0, 0.0, x.to_f, 0.0, 1.0, 0.0, y.to_f, 0.0, 0.0, 1.0, z.to_f, 0.0, 0.0, 0.0, 1.0]
    end

    def self.scale(x, y, z)
      ColorMatrix.scale(x.to_f, y.to_f, z.to_f, 1.0)
    end

    # Degrees about x (y towards z), then y (z towards x), then z (x towards y).
    def self.rotate(x, y, z)
      cx, cy, cz = [x, y, z].map { |d| Math.cos(d * Math::PI / 180.0) }
      sx, sy, sz = [x, y, z].map { |d| Math.sin(d * Math::PI / 180.0) }
      [cy * cz, sx * sy * cz - cx * sz, cx * sy * cz + sx * sz, 0.0,
       cy * sz, sx * sy * sz + cx * cz, cx * sy * sz - sx * cz, 0.0,
       -sy, sx * cy, cx * cy, 0.0,
       0.0, 0.0, 0.0, 1.0]
    end

    # m with (x, y, 0) as its origin.
    def self.about(m, x, y)
      mul(offset(x, y, 0), mul(m, offset(-x, -y, 0)))
    end

    # Onto the screen of a w x h view: the last row is the distance from the
    # camera over lens[1].
    def self.projection(w, h, lens)
      z = lens[1].to_f
      [1.0, 0.0, -w / 2.0 / z, 0.0, 0.0, 1.0, -h / 2.0 / z, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, -1.0 / z, 1.0]
    end

    # [near, distance of the unscaled plane, far] for a `perspective` value,
    # nil when it is off. config.perspective is what gui.init's 75 degree
    # field of view makes unless a game sets it.
    def self.lens(v, width, store)
      return nil if v.nil? || v == false
      d = store["config.perspective"]
      d = [100.0, width / 2.0 / Math.tan(37.5 * Math::PI / 180.0), 100_000.0] unless numbers?(d, 3) && d[1] > 0
      return d if v == true
      v.is_a?(Array) ? v : [d[0], v, d[2]]
    end

    def self.numbers?(v, n)
      v.is_a?(Array) && v.size == n && v.all? { |x| x.is_a?(Numeric) }
    end

    # What the script gave for one of VALUES as the player keeps it; :bad for
    # one it cannot take. A matrix is its factors [[constructor, arguments]],
    # one in a SplineMatrix { f: factors, knots: } until it is reached.
    def self.value(name, v)
      return nil if v.nil? || (v == false && %w[perspective gl_depth].include?(name))
      case name
      when "orientation" then numbers?(v, 3) ? v : :bad
      when "matrixanchor" then numbers?(v, 2) ? v : :bad
      when "matrixtransform" then factors(v) || :bad
      when "point_to"
        return :camera if v.is_a?(PyNative) && v.kind == :camera
        numbers?(v, 3) ? v : :bad
      when "gl_depth" then v == true ? v : :bad
      when "gl_cull_face" then %w[cw ccw].include?(v) ? v : :bad
      else
        ok = v == true || (v.is_a?(Numeric) && v > 0) || (numbers?(v, 3) && v[1] > 0)
        ok ? v : :bad
      end
    end

    def self.factors(v)
      return nil unless v.is_a?(PyNative)
      return v.data[:f] if v.kind == :placing
      if v.kind == :spline
        f = factors(v.data[:of])
        return f.nil? ? nil : { f: f, knots: v.data[:knots] }
      end
      v.kind == :matrix ? [["Matrix", v.data[:m]]] : nil
    end

    # `a * b` where either is a RotateMatrix(...) or its like, else nil.
    def self.times(a, b)
      return nil unless [a, b].any? { |v| v.is_a?(PyNative) && v.kind == :placing }
      fa = factors(a)
      fb = factors(b)
      !fa.is_a?(Array) || !fb.is_a?(Array) ? nil : PyNative.new(:placing, { f: fa + fb })
    end

    def self.call(name, args, kw = {})
      return PyNative.new(:camera, {}) if name == "Camera"
      if name == "SplineMatrix"
        of = args[0] || kw["matrix"]
        knots = args[1] || kw["spline"]
        raise ExprError, "TypeError: SplineMatrix() needs a matrix" unless of.is_a?(PyNative) && %i[placing matrix].include?(of.kind)
        raise ExprError, "TypeError: SplineMatrix() needs a list of numbers" unless knots.is_a?(Array) && numbers?(knots, [knots.size, 2].max)
        return PyNative.new(:spline, { of: of, knots: knots })
      end
      raise ExprError, "TypeError: #{name} takes 3 arguments, #{args.size} given." unless args.size == 3
      raise ExprError, "TypeError: #{name}() takes numbers" unless numbers?(args, 3)
      PyNative.new(:placing, { f: [[name, args]] })
    end

    def self.product(list)
      list.map do |name, a|
        case name
        when "OffsetMatrix" then offset(a[0], a[1], a[2])
        when "RotateMatrix" then rotate(a[0], a[1], a[2])
        when "ScaleMatrix" then scale(a[0], a[1], a[2])
        else a
        end
      end.inject { |x, y| mul(x, y) }
    end

    # The value k of the way from a to b; b at once where Ren'Py has no way
    # between them (matrices of different make, None).
    def self.lerp(name, a, b, k)
      return lerp(name, a.nil? ? b[:f] : a, b[:f], spline(k, b[:knots])) if b.is_a?(Hash)
      return b if k == 1.0 || (k > 1.0 && name != "matrixtransform")
      case name
      when "orientation"
        return b if b.nil?
        (a || [0, 0, 0]).each_with_index.map { |x, i| x + ((b[i] - x + 180.0) % 360.0 - 180.0) * k }
      when "matrixanchor", "point_to"
        return b unless a.is_a?(Array) && b.is_a?(Array)
        blend(a, b, k)
      when "matrixtransform"
        return b if a.nil? || b.nil? || a.map(&:first) != b.map(&:first) || a.any? { |f| f[0] == "Matrix" }
        a.each_with_index.map { |f, i| [f[0], blend(f[1], b[i][1], k)] }
      else b
      end
    end

    # How far along a SplineMatrix is at k; its knots hold both ends.
    def self.spline(k, knots)
      ATL.spline(knots, k < 0.0 ? 0.0 : (k > 1.0 ? 1.0 : k))
    end

    def self.blend(a, b, k)
      a.each_with_index.map { |x, i| x + (b[i] - x) * k }
    end

    # How a picture standing at `from` turns to face `to` (point_to).
    def self.facing(from, to)
      a, b, c = unit(from, to)
      return IDENTITY if a.nil?
      x = Math.asin(clamp(-b))
      y = if c == 0
            b.abs == 1 ? 0.0 : Math.asin(clamp(a / Math.cos(x)))
          else
            Math.atan(a / c)
          end
      y += Math::PI if c < 0
      rotate(degrees(x), degrees(y), 0)
    end

    # The view of a camera at `from` that looks at `to`: turned about z so
    # that the horizon stays level.
    def self.looking(from, to)
      a, b, c = unit(from, to)
      return IDENTITY if a.nil?
      y = Math.asin(clamp(-a))
      x = if c == 0
            a.abs == 1 ? 0.0 : Math.asin(clamp(b / Math.cos(y)))
          else
            Math.atan(-b / c)
          end
      y = Math::PI - y if c > 0
      z = 0.0
      if x != 0.0 && y != 0.0
        up = -Math.sin(x) * Math.sin(y)
        z = Math.cos(x).abs < 1e-9 ? (up > 0 ? Math::PI / 2 : -Math::PI / 2) : Math.atan(up / Math.cos(x))
      end
      rotate(-degrees(x), -degrees(y), -degrees(z))
    end

    def self.unit(from, to)
      d = [0, 1, 2].map { |i| (to[i] - from[i]).to_f }
      n = Math.sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
      n == 0 ? [nil, nil, nil] : d.map { |v| v / n }
    end

    def self.clamp(v)
      v < -1.0 ? -1.0 : (v > 1.0 ? 1.0 : v)
    end

    def self.degrees(v)
      v * 180.0 / Math::PI
    end

    # The 3x3 map of a flat picture: its (u, v) goes through the plane map
    # [a, b, tx, d, e, ty] and then m, to [x * w, y * w, w].
    def self.plane(m, q)
      out = []
      [0, 4, 12].each do |r|
        out.push(m[r] * q[0] + m[r + 1] * q[3], m[r] * q[1] + m[r + 1] * q[4], m[r] * q[2] + m[r + 1] * q[5] + m[r + 3])
      end
      out
    end

    # A plane map's third row for a z that stays unprojected: [per u, per v,
    # at 0, 0]. The nearer of two points has the greater one.
    def self.heights(m, q)
      [m[8] * q[0] + m[9] * q[3], m[8] * q[1] + m[9] * q[4], m[8] * q[2] + m[9] * q[5] + m[11]]
    end

    # Whether a picture shows the side culled away. Its corners run
    # clockwise to the eye, which Ren'Py, reading y as if it went up, calls
    # "ccw"; a map that turns it over changes that.
    def self.culled?(face, map)
      return false if face.nil?
      d = map[0] * (map[4] * map[8] - map[5] * map[7]) - map[1] * (map[3] * map[8] - map[5] * map[6]) +
          map[2] * (map[3] * map[7] - map[4] * map[6])
      face == "ccw" ? d < 0 : d > 0
    end

    # What a depth buffer needs of a w x h picture: its outline on the
    # screen (cut where it comes nearer than near), box and z.
    def self.solid(map, heights, w, h, near)
      pts = [[0, 0], [w, 0], [w, h], [0, h]].map { |u, v| point(map, u, v) }
      pts = clip(pts) { |p| p[2] - near }.map { |x, y, k| [x / k, y / k] }
      inv = inverse(map)
      return nil if inv.nil? || pts.size < 3
      xs = pts.map(&:first)
      ys = pts.map { |p| p[1] }
      { outline: pts, box: [xs.min, ys.min, xs.max, ys.max], inv: inv, z: heights }
    end

    # The part of a convex outline where the block's value, linear along
    # each side, is not negative.
    def self.clip(pts)
      out = []
      ds = pts.map { |p| yield p }
      pts.each_with_index do |p, i|
        q = pts[i - 1]
        a = ds[i - 1]
        b = ds[i]
        out.push(q.each_with_index.map { |x, j| x + (p[j] - x) * a / (a - b) }) if (a < 0) != (b < 0)
        out.push(p) if b >= 0
      end
      out
    end

    # Whether solid b may hide a part of a, drawn after it: how near they are
    # is linear on the screen, so a corner of where they meet tells.
    def self.hides?(b, a)
      p = a[:box]
      q = b[:box]
      return false if p[0] >= q[2] || q[0] >= p[2] || p[1] >= q[3] || q[1] >= p[3]
      pts = a[:outline]
      other = b[:outline]
      turn = area(other) < 0 ? -1.0 : 1.0
      other.each_with_index do |e, i|
        s = other[i - 1]
        pts = clip(pts) { |x, y| ((e[0] - s[0]) * (y - s[1]) - (e[1] - s[1]) * (x - s[0])) * turn }
        return false if pts.size < 3
      end
      return false if area(pts).abs < 1.0
      pts.any? { |x, y| depths(b, x, y)[1] > depths(a, x, y)[0] + 0.01 }
    end

    def self.area(pts)
      sum = 0.0
      pts.each_with_index { |p, i| sum += pts[i - 1][0] * p[1] - p[0] * pts[i - 1][1] }
      sum / 2.0
    end

    # The least and greatest a solid's depth can be at a point: a picture's
    # own, or a model's `span`.
    def self.depths(s, x, y)
      return s[:span] unless s[:span].nil?
      u, v, k = point(s[:inv], x, y)
      z = s[:z][0] * u + s[:z][1] * v + s[:z][2] * k
      [z, z]
    end

    def self.point(h, u, v)
      w = h[6] * u + h[7] * v + h[8]
      [h[0] * u + h[1] * v + h[2], h[3] * u + h[4] * v + h[5], w]
    end

    # A 3x3 map's inverse; nil for a picture seen edge on.
    def self.inverse(h)
      a = h[4] * h[8] - h[5] * h[7]
      b = h[5] * h[6] - h[3] * h[8]
      c = h[3] * h[7] - h[4] * h[6]
      d = h[0] * a + h[1] * b + h[2] * c
      return nil if d.abs < 1e-9
      [a, h[2] * h[7] - h[1] * h[8], h[1] * h[5] - h[2] * h[4],
       b, h[0] * h[8] - h[2] * h[6], h[2] * h[3] - h[0] * h[5],
       c, h[1] * h[6] - h[0] * h[7], h[0] * h[4] - h[1] * h[3]].map { |x| x / d }
    end

    # The part [left, top, right, bottom] of a sw x sh picture that points
    # [x * w, y * w, w] may cover: all of it when one is nearer than near.
    def self.covered(pts, near, sw, sh)
      return [0, 0, sw, sh] unless pts.all? { |p| p[2] >= near } && !pts.empty?
      xs = pts.map { |p| p[0] / p[2] }
      ys = pts.map { |p| p[1] / p[2] }
      [[xs.min.floor - 1, 0].max, [ys.min.floor - 1, 0].max, [xs.max.ceil + 1, sw].min, [ys.max.ceil + 1, sh].min]
    end

    # As covered, for a w x h picture drawn through the map.
    def self.reach(map, w, h, near, sw, sh)
      covered([[0, 0], [w, 0], [w, h], [0, h]].map { |u, v| point(map, u, v) }, near, sw, sh)
    end

    # An inverse map read from (x, y) on, as Bitmap#_warp_blt takes it.
    def self.from(inv, x, y)
      [0, 3, 6].flat_map { |i| [inv[i], inv[i + 1], inv[i] * x + inv[i + 1] * y + inv[i + 2]] }
    end

    # How high a picture is at a pixel, from its heights and its inverse map
    # as Bitmap#_warp_blt takes them: with no lens Ren'Py shows only what is
    # less than one from the screen's plane.
    def self.depth_row(heights, inv)
      [0, 1, 2].map { |i| heights[0] * inv[i] + heights[1] * inv[i + 3] + heights[2] * inv[i + 6] }
    end

    # How much of a w x h picture depth_row leaves with no lens: :whole,
    # :part or :none.
    def self.slice(heights, w, h)
      zs = [[0, 0], [w, 0], [w, h], [0, h]].map { |u, v| heights[0] * u + heights[1] * v + heights[2] }
      return :none if zs.min > 1 || zs.max < -1
      zs.min < -1 || zs.max > 1 ? :part : :whole
    end

    # The nearest and farthest distance drawn, over the unscaled plane's.
    def self.range(lens)
      lens.nil? ? [0.001, 1000.0] : [lens[0] / lens[1].to_f, lens[2] / lens[1].to_f]
    end

    # [zoom x, zoom y, degrees clockwise, mirrored] when the map only scales,
    # turns and moves a w x h picture, which a sprite does itself; else nil.
    def self.upright(h, w, hh)
      k = h[8]
      return nil if k <= 0 || (h[6] * w).abs > k * 0.0002 || (h[7] * hh).abs > k * 0.0002
      a, b, c, d = [h[0], h[1], h[3], h[4]].map { |x| x / k }
      sx = Math.sqrt(a * a + c * c)
      sy = Math.sqrt(b * b + d * d)
      return nil if sx == 0 || sy == 0 || (a * b + c * d).abs > sx * sy * 0.0005
      flip = a * d - b * c < 0
      [sx, sy, degrees(flip ? Math.atan2(-c, -a) : Math.atan2(c, a)), flip]
    end
  end

  class ATL
    # Whether a step placed the image out of the plane (or is a camera).
    def staged?
      !@space.empty? || @flags["zzoom"] || Stage::NUMBERS.any? { |p| @state[p] != 0 }
    end

    # The value of one of Stage::VALUES, nil when unset.
    def space(name)
      @space[name]
    end

    # The camera's lens, nil unless `perspective` is on.
    def lens(store)
      Stage.lens(@space["perspective"], @dims["xpos"], store)
    end

    # The image's box on its layer: [x, y, w, h].
    def box
      bw, bh = extent(*child_size)
      cx, cy = placement
      [cx - bw / 2.0, cy - bh / 2.0, bw, bh]
    end

    # Where a camera with this transform stands, over a w x h layer.
    def eye(w, h, lens)
      x, y = camera_at(w, h)
      [x + w / 2.0, y + h / 2.0, @state["zpos"] + lens[1]]
    end

    def camera_at(w, h)
      ax, ay = anchor_raw(w, h)
      [@state["xpos"] - ATL.in_box(ax, w) + @state["xoffset"], @state["ypos"] - ATL.in_box(ay, h) + @state["yoffset"]]
    end

    # The layer as this camera sees it, in the order of Ren'Py's
    # camera_matrix_operations.
    def view(w, h, lens)
      x, y = camera_at(w, h)
      m = Stage.offset(-x, -y, -@state["zpos"])
      z = lens[1]
      turn = []
      poi = @space["point_to"]
      turn.push(Stage.looking(eye(w, h, lens), poi)) if poi.is_a?(Array)
      [@space["orientation"], Stage::NUMBERS[1..].map { |p| @state[p] }].each do |r|
        turn.push(Stage.rotate(-r[0], -r[1], -r[2])) unless r.nil?
      end
      turn = turn.inject { |a, b| Stage.mul(b, a) }
      m = Stage.mul(Stage.offset(w / 2.0, h / 2.0, z), Stage.mul(turn, Stage.mul(Stage.offset(-w / 2.0, -h / 2.0, -z), m)))
      m = Stage.mul(Stage.about(Stage.rotate(0, 0, -@state["rotate"]), w / 2.0, h / 2.0), m)
      Stage.mul(placing(w, h, lens), m)
    end

    # The w x h box, its corner at (x, y) of the layer, in the layer's space.
    # eye is where Camera() stands; at: see corner.
    def stand(x, y, w, h, lens, eye, at = corner(*child_size))
      x += at[0]
      y += at[1]
      Stage.mul(Stage.offset(x, y, 0), Stage.mul(standing(x - at[0], y - at[1], w, h, lens, eye), Stage.offset(-x, -y, 0)))
    end

    private

    def standing(x, y, w, h, lens, eye)
      own = lens(Renpy::PyRef.store || {})
      return Stage.mul(ScreenGroup.projection(w, h, own), view(w, h, own)) unless own.nil?
      ax, ay = matrix_anchor(w, h)
      poi = @space["point_to"]
      poi = eye if poi == :camera
      m = poi.nil? ? Stage::IDENTITY : Stage.facing([x + ax, y + ay, @state["zpos"]], poi)
      o = @space["orientation"]
      m = Stage.mul(Stage.rotate(o[0], o[1], o[2]), m) unless o.nil?
      m = Stage.mul(Stage.rotate(@state["xrotate"], @state["yrotate"], @state["zrotate"]), m)
      m = Stage.mul(Stage.offset(0, 0, @state["zpos"]), Stage.about(m, ax, ay))
      Stage.mul(placing(w, h, lens), m)
    end

    def matrix_anchor(w, h)
      a = @space["matrixanchor"] || [0.5, 0.5]
      [a[0].is_a?(Integer) ? a[0] : a[0] * w, a[1].is_a?(Integer) ? a[1] : a[1] * h]
    end

    # matrixtransform about the anchor, then zzoom, which undoes how much
    # smaller the distance makes the image.
    def placing(w, h, lens)
      f = @space["matrixtransform"]
      m = f.nil? ? Stage::IDENTITY : Stage.about(Stage.product(f), *matrix_anchor(w, h))
      return m if !@flags["zzoom"] || lens.nil?
      k = (lens[1] - @state["zpos"]) / lens[1].to_f
      Stage.mul(Stage.about(Stage.scale(k, k, 1), w / 2.0, h / 2.0), m)
    end

    # One of Stage::VALUES as the script gives it now, or [:value, v] read
    # already.
    def space_of(name, v)
      return v[1] if v[0] == :value
      scope = (PyRef.store || {}).dup
      (v[2] || {}).each { |k, x| scope[k] = x }
      got = Stage.value(name, Expr.value(v[1], scope))
      return got unless got == :bad
      $stderr.puts "[RENPY-ATL] #{@label}: #{name} #{v[1]} is no value for it; not applied"
      nil
    rescue ExprError => e
      $stderr.puts "[RENPY-ATL] #{@label}: #{name} #{v[1]}: #{e.message}"
      nil
    end

    def set_space(name, v)
      v = v[:f] if v.is_a?(Hash)
      v.nil? ? @space.delete(name) : @space[name] = v
    end

    def lerp_space(pairs, k)
      return if pairs.nil?
      pairs.each { |name, q| set_space(name, Stage.lerp(name, q[0], q[1], k)) }
    end
  end
end

class RenpyVN
  class PlayScene
    private

    # A layer drawn on the 3D stage: { m: layer space to the screen, and its
    # factors proj: * eyes: (the camera) * world:, alpha:, lens:, eye: }, nil
    # when nothing on it leaves the plane. Transforms wrap as in layer_map; a
    # camera with `perspective` sees all before it.
    def layer_space(layer)
      tf = (@layer_tf || {})[layer] || {}
      players = %w[show_layer camera].flat_map { |k| tf[k].nil? ? [] : tf[k][0] }
      return nil unless players.any?(&:staged?) || (layer == "master" && (staged_players.any?(&:staged?) || model_shown? || space_shown?))
      stage = Renpy::Stage
      w = RGSS::Graphics.width.to_f
      h = RGSS::Graphics.height.to_f
      sp = { alpha: 1.0, lens: nil, eye: nil, cull: nil }
      sp[:solids] = [] if players.any? { |pl| pl.space("gl_depth") }
      cam = players.find { |pl| !pl.lens(@store).nil? }
      sp[:lens] = cam.lens(@store) unless cam.nil?
      sp[:eye] = cam.nil? ? [w / 2.0, h / 2.0, stage.lens(true, w, @store)[1]] : cam.eye(w, h, sp[:lens])
      m = stage::IDENTITY
      cw = w
      ch = h
      at = {}
      off = [0.0, 0.0]
      players.each do |pl|
        sp[:alpha] *= pl.alpha
        sp[:cull] ||= pl.space("gl_cull_face")
        lens = pl.lens(@store)
        if lens.nil?
          pd = pl.placed(cw, ch)
          %w[xpos ypos xanchor yanchor].each { |p| at[p] = pd[p] unless pd[p].nil? }
          off = [off[0] + pd["xoffset"], off[1] + pd["yoffset"]]
          nw, nh = pl.extent(cw, ch)
          from = pl.corner(cw, ch)
          m = stage.mul(stage.offset(-cw / 2.0, -ch / 2.0, 0), m)
          m = stage.mul(stage.mul(stage.rotate(0, 0, pl.angle), stage.scale(pl.zoom, pl.zoom, 1)), m)
          m = stage.mul(stage.offset(nw / 2.0, nh / 2.0, 0), m)
          cw = nw
          ch = nh
          m = stage.mul(pl.stand(0, 0, cw, ch, sp[:lens], sp[:eye], from), m)
        else
          m = stage.mul(settled(at, off, cw, ch), m)
          at = {}
          off = [0.0, 0.0]
          cw = w * pl.zoom_x
          ch = h * pl.zoom_y
          seen = stage.mul(pl.view(cw, ch, lens), stage.scale(pl.zoom_x, pl.zoom_y, 1))
          if sp[:world].nil?
            sp[:world] = m
            sp[:eyes] = seen
            m = stage.projection(cw, ch, lens)
          else
            m = stage.mul(stage.projection(cw, ch, lens), stage.mul(seen, m))
          end
        end
      end
      m = stage.mul(settled(at, off, cw, ch), m)
      if sp[:world].nil?
        sp[:world] = m
        sp[:eyes] = m = stage::IDENTITY
      end
      sp[:proj] = m
      sp[:m] = stage.mul(m, stage.mul(sp[:eyes], sp[:world]))
      sp
    end

    def settled(at, off, cw, ch)
      none = [:px, 0.0]
      Renpy::Stage.offset((at["xpos"] || 0.0) - Renpy::ATL.in_box(at["xanchor"] || none, cw) + off[0],
                          (at["ypos"] || 0.0) - Renpy::ATL.in_box(at["yanchor"] || none, ch) + off[1], 0)
    end

    def staged_players
      out = @atl.values
      (@atl_kids || []).each { |rec| rec[2].each { |_, pl| out.push(pl) } }
      @hiding.each_value { |e| out.push(e[1]) } unless @hiding.nil?
      out
    end

    # The transform of a sprite of the master layer, nil for one without.
    def sprite_player(spr)
      tag = @shown.keys.find { |t| @shown[t].equal?(spr) }
      return @atl[tag] unless tag.nil?
      e = @hiding.nil? ? nil : @hiding.values.find { |x| x[0].equal?(spr) }
      e ||= (@atl_kids || []).flat_map { |r| r[2] }.find { |k, _| k.equal?(spr) }
      e.nil? ? nil : e[1]
    end

    def sprite_cull(spr, sp)
      pl = sprite_player(spr)
      own = pl.nil? ? nil : pl.space("gl_cull_face")
      own || sp[:cull]
    end

    # Where a sprite of the master layer stands in its space.
    def sprite_stand(spr, sp)
      pl = sprite_player(spr)
      return nil if pl.nil? || !pl.staged?
      x, y, w, h = pl.box
      pl.stand(x, y, w, h, sp[:lens], sp[:eye])
    end

    # Draws a sprite where the stage puts it: by the sprite's own zoom and
    # angle when it still faces the camera, else as a picture drawn in
    # perspective (warp_sprite).
    def stage_sprite(spr, sp, live)
      return if spr.bitmap.nil? || spr.visible == false
      model = live ? nil : model_of(spr)
      return stage_model(spr, model, sp) unless model.nil?
      rec = live ? nil : space_of(spr)
      return stage_space(spr, rec, sp) unless rec.nil?
      box = spr.src_rect
      w = box.width
      h = box.height
      return if w < 1 || h < 1
      stand = live ? nil : sprite_stand(spr, sp)
      m = stand.nil? ? sp[:m] : Renpy::Stage.mul(sp[:m], stand)
      ox, oy = sprite_pivot(spr)
      flat = sprite_plane(spr, ox, oy, w)
      map = Renpy::Stage.plane(m, flat)
      save_sprite(spr, ox, oy)
      fade_sprite(spr, sp[:alpha])
      ws = [[0, 0], [w, 0], [w, h], [0, h]].map { |u, v| Renpy::Stage.point(map, u, v)[2] }
      lens = (live ? nil : sprite_player(spr)&.lens(@store)) || sp[:lens]
      near, far = Renpy::Stage.range(lens)
      if ws.max < near || ws.min > far || Renpy::Stage.culled?(live ? sp[:cull] : sprite_cull(spr, sp), map)
        spr.visible = false
        return
      end
      heights = Renpy::Stage.heights(m, flat)
      part = lens.nil? ? Renpy::Stage.slice(heights, w, h) : :whole
      if part == :none
        spr.visible = false
        return
      end
      slope = part == :part ? heights : nil
      solid = sp[:solids].nil? ? nil : Renpy::Stage.solid(map, heights, w, h, near)
      unless solid.nil?
        solid[:cuts] = depth_cuts(sp[:solids], solid)
        solid[:picture] = [spr.bitmap, box.x, box.y, w, h, solid[:inv], solid[:z], near, far]
        sp[:solids].push(solid)
        return warp_sprite(spr, map, box, near, far, live, slope, solid) unless solid[:cuts].empty?
      end
      up = ws.min < near || ws.max > far ? nil : Renpy::Stage.upright(map, w, h)
      return warp_sprite(spr, map, box, near, far, live, slope) if up.nil? || !slope.nil?
      x, y, k = Renpy::Stage.point(map, ox, oy)
      spr.x = (x / k - ox).round
      spr.y = (y / k - oy).round
      spr.zoom_x = up[0]
      spr.zoom_y = up[1]
      spr.mirror = up[3] unless (spr.mirror ? true : false) == up[3]
      pin_sprite(spr, ox, oy, -up[2])
    end

    # Whether a model is on the master layer: only the stage draws those.
    def model_shown?
      !@models.nil? && !@models.empty? && layer_sprites("master").any? { |s| !model_of(s).nil? }
    end

    # The sprite's note_space record while it shows that picture whole: one
    # cut or drawn on by its transform is a flat picture.
    def space_of(spr)
      rec = (@spaces || []).find { |q| q[0].equal?(spr) }
      return nil if rec.nil? || !spr.bitmap.equal?(rec[2])
      box = spr.src_rect
      box.x == 0 && box.y == 0 && box.width == rec[2].width && box.height == rec[2].height ? rec : nil
    end

    def space_shown?
      !@spaces.nil? && !@spaces.empty? && layer_sprites("master").any? { |s| !space_of(s).nil? }
    end

    # Draws a displayable object with 3D parts where the stage puts its
    # sprite, on a bitmap of the part of the screen it covers.
    def stage_space(spr, rec, sp)
      stage = Renpy::Stage
      ox, oy = sprite_pivot(spr)
      q = sprite_plane(spr, ox, oy, rec[2].width)
      own = [q[0], q[1], 0.0, q[2], q[3], q[4], 0.0, q[5], 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
      stand = sprite_stand(spr, sp)
      own = stage.mul(stand, own) unless stand.nil?
      own = stage.mul(own, stage.offset(rec[3], rec[4], 0)) unless rec[3] == 0 && rec[4] == 0
      m = stage.mul(sp[:m], own)
      save_sprite(spr, ox, oy)
      fade_sprite(spr, sp[:alpha])
      pts = Painter.spread(rec[1], m)
      l, t, r, b = stage.covered(pts, stage.range(sp[:lens])[0], RGSS::Graphics.width, RGSS::Graphics.height)
      if r <= l || b <= t
        spr.visible = false
        return
      end
      cuts = []
      unless sp[:solids].nil?
        # One depth for all of it: its parts hide each other only by order.
        z = Renpy::Model.moved(m, [rec[1].data[:w] / 2.0, rec[1].data[:h] / 2.0, 0])[2]
        solid = { outline: [[l, t], [r, t], [r, b], [l, b]], box: [l, t, r, b], span: [z, z], m: m }
        cuts = depth_cuts(sp[:solids], solid)
        sp[:solids].push(solid)
      end
      drawn = warped(spr)
      cull = sprite_cull(spr, sp)
      key = [m, [l, t, r, b], cull, cuts_key(cuts), Painter.ticking?(rec[1]) || ticking_look?(sp) ? Renpy::Shader.time : nil, look_key(sp)]
      if drawn[1] != key || !drawn[3].equal?(rec[1])
        out = warped_bitmap(drawn, r - l, b - t)
        out.clear
        place = Renpy::Model.place(stage.mul(sp[:world], own), sp[:eyes], sp[:proj], sp[:lens])
        painter.paint_space(out, rec[1], place, cull, l, t)
        light_drawn(out, sp[:look][:tint]) unless look_key(sp).nil?
        cut_depth(out, l, t, screen_picture(out, l, t, r, b, z), cuts)
        drawn[1] = key
        drawn[3] = rec[1]
      end
      solid[:picture] = screen_picture(drawn[2], l, t, r, b, z) unless solid.nil?
      show_warped(spr, drawn, l, t)
    end

    def look_key(sp)
      sp[:look].nil? ? nil : sp[:look][:tint]
    end

    def ticking_look?(sp)
      tint = look_key(sp)
      !tint.nil? && !tint[2].nil? && tint[2][3]
    end

    # A solid's picture that lies flat on a part of the screen.
    def screen_picture(bitmap, l, t, r, b, z)
      [bitmap, 0, 0, r - l, b - t, [1, 0, -l, 0, 1, -t, 0, 0, 1], [0, 0, z], 0.001, 1000.0]
    end

    # gl_depth: the solids drawn before that may hide a part of solid. As in
    # Ren'Py the order drawn in stays, and what is clear in a nearer picture
    # still hides what is drawn after it.
    def depth_cuts(solids, solid)
      solids.select { |s| Renpy::Stage.hides?(s, solid) }
    end

    # What is kept to tell whether a cut picture is still right.
    def cuts_key(cuts)
      cuts.map { |s| [s[:picture], s[:m]] }
    end

    def cut_depth(out, x, y, picture, cuts)
      out._depth_cut(x, y, [picture] + cuts.map { |s| s[:picture] }) unless cuts.empty?
    end

    # The sprite's own placement as a plane map of its picture.
    def sprite_plane(spr, ox, oy, w)
      r = -sprite_num(spr.angle, 0) * Math::PI / 180.0
      c = Math.cos(r)
      s = Math.sin(r)
      zx = sprite_num(spr.zoom_x, 1.0)
      zy = sprite_num(spr.zoom_y, 1.0)
      px = ox
      if spr.mirror
        zx = -zx
        px = w - ox
      end
      [c * zx, -s * zy, sprite_num(spr.x, 0) + ox - c * zx * px + s * zy * oy,
       s * zx, c * zy, sprite_num(spr.y, 0) + oy - s * zx * px - c * zy * oy]
    end

    # The sprite's record of what stage_sprite drew for it: [sprite, key,
    # bitmap, picture].
    def warped(spr)
      @warped ||= []
      rec = @warped.find { |q| q[0].equal?(spr) }
      return rec unless rec.nil?
      @warped.push([spr, nil, nil, nil])
      $stderr.puts "[RENPY-STAGE] #{model_of(spr).nil? ? 'a picture drawn in perspective' : 'a model drawn'}"
      @warped[-1]
    end

    def warped_bitmap(rec, w, h)
      out = rec[2]
      if out.nil? || out.width != w || out.height != h
        out.dispose unless out.nil?
        out = RGSS::Bitmap.new(w, h)
      end
      rec[2] = out
    end

    # The sprite shows its record's bitmap at (x, y) of the screen.
    def show_warped(spr, rec, x, y)
      spr.bitmap = rec[2]
      spr.src_rect = RGSS::Rect.new(0, 0, rec[2].width, rec[2].height)
      spr.mirror = false if spr.mirror
      spr.zoom_x = 1.0
      spr.zoom_y = 1.0
      spr.x = x
      spr.y = y
      pin_sprite(spr, 0, 0, 0)
    end

    # The sprite shows its picture as the map draws it on a bitmap of the
    # part of the screen it covers. Kept while nothing about it changes.
    def warp_sprite(spr, map, box, near, far, live, slope, solid = nil)
      l, t, r, b = Renpy::Stage.reach(map, box.width, box.height, near, RGSS::Graphics.width, RGSS::Graphics.height)
      inv = r <= l || b <= t ? nil : Renpy::Stage.inverse(map)
      if inv.nil?
        spr.visible = false
        return
      end
      src = spr.bitmap
      tint = (@tinted || []).find { |q| q[0].equal?(spr) }
      cuts = solid.nil? ? [] : solid[:cuts]
      crisp = nearest?(sprite_player(spr))
      key = [map, tint.nil? ? nil : tint[2], [box.x, box.y, box.width, box.height], [l, t, r, b], crisp, slope, cuts_key(cuts)]
      rec = warped(spr)
      if rec[1] != key || !src.equal?(rec[3]) || live || redrawn_in_place?(spr, src, tint)
        out = warped_bitmap(rec, r - l, b - t)
        from = Renpy::Stage.from(inv, l, t)
        out._warp_blt(src, box.x, box.y, box.width, box.height, *from, near, far, crisp,
                      *(slope.nil? ? [] : Renpy::Stage.depth_row(slope, from)))
        cut_depth(out, l, t, solid[:picture], cuts) unless solid.nil?
        rec[1] = key
        rec[3] = src
      end
      show_warped(spr, rec, l, t)
    end

    # Pictures drawn on again without a new bitmap: movies, live widgets and
    # shaders that read the clock.
    def redrawn_in_place?(spr, src, tint)
      return true if !tint.nil? && !tint[2][2].nil? && tint[2][2][3]
      lit = lit_record(spr)
      return true if !lit.nil? && lit[4] && src.equal?(lit[3])
      from = tint.nil? ? src : tint[1]
      return true if !@movies.nil? && @movies.any? { |r| from.equal?(r[:bitmap]) }
      !@widgets.nil? && @widgets.any? { |_, e| e[:spr].equal?(spr) }
    end

    def drop_warped(live)
      return if @warped.nil? || @warped.empty?
      @warped.reject! do |r|
        gone = r[0].disposed? || live.none? { |s| s.equal?(r[0]) }
        r[2].dispose if gone && !r[2].nil?
        gone
      end
    end
  end
end
