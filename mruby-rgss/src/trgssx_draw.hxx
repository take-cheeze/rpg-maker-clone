// The drawing of TRGSSX.dll (KGC's bitmap extension for RPG Maker XP) that the
// engine's own Bitmap has no counterpart for: blending, raster operations,
// polygons and slanted copies. What each computes was read off the DLL's own
// results. A canvas has width, height, get(x, y, int rgba[4]) and
// put(x, y, const int rgba[4]).
#pragma once

// The C functions: the Maix toolchain's <cmath> has no std::trunc, std::lround
// or std::hypot of two.
#include <math.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace trgssx {

struct Point {
  double x, y;
};

// One channel of a BlendBlt type (0 to 4) or a RopBlt raster operation, for
// the target's `d` and the source's `s`.
inline int mix_channel(int op, int d, int s) {
  switch (op) {
    case 1:
      return std::min(d + s, 255);
    case 2:
      return std::max(d - s, 0);
    case 3:
      return d * s / 255;
    case 4:
      return std::min(d + d * s / 255, 255);
    case 0x00EE0086:  // SRCPAINT
      return d | s;
    case 0x008800C6:  // SRCAND
      return d & s;
    case 0x00660046:  // SRCINVERT
      return d ^ s;
    case 0x00440328:  // SRCERASE
      return s & ~d & 255;
    case 0x00330008:  // NOTSRCCOPY
      return ~s & 255;
    case 0x001100A6:  // NOTSRCERASE
      return ~(d | s) & 255;
    default:  // normal, SRCCOPY
      return s;
  }
}

inline bool known_op(int op) {
  switch (op) {
    case 0x00CC0020:
    case 0x00EE0086:
    case 0x008800C6:
    case 0x00660046:
    case 0x00440328:
    case 0x00330008:
    case 0x001100A6:
      return true;
    default:
      return op >= 0 && op <= 4;
  }
}

// `s`, put through `op` with the target's colour, over the target pixel.
template <class C>
void over(C& c, int x, int y, const int* s, int op = 0) {
  if (s[3] <= 0)
    return;
  int d[4], out[4];
  c.get(x, y, d);
  const bool plain = op == 0 || op == 0x00CC0020;
  out[3] = s[3] + d[3] - s[3] * d[3] / 255;
  for (int i = 0; i < 3; ++i) {
    const int above = mix_channel(op, d[i], s[i]);
    out[i] =
        d[3] == 0 || s[3] == 255 ? above
        : plain
            ? (above * s[3] * 255 + d[i] * d[3] * (255 - s[3])) / (out[3] * 255)
            : std::min(
                  (above * s[3] + d[i] * (d[3] * (255 - s[3]) / 255)) / out[3],
                  255);
  }
  c.put(x, y, out);
}

// A pen's or brush's colour, multiplied by its alpha, over `cover` 255ths of
// the target pixel. The DLL has GDI+ write such colours into a bitmap that
// keeps them plain, so a translucent one comes out darker than asked for, and
// what it covers counts for no more than its alpha.
template <class C>
void paint(C& c, int x, int y, const double* s, int cover) {
  int d[4], out[4];
  c.get(x, y, d);
  const double part = cover / 255.0, rest = 1 - s[3] * part / 255;
  for (int i = 0; i < 4; ++i)
    out[i] = std::min(
        static_cast<int>(s[i] * part + std::min(d[i], d[3]) * rest + 0.5), 255);
  c.put(x, y, out);
}

// BlendBlt, RopBlt and ClipBlt. `spans` limits the drawing to rows of
// (y, left, right) relative to the target's corner, unless it is null.
template <class C, class S>
void copy(C& c,
          int64_t dx,
          int64_t dy,
          int64_t w,
          int64_t h,
          const S& from,
          int64_t sx,
          int64_t sy,
          int op,
          const int32_t* spans,
          size_t span_count) {
  const int64_t top = std::max({int64_t(0), -dy, -sy});
  const int64_t bottom = std::min({h, c.height - dy, from.height - sy});
  const int64_t left = std::max({int64_t(0), -dx, -sx});
  const int64_t right = std::min({w, c.width - dx, from.width - sx});
  const auto row = [&](int64_t y, int64_t x0, int64_t x1) {
    if (y < top || y >= bottom)
      return;
    x1 = std::min(x1, right);
    for (int64_t x = std::max(x0, left); x < x1; ++x) {
      int s[4];
      from.get(static_cast<int>(sx + x), static_cast<int>(sy + y), s);
      over(c, static_cast<int>(dx + x), static_cast<int>(dy + y), s, op);
    }
  };
  if (!spans) {
    for (int64_t y = top; y < bottom; ++y)
      row(y, left, right);
    return;
  }
  for (size_t i = 0; i < span_count; ++i)
    row(spans[i * 3], spans[i * 3 + 1], spans[i * 3 + 2]);
}

