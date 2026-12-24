# frozen_string_literal: true

# The regions of gdi32.dll that a script makes for ClipBlt of TRGSSX.dll (docs/rgss-dll.md). A region is its rows: y to
# the sorted x where the row enters and leaves it.
class Win32API
  module Region
    AND = 1
    OR = 2
    XOR = 3
    DIFF = 4
    COPY = 5
    ERROR = 0
    EMPTY = 1
    SIMPLE = 2
    COMPLEX = 3
    WINDING = 2
    KEEPS = {
      AND => ->(a, b) { a && b }, OR => ->(a, b) { a || b }, XOR => ->(a, b) { a != b }, DIFF => ->(a, b) { a && !b }
    }.freeze
    @regions = {}
    @last = 0

    class << self
      def add(rows)
        @last += 4
        @regions[@last] = rows
        @last
      end

      def delete(handle) = @regions.delete(handle) ? 1 : 0

      # A region's spans as RGSS.bitmap_copy takes them; nil for a handle that is none, which clips nothing.
      def rows(handle)
        region = @regions[handle]
        region && region.to_a.flat_map { |y, edges| edges.each_slice(2).flat_map { |span| [y, *span] } }.pack('l*')
      end

      def rectangle(left, top, right, bottom)
        left, right = right, left if right < left
        top, bottom = bottom, top if bottom < top
        left == right ? {} : (top...bottom).to_h { |y| [y, [left, right]] }
      end

      # Windows leaves the last column and row of an ellipse's rectangle out.
      def ellipse(left, top, right, bottom)
        round_rectangle(left, top, right, bottom, (right - left).abs, (bottom - top).abs)
      end

      def round_rectangle(left, top, right, bottom, across, down)
        rows = rectangle(left, top, right, bottom)
        return {} if rows.empty?

        left, right = [left, right].minmax
        top, bottom = [top, bottom].minmax
        right -= 1
        bottom -= 1
        across = [across.abs, right - left].min
        down = [down.abs, bottom - top].min
        rows.delete(bottom)
        rows.each_key do |y|
          edge = [y - top, bottom - 1 - y].min
          cut = 2 * edge + 1 < down ? inset(across, down, edge) : 0
          rows[y] = [left + cut, right - cut]
        end
        rows.reject { |_y, edges| edges[0] >= edges[1] }
      end

      def polygon(points, mode)
        return {} if points.size < 3

        sides = points.each_with_index.map { |point, i| [point, points[(i + 1) % points.size]] }
        ys = points.map { |point| point[1] }
        rows = {}
        (ys.min...ys.max).each do |y|
          edges = spans(crossings(sides, y), mode)
          rows[y] = edges unless edges.empty?
        end
        rows
      end

      def combine(target, one, other, mode)
        first = @regions[one]
        second = @regions[other]
        return ERROR unless @regions.key?(target) && first && (mode == COPY || (second && KEEPS[mode]))

        rows = mode == COPY ? first.dup : merged(first, second, KEEPS[mode])
        @regions[target] = rows
        return EMPTY if rows.empty?

        edges = rows.values.first
        rows.values.all? { |row| row == edges } && edges.size == 2 && rows.size == rows.keys.max - rows.keys.min + 1 ? SIMPLE : COMPLEX
      end

      private

      # How many pixels an ellipse's row, `edge` from its top, leaves out at each end.
      def inset(across, down, edge)
        rise = (down - 2 * edge - 1).to_f / down
        reach = Math.sqrt(1 - rise * rise) * across
        ((across - reach) / 2 - 0.5).ceil
      end

      # Where a row meets a polygon's sides, left to right, each with the side's direction.
      def crossings(sides, y)
        met = sides.select { |from, to| (from[1] <= y) != (to[1] <= y) }
        met.map do |from, to|
          # rounded up
          x = from[0] - ((from[1] - y) * (to[0] - from[0])).div(to[1] - from[1])
          [x, from[1] < to[1] ? 1 : -1]
        end.sort
      end

      def spans(crossings, mode)
        edges = []
        turns = 0
        crossings.each do |x, direction|
          was = turns
          turns = mode == WINDING ? turns + direction : 1 - turns
          edges << x if (was == 0) != (turns == 0)
        end
        tidy(edges)
      end

      # Takes out the spans of no width.
      def tidy(edges)
        kept = []
        edges.each { |x| kept.last == x ? kept.pop : kept << x }
        kept
      end

      def merged(first, second, keep)
        rows = {}
        (first.keys | second.keys).sort.each do |y|
          edges = merged_row(first[y] || [], second[y] || [], keep)
          rows[y] = edges unless edges.empty?
        end
        rows
      end

      def merged_row(one, other, keep)
        inside = false
        (one | other).sort.select do |x|
          now = keep.call(one.count { |edge| edge <= x }.odd?, other.count { |edge| edge <= x }.odd?)
          changed = now != inside
          inside = now
          changed
        end
      end
    end
  end

  fallback('gdi32', 'CreateRectRgn') { |*box| Region.add(Region.rectangle(*box)) }
  fallback('gdi32', 'CreateRectRgnIndirect') { |rect| Region.add(Region.rectangle(*rect.unpack('l4'))) }
  fallback('gdi32', 'CreateRoundRectRgn') { |*box| Region.add(Region.round_rectangle(*box)) }
  fallback('gdi32', 'CreateEllipticRgn') { |*box| Region.add(Region.ellipse(*box)) }
  fallback('gdi32', 'CreateEllipticRgnIndirect') { |rect| Region.add(Region.ellipse(*rect.unpack('l4'))) }
  fallback('gdi32', 'CreatePolygonRgn') do |points, count, mode|
    Region.add(Region.polygon(points.unpack('l*').each_slice(2).first(count), mode))
  end
  fallback('gdi32', 'CombineRgn') { |*args| Region.combine(*args) }
  fallback('gdi32', 'DeleteObject') { |handle| Region.delete(handle) }
end