// SkewBltR: every row of the source one step further to the side than the one
// below it, `slope` degrees off upright. Between two pixels it takes a share
// of each, or the nearest one.
template <class C, class S>
void skew(C& c,
          int dx,
          int dy,
          const S& from,
          int sx,
          int sy,
          int w,
          int h,
          int slope,
          int opacity,
          bool nearest) {
  if (w <= 0 || h <= 0 || slope <= -90 || slope >= 90)
    return;
  const double lean =
      ::trunc(h * std::tan(std::abs(slope) * 3.14159265358979323846 / 180));
  opacity = std::clamp(opacity, 0, 255);
  for (int y = std::max(0, -dy); y < std::min(h, c.height - dy); ++y) {
    if (sy + y < 0 || sy + y >= from.height)
      continue;
    const double shift =
        slope < 0 ? lean * (y + 1) / h : lean - lean * (y + 1) / h;
    const double first = std::ceil(dx + shift - 1e-9);
    for (double x = std::max(first, 0.0); x < c.width; ++x) {
      const double at = x - dx - shift;
      if (at >= w - 1e-9)
        break;
      const int whole = static_cast<int>(at + 1e-9);
      const int share =
          nearest ? 0 : static_cast<int>(::lround((at - whole) * 256));
      int a[4] = {0, 0, 0, 0}, b[4] = {0, 0, 0, 0};
      if (sx + whole >= 0 && sx + whole < from.width)
        from.get(sx + whole, sy + y, a);
      if (share > 0 && sx + whole + 1 >= 0 && sx + whole + 1 < from.width)
        from.get(sx + whole + 1, sy + y, b);
      // The DLL has GDI+ read the source's plain colours as multiplied by their
      // alpha, so a translucent pixel comes out brighter than it is. Beyond the
      // source's edge is transparent black.
      double mixed[4];
      for (int i = 0; i < 4; ++i)
        mixed[i] = (std::min(a[i], a[3]) * (256 - share) +
                    std::min(b[i], b[3]) * share) /
                   256;
      paint(c, static_cast<int>(x), dy + y, mixed, opacity);
    }
  }
}

// How much of a pixel a shape covers, 0 to 255. The DLL draws on a bitmap that
// is upside down to GDI+, so row y is sampled at y + 1. With `smooth`, 8 x 8
// samples around it are counted instead of the one.
template <class F>
int coverage(bool smooth, int x, int y, F inside) {
  if (!smooth)
    return inside(x, y + 1) ? 255 : 0;
  int n = 0;
  for (int j = 0; j < 8; ++j)
    for (int i = 0; i < 8; ++i)
      n += inside(x + (i - 3.5) / 8, y + 1 + (j - 3.5) / 8);
  return n * 255 / 64;
}

inline double cross(Point a, Point b, Point p) {
  return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
}

// Whether (x, y) is inside `pts`: by the even-odd rule, or by any winding. The
// lower and left edges belong to it.
inline bool inside(const std::vector<Point>& pts,
                   double x,
                   double y,
                   bool winding = false) {
  int turns = 0;
  for (size_t i = 0; i < pts.size(); ++i) {
    const Point a = pts[i], b = pts[(i + 1) % pts.size()];
    if ((a.y < y) == (b.y < y))
      continue;
    if (a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y) <= x)
      turns += a.y < b.y ? 1 : -1;
    else
      continue;
    if (!winding)
      turns &= 1;
  }
  return turns != 0;
}

struct Box {
  int left, top, right, bottom;
};

// The pixels of a canvas that `pts`, grown by `margin`, may touch.
template <class C>
Box bounds(const C& c, const std::vector<Point>& pts, double margin) {
  double x0 = c.width, y0 = c.height, x1 = -1, y1 = -1;
  for (const Point& p : pts) {
    x0 = std::min(x0, p.x - margin);
    y0 = std::min(y0, p.y - margin);
    x1 = std::max(x1, p.x + margin);
    y1 = std::max(y1, p.y + margin);
  }
  const auto fit = [](double v, int limit) {
    return static_cast<int>(std::clamp(v, 0.0, static_cast<double>(limit)));
  };
  return {fit(std::floor(x0) - 1, c.width), fit(std::floor(y0) - 2, c.height),
          fit(std::ceil(x1) + 2, c.width), fit(std::ceil(y1) + 2, c.height)};
}

// 0xAARRGGBB as red, green, blue, each multiplied by the alpha, and alpha.
inline void unpack(uint32_t argb, double* rgba) {
  rgba[3] = argb >> 24 & 255;
  for (int i = 0; i < 3; ++i)
    rgba[i] = (argb >> (16 - i * 8) & 255) * rgba[3] / 255;
}

struct Circle {
  Point middle;
  double radius;
};

// FillPolygon: `inner` in the middle to `outer` at the edges, or, for `round`,
// to a circle around the polygon. FillRegularPolygon knows the polygon's
// `circle`.
template <class C>
void fill(C& c,
          const std::vector<Point>& pts,
          uint32_t inner,
          uint32_t outer,
          bool round,
          bool smooth,
          const Circle* circle = nullptr) {
  if (pts.size() < 3)
    return;
  double from[4], to[4];
  unpack(inner, from);
  unpack(outer, to);
  Point middle = {0, 0}, hub;
  double radius = 0;
  for (const Point& p : pts) {
    middle.x += p.x / pts.size();
    middle.y += p.y / pts.size();
  }
  if (round && circle) {
    middle = circle->middle;
    radius = circle->radius;
  } else if (round) {
    // The circle is laid around the square that the longer side of the
    // polygon's box makes from its top left corner.
    double x0 = pts[0].x, y0 = pts[0].y, x1 = x0, y1 = y0;
    for (const Point& p : pts) {
      x0 = std::min(x0, p.x);
      y0 = std::min(y0, p.y);
      x1 = std::max(x1, p.x);
      y1 = std::max(y1, p.y);
    }
    const double side = std::max(x1 - x0, y1 - y0);
    middle = {x0 + std::floor(side / 2), y0 + std::floor(side / 2)};
    radius = std::floor(side * 3 / 4);
  }
  // The brush's middle is the mean of its outline's points: of the 13 of a
  // circle, the first and the last are both the rightmost.
  hub = round ? Point{middle.x + radius / 13, middle.y} : middle;
  // How far from the middle (0) to the edge (1) a point is.
  const auto distance = [&](double x, double y) {
    const double vx = x - hub.x, vy = y - hub.y;
    if (round) {
      const double ox = hub.x - middle.x, oy = hub.y - middle.y;
      const double a = vx * vx + vy * vy, b = ox * vx + oy * vy,
                   k = ox * ox + oy * oy - radius * radius;
      const double root = -b + std::sqrt(std::max(b * b - a * k, 0.0));
      return root <= 0 ? 1.0 : std::min(a / root, 1.0);
    }
    for (size_t i = pts.size(); i-- > 0;) {
      const Point a = pts[i], b = pts[(i + 1) % pts.size()];
      const double area = cross(hub, a, b);
      if (area == 0)
        continue;
      const double u = cross(hub, {x, y}, b) / area,
                   v = cross(hub, a, {x, y}) / area;
      if (u >= -1e-9 && v >= -1e-9 && u + v < 1 - 1e-9)
        return u + v;
    }
    return 1.0;
  };
  const Box box = bounds(c, pts, 0);
  for (int y = box.top; y < box.bottom; ++y) {
    for (int x = box.left; x < box.right; ++x) {
      const int cover = coverage(smooth, x, y, [&](double px, double py) {
        return inside(pts, px, py);
      });
      if (cover == 0)
        continue;
      const double t = distance(x, y + 1);
      double s[4];
      for (int i = 0; i < 4; ++i)
        s[i] = from[i] + (to[i] - from[i]) * t;
      paint(c, x, y, s, cover);
    }
  }
}

// A line one pixel wide, both ends included, into `mask` (width * height).
template <class C>
void thin_line(const C& c, Point a, Point b, std::vector<uint8_t>& mask) {
  // Cut to the canvas first: the ends may be far outside.
  const double dx = b.x - a.x, dy = b.y - a.y;
  const bool flat = std::abs(dx) >= std::abs(dy);
  const double along = flat ? dx : dy;
  const double step = along == 0 ? 0 : (flat ? dy : dx) / std::abs(along);
  const double sign = along < 0 ? -1 : 1;
  const int limit = flat ? c.width : c.height;
  const double start = flat ? a.x : a.y - 1;
  double i = 0, last = std::abs(along);
  if (sign > 0) {
    i = std::max(i, -start);
    last = std::min(last, limit - 1 - start);
  } else {
    i = std::max(i, start - limit + 1);
    last = std::min(last, start);
  }
  for (; i <= last; ++i) {
    const double x = flat ? a.x + sign * i : std::floor(a.x + step * i + 0.5);
    const double y =
        (flat ? std::ceil(a.y + step * i - 0.5) : a.y + sign * i) - 1;
    if (x >= 0 && y >= 0 && x < c.width && y < c.height)
      mask[static_cast<size_t>(y) * c.width + static_cast<size_t>(x)] = 1;
  }
}

// DrawPolygon (`pts` closed, mitred corners) and DrawSpoke (`spoke`: from the
// first point to each of the others).
template <class C>
void stroke(C& c,
            const std::vector<Point>& pts,
            uint32_t argb,
            int width,
            bool spoke,
            bool smooth) {
  if (pts.size() < (spoke ? 2 : 3))
    return;
  double color[4];
  unpack(argb, color);
  // GDI+ draws a pen thinner than a pixel one pixel wide.
  width = std::max(width, 1);
  const size_t lines = spoke ? pts.size() - 1 : pts.size();
  const auto from = [&](size_t i) { return spoke ? pts[0] : pts[i]; };
  const auto to = [&](size_t i) {
    return pts[spoke ? i + 1 : (i + 1) % lines];
  };
  std::vector<uint8_t> mask;
  std::vector<std::vector<Point>> parts;
  if (width == 1 && !smooth) {
    mask.assign(static_cast<size_t>(c.width) * c.height, 0);
    for (size_t i = 0; i < lines; ++i)
      thin_line(c, from(i), to(i), mask);
  } else {
    const double half = width / 2.0;
    const auto side = [&](Point a, Point b) {
      const double length = ::hypot(b.x - a.x, b.y - a.y);
      return length == 0 ? Point{0, 0}
                         : Point{(a.y - b.y) / length * half,
                                 (b.x - a.x) / length * half};
    };
    for (size_t i = 0; i < lines; ++i) {
      const Point a = from(i), b = to(i), n = side(a, b);
      parts.push_back({{a.x + n.x, a.y + n.y},
                       {b.x + n.x, b.y + n.y},
                       {b.x - n.x, b.y - n.y},
                       {a.x - n.x, a.y - n.y}});
      if (spoke)
        continue;
      // The corner at b, on the outside of the turn.
      Point m = side(b, to((i + 1) % lines)), k = n;
      if (cross({0, 0}, n, m) > 0) {
        m = {-m.x, -m.y};
        k = {-n.x, -n.y};
      }
      const double sx = m.x + k.x, sy = m.y + k.y,
                   scale = 2 * half * half / (sx * sx + sy * sy);
      std::vector<Point> corner = {b, {b.x + k.x, b.y + k.y}};
      // A corner sharper than GDI+'s miter limit of 10 is cut off.
      if (::hypot(sx, sy) * scale <= half * 10)
        corner.push_back({b.x + sx * scale, b.y + sy * scale});
      corner.push_back({b.x + m.x, b.y + m.y});
      parts.push_back(std::move(corner));
    }
  }
  const Box box = bounds(c, pts, width == 1 ? 10 : width * 5.0);
  for (int y = box.top; y < box.bottom; ++y) {
    for (int x = box.left; x < box.right; ++x) {
      const int cover =
          !mask.empty()
              ? mask[static_cast<size_t>(y) * c.width + x] * 255
              : coverage(smooth, x, y, [&](double px, double py) {
                  return std::any_of(parts.begin(), parts.end(),
                                     [&](const std::vector<Point>& part) {
                                       return inside(part, px, py, true);
                                     });
                });
      if (cover == 0)
        continue;
      paint(c, x, y, color, cover);
    }
  }
}

}  // namespace trgssx
