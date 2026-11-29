// GFX_DIFF: plays one seeded, random edit script against the GFX_BACKEND seam
// (mruby-rgss/src/gfx.hxx) and prints an FNV-1a hash of the screen after every
// frame ("FH <frame> <hash>") and of every Graphics.snap_to_bitmap capture
// ("SH <frame> <hash>"). Built once per backend from the same source, so two
// runs with the same arguments draw the same pictures exactly when their lines
// are equal (scripts/gfx/gfx_diff_compare.rb). The script calls the seam the
// way lib.cxx does: views and zoom only on unsized sprites, a pivot set with
// every rotation, the overlay canvas where a backend cannot tint a viewport
// itself, refilled as vp_refresh_overlay refills it.
//
//   gfx_diff MODE WIDTH HEIGHT SEED FRAMES FEATURES
//
// MODE is "direct" (a screen-sized buffer, as the SDL window draws) or
// "partial:ROWS" (a strip of ROWS rows, as the Wio panel draws). FEATURES is
// "basic", "full", or a list of zoom, rot, blend and snap. GFX_DIFF_TRACE=1
// prints the edits; GFX_DIFF_DUMP=FRAME with GFX_DIFF_OUT=FILE saves that
// frame's RGB565 screen (and FILE.snap, its ARGB8888 snapshot).

#include "gfx.hxx"

#ifdef RGSS_GFX_OWN
#include "rgss_gfx_own.hxx"
#else
#include <lvgl.h>
extern "C" void rgss_set_display(mrb_state* M, lv_display_t* display);
#endif

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

using rgss::kPixelARGB8888;
using rgss::kPixelRGB888;
using rgss::PixelFormat;
namespace gfx = rgss::gfx;

namespace {

uint32_t g_now = 0;
bool g_trace = std::getenv("GFX_DIFF_TRACE") != nullptr;
gfx::Display* g_display = nullptr;
int32_t g_w = 0, g_h = 0;
std::vector<uint16_t> g_fb;

uint32_t tick() {
  return g_now;
}
void delay(uint32_t ms) {
  g_now += ms;
}

uint64_t fnv(const void* p, size_t n, uint64_t h = 1469598103934665603ull) {
  const auto* b = static_cast<const uint8_t*>(p);
  for (size_t i = 0; i < n; ++i)
    h = (h ^ b[i]) * 1099511628211ull;
  return h;
}

struct Rng {
  uint64_t s;
  uint32_t next() {
    s ^= s << 13;
    s ^= s >> 7;
    s ^= s << 17;
    return static_cast<uint32_t>(s >> 11);
  }
  int32_t range(int32_t lo, int32_t hi) {  // [lo, hi]
    return lo +
           static_cast<int32_t>(next() % static_cast<uint32_t>(hi - lo + 1));
  }
  bool chance(int pct) { return range(0, 99) < pct; }
};

// A sprite picture the engine expands while the backend draws it.
struct TestView : gfx::View {
  uint32_t seed = 0;
  PixelFormat format = kPixelARGB8888;
};

enum class Kind { kSprite, kViewport };

struct Rec {
  Kind kind = Kind::kSprite;
  gfx::Node* node = nullptr;  // null once the backend released it
  gfx::Node* overlay = nullptr;
  std::vector<uint8_t> px;
  std::vector<uint8_t> overlay_px;
  int32_t w = 0, h = 0;
  PixelFormat format = kPixelARGB8888;
  bool showing_view = false;
  bool transformed = false;
  // Sized like a window's canvas, which the engine never zooms or rotates.
  bool sized = false;
  int32_t ox = 0, oy = 0;
  uint8_t color[4] = {0, 0, 0, 0};  // a viewport's B, G, R, A
  uint8_t key[4] = {0, 0, 0, 0};    // the overlay's colour, when shown
  int32_t key_w = -1, key_h = -1;
  int32_t overlay_w = 0, overlay_h = 0;  // the overlay bitmap's size
};

std::vector<std::unique_ptr<Rec>> g_recs;

uint8_t view_byte(uint32_t seed, int32_t x, int32_t y, int c) {
  uint32_t v = seed * 2654435761u ^ static_cast<uint32_t>(x) * 40503u ^
               static_cast<uint32_t>(y) * 9973u ^
               static_cast<uint32_t>(c) * 131u;
  v ^= v >> 15;
  v *= 2246822519u;
  v ^= v >> 13;
  return static_cast<uint8_t>(v);
}

// Pictures with runs of clear, opaque and half-clear pixels, as RGSS bitmaps
// have, so every blend branch is reached.
void fill_pixels(Rng& r,
                 std::vector<uint8_t>& px,
                 int32_t w,
                 int32_t h,
                 PixelFormat f) {
  const unsigned bpp = rgss::pixel_size(f);
  px.assign(static_cast<size_t>(w) * h * bpp, 0);
  const int style = r.range(0, 3);
  const uint32_t seed = r.next();
  for (int32_t y = 0; y < h; ++y)
    for (int32_t x = 0; x < w; ++x) {
      uint8_t* p = &px[(static_cast<size_t>(y) * w + x) * bpp];
      for (unsigned c = 0; c < 3; ++c)
        p[c] = view_byte(seed, x / (style + 1), y / (style + 1), c);
      if (bpp == 4) {
        const uint8_t a = view_byte(seed, x / 4, y / 3, 7);
        p[3] = style == 0   ? 255
               : style == 1 ? (a < 80    ? 0
                               : a < 160 ? 255
                                         : a)
               : style == 2 ? (a & 1 ? 255 : 0)
                            : a;
      }
    }
}

int32_t pick(Rng& r, Kind k) {
  std::vector<int32_t> live;
  for (size_t i = 0; i < g_recs.size(); ++i)
    if (g_recs[i]->node && g_recs[i]->kind == k)
      live.push_back(static_cast<int32_t>(i));
  if (live.empty())
    return -1;
  return live[r.range(0, static_cast<int32_t>(live.size()) - 1)];
}

int32_t pick_any(Rng& r) {
  return pick(r, r.chance(75) ? Kind::kSprite : Kind::kViewport);
}

gfx::Node* pick_parent(Rng& r) {
  const int32_t v = r.chance(60) ? pick(r, Kind::kViewport) : -1;
  if (v < 0)
    return gfx::root(g_display);
  return gfx::viewport_content(g_recs[v]->node);
}

void show_pixels(Rec& s) {
  gfx::sprite_set_pixels(s.node, s.px.data(), s.w, s.h, s.format);
  s.showing_view = false;
}

// An effect that ends a sprite's view rebinds it to its pixels, as
// spr_retransform does.
void retransform(Rec& s, bool was) {
  const bool now = gfx::sprite_transformed(s.node);
  s.transformed = now;
  if (was != now && s.showing_view && !s.px.empty())
    show_pixels(s);
}

void new_sprite(Rng& r) {
  auto s = std::make_unique<Rec>();
  s->node = gfx::sprite_new(pick_parent(r));
  gfx::node_bind(s->node, s.get());
  s->w = r.range(1, r.chance(20) ? g_w : 96);
  s->h = r.range(1, r.chance(20) ? g_h : 96);
  s->format = r.chance(35) ? kPixelRGB888 : kPixelARGB8888;
  fill_pixels(r, s->px, s->w, s->h, s->format);
  show_pixels(*s);
  gfx::node_set_pos(s->node, r.range(-60, g_w), r.range(-60, g_h));
  if (g_trace)
    std::fprintf(stderr, "  new sprite #%zu %dx%d fmt %d\n", g_recs.size(),
                 s->w, s->h, s->format);
  g_recs.push_back(std::move(s));
}

void new_viewport(Rng& r) {
  auto v = std::make_unique<Rec>();
  v->kind = Kind::kViewport;
  v->node = gfx::viewport_new(gfx::root(g_display));
  gfx::node_bind(v->node, v.get());
  v->w = r.range(1, g_w);
  v->h = r.range(1, g_h);
  gfx::node_set_size(v->node, v->w, v->h);
  gfx::node_set_size(gfx::viewport_content(v->node), v->w, v->h);
  gfx::node_set_pos(v->node, r.range(-40, g_w - 20), r.range(-40, g_h - 20));
  g_recs.push_back(std::move(v));
}

// vp_refresh_overlay, which Viewport#update runs every frame.
void refresh_viewport_color(Rec& v) {
  const uint8_t b = v.color[0], g = v.color[1], rd = v.color[2], a = v.color[3];
  if (gfx::viewport_set_color(v.node, b, g, rd, a))
    return;
  // vp_refresh_overlay's path: an ARGB8888 canvas of the colour, raised.
  gfx::Node* ov = gfx::viewport_overlay(v.node, a > 0);
  if (!ov)
    return;
  if (a == 0) {
    gfx::node_set_hidden(ov, true);
    v.key_w = -1;
    return;
  }
  const int32_t w = std::max(v.w, 1), h = std::max(v.h, 1);
  if (std::memcmp(v.key, v.color, 4) == 0 && v.key_w == w && v.key_h == h) {
    gfx::node_set_hidden(ov, false);
    return;
  }
  if (v.overlay != ov || v.overlay_w != w || v.overlay_h != h) {
    v.overlay_px.assign(static_cast<size_t>(w) * h * 4, 0);
    v.overlay_w = w;
    v.overlay_h = h;
    gfx::sprite_set_pixels(ov, v.overlay_px.data(), w, h, kPixelARGB8888);
    gfx::node_set_size(ov, w, h);
    v.overlay = ov;
  }
  for (size_t i = 0; i < v.overlay_px.size(); i += 4) {
    v.overlay_px[i] = b;
    v.overlay_px[i + 1] = g;
    v.overlay_px[i + 2] = rd;
    v.overlay_px[i + 3] = a;
  }
  gfx::node_set_hidden(ov, false);
  gfx::node_raise(ov);
  gfx::node_invalidate(ov);
  std::memcpy(v.key, v.color, 4);
  v.key_w = w;
  v.key_h = h;
}

void set_viewport_color(Rng& r, Rec& v) {
  v.color[0] = static_cast<uint8_t>(r.next());
  v.color[1] = static_cast<uint8_t>(r.next());
  v.color[2] = static_cast<uint8_t>(r.next());
  v.color[3] = r.chance(30) ? 0 : static_cast<uint8_t>(r.range(0, 255));
  refresh_viewport_color(v);
}

struct Features {
  bool zoom = false, rot = false, blend = false, snap = false;
};
Features g_feat;

void step(Rng& r) {
  const int op = r.range(0, 99);
  if (g_trace)
    std::fprintf(stderr, "op %d\n", op);
  if (op < 10) {
    new_sprite(r);
    return;
  }
  if (op < 13) {
    new_viewport(r);
    return;
  }
  const int32_t i = pick_any(r);
  if (i < 0) {
    new_sprite(r);
    return;
  }
  Rec& n = *g_recs[i];
  const bool sprite = n.kind == Kind::kSprite;
  if (g_trace)
    std::fprintf(stderr, "  on #%d %s\n", i, sprite ? "sprite" : "viewport");
  if (op < 30) {
    gfx::node_set_pos(
        n.node,
        n.kind == Kind::kSprite ? r.range(-60, g_w) : r.range(-40, g_w - 20),
        r.range(-60, g_h));
  } else if (op < 36) {
    if (r.chance(50))
      gfx::node_set_x(n.node, r.range(-60, g_w));
    else
      gfx::node_set_y(n.node, r.range(-60, g_h));
  } else if (op < 40) {
    gfx::node_set_hidden(n.node, r.chance(40));
  } else if (op < 44) {
    gfx::node_raise(n.node);
  } else if (op < 52 && sprite) {
    static const uint8_t kOpa[] = {0,   1,   2,   3,   64,  128,
                                   200, 252, 253, 254, 255, 255};
    gfx::sprite_set_opacity(n.node, kOpa[r.range(0, 11)]);
  } else if (op < 57 && sprite) {
    n.w = r.range(1, 120);
    n.h = r.range(1, 120);
    n.format = r.chance(35) ? kPixelRGB888 : kPixelARGB8888;
    fill_pixels(r, n.px, n.w, n.h, n.format);
    show_pixels(n);
  } else if (op < 62 && sprite && !n.px.empty()) {
    const int32_t y = r.range(0, n.h - 1);
    const unsigned bpp = rgss::pixel_size(n.format);
    for (int32_t x = 0; x < n.w; ++x)
      for (unsigned c = 0; c < bpp; ++c)
        n.px[(static_cast<size_t>(y) * n.w + x) * bpp + c] =
            static_cast<uint8_t>(r.next());
    if (!n.showing_view)
      gfx::node_invalidate(n.node);
  } else if (op < 64 && sprite) {
    gfx::sprite_clear(n.node);
    n.showing_view = false;
  } else if (op < 70 && sprite && !n.transformed && gfx::views_ready()) {
    auto* v = static_cast<TestView*>(gfx::sprite_view(n.node));
    if (!v) {
      v = new TestView();
      gfx::sprite_attach_view(n.node, v);
    }
    v->seed = r.next();
    v->format = r.chance(35) ? kPixelRGB888 : kPixelARGB8888;
    gfx::sprite_show_view(n.node, v, v->format, r.range(1, 110),
                          r.range(1, 110));
    n.showing_view = true;
  } else if (op < 75 && sprite && !n.sized && g_feat.zoom) {
    const bool was = gfx::sprite_transformed(n.node);
    static const double kZoom[] = {1.0, 0.5, 2.0, 1.5, 0.75, 3.0, 0.1, 1.25};
    const double z = kZoom[r.range(0, 7)];
    const auto scale = static_cast<uint32_t>(z * gfx::kScaleOne + 0.5);
    if (r.chance(50))
      gfx::sprite_set_scale_x(n.node, scale);
    else
      gfx::sprite_set_scale_y(n.node, scale);
    retransform(n, was);
  } else if (op < 79 && sprite && !n.sized && g_feat.rot) {
    const bool was = gfx::sprite_transformed(n.node);
    n.ox = r.range(0, 40);
    n.oy = r.range(0, 40);
    gfx::sprite_set_pivot(n.node, n.ox, n.oy);
    gfx::sprite_set_rotation(n.node, r.chance(25) ? 0 : r.range(0, 3599));
    retransform(n, was);
  } else if (op < 83 && sprite && g_feat.blend) {
    const int b = r.range(0, 2);
    gfx::sprite_set_blend(n.node, b == 0   ? gfx::Blend::kNormal
                                  : b == 1 ? gfx::Blend::kAdd
                                           : gfx::Blend::kSubtract);
  } else if (op < 87 && !sprite) {
    set_viewport_color(r, n);
  } else if (op < 90 && !sprite) {
    n.w = r.range(1, g_w);
    n.h = r.range(1, g_h);
    gfx::node_set_size(n.node, n.w, n.h);
    gfx::node_set_size(gfx::viewport_content(n.node), n.w, n.h);
    if (n.color[3])
      refresh_viewport_color(n);
  } else if (op < 92 && !sprite) {
    // Viewport#ox/#oy scroll the content layer.
    gfx::node_set_pos(gfx::viewport_content(n.node), -r.range(0, 50),
                      -r.range(0, 50));
  } else if (op < 95) {
    gfx::node_delete(n.node);
  } else if (op < 97 && sprite) {
    gfx::node_reparent(n.node, pick_parent(r));
  } else if (op < 99 && sprite && !n.transformed) {
    gfx::node_set_size(n.node, r.range(1, 120), r.range(0, 120));
    n.sized = true;
  }
}

#ifndef RGSS_GFX_OWN
bool g_partial = false;
void flush_cb(lv_display_t* disp, const lv_area_t* a, uint8_t* px) {
  if (g_partial) {
    const int32_t w = lv_area_get_width(a);
    for (int32_t y = a->y1; y <= a->y2; ++y)
      std::memcpy(&g_fb[static_cast<size_t>(y) * g_w + a->x1],
                  px + static_cast<size_t>(y - a->y1) * w * 2,
                  static_cast<size_t>(w) * 2);
  }
  lv_display_flush_ready(disp);
}
#else
void own_flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  for (int32_t r = 0; r < h; ++r)
    std::memcpy(&g_fb[static_cast<size_t>(y + r) * g_w + x],
                px + static_cast<size_t>(r) * w, static_cast<size_t>(w) * 2);
}
std::vector<uint16_t> g_strip;
#endif

}  // namespace

// ---- Engine side of the seam ------------------------------------------------

namespace rgss {
namespace gfx {

void node_released(void* owner) {
  Rec* r = static_cast<Rec*>(owner);
  r->node = nullptr;
  r->overlay = nullptr;
}
DrawHold::DrawHold() {}
DrawHold::~DrawHold() {}
int32_t view_chunk_rows(const View&, int32_t, unsigned) {
  return 5;
}
void view_fill(const View& view,
               int32_t x1,
               int32_t x2,
               int32_t y,
               int32_t rows,
               uint8_t* out,
               uint32_t stride,
               unsigned bpp) {
  const auto& v = static_cast<const TestView&>(view);
  for (int32_t r = 0; r < rows; ++r)
    for (int32_t x = x1; x <= x2; ++x) {
      uint8_t* p = out + r * stride + (x - x1) * bpp;
      for (unsigned c = 0; c < bpp; ++c)
        p[c] = view_byte(v.seed, x, y + r, static_cast<int>(c));
      if (bpp == 4 && (x + y + r) % 7 == 0)
        p[3] = 0;
    }
}
void view_destroy(View* v) {
  delete static_cast<TestView*>(v);
}
void display_attached(mrb_state*, Display* d) {
  g_display = d;
}

}  // namespace gfx
}  // namespace rgss

int main(int argc, char** argv) {
  if (argc != 7) {
    std::fprintf(stderr,
                 "usage: gfx_diff direct|partial:ROWS WIDTH HEIGHT SEED "
                 "FRAMES basic|full|zoom,rot,blend,snap\n");
    return 2;
  }
  const std::string mode = argv[1];
  g_w = std::atoi(argv[2]);
  g_h = std::atoi(argv[3]);
  Rng rng{std::strtoull(argv[4], nullptr, 10) * 0x9E3779B97F4A7C15ull | 1};
  const int frames = std::atoi(argv[5]);
  const std::string feats = argv[6];
  const bool full = feats == "full";
  g_feat.zoom = full || feats.find("zoom") != std::string::npos;
  g_feat.rot = full || feats.find("rot") != std::string::npos;
  g_feat.blend = full || feats.find("blend") != std::string::npos;
  g_feat.snap = full || feats.find("snap") != std::string::npos;
  const bool partial = mode.rfind("partial:", 0) == 0;
  const int32_t rows = partial ? std::atoi(mode.c_str() + 8) : g_h;
  g_fb.assign(static_cast<size_t>(g_w) * g_h, 0);

#ifdef RGSS_GFX_OWN
  g_strip.assign(static_cast<size_t>(g_w) * rows, 0);
  RgssOwnConfig cfg{};
  cfg.width = g_w;
  cfg.height = g_h;
  cfg.strip = g_strip.data();
  cfg.strip_px = g_strip.size();
  cfg.flush = own_flush;
  cfg.tick_ms = tick;
  cfg.delay_ms = delay;
  cfg.refresh_period_ms = 0;
  rgss_set_display(nullptr, rgss_own_display_create(&cfg));
#else
  lv_init();
  lv_tick_set_cb(tick);
  lv_delay_set_cb(delay);
  lv_display_t* disp = lv_display_create(g_w, g_h);
  lv_display_set_color_format(disp, LV_COLOR_FORMAT_RGB565);
  g_partial = partial;
  static std::vector<uint16_t> strip;
  if (partial) {
    strip.assign(static_cast<size_t>(g_w) * rows, 0);
    lv_display_set_buffers(disp, strip.data(), nullptr, strip.size() * 2,
                           LV_DISPLAY_RENDER_MODE_PARTIAL);
  } else {
    lv_display_set_buffers(disp, g_fb.data(), nullptr, g_fb.size() * 2,
                           LV_DISPLAY_RENDER_MODE_DIRECT);
  }
  lv_display_set_flush_cb(disp, flush_cb);
  rgss_set_display(nullptr, disp);
#endif
  if (!g_display) {
    std::fprintf(stderr, "gfx_diff: no display\n");
    return 1;
  }

  for (int f = 0; f < frames; ++f) {
    const int n = rng.range(0, 8);
    for (int i = 0; i < n; ++i)
      step(rng);
    g_now += 50;
    gfx::frame_draw();
    if (const char* d = std::getenv("GFX_DIFF_DUMP"))
      if (std::atoi(d) == f)
        if (FILE* o = std::fopen(std::getenv("GFX_DIFF_OUT"), "wb")) {
          std::fwrite(g_fb.data(), 2, g_fb.size(), o);
          std::fclose(o);
        }
    std::printf(
        "FH %d %016llx\n", f,
        static_cast<unsigned long long>(fnv(g_fb.data(), g_fb.size() * 2)));
    if (g_feat.snap && f % 7 == 3 && gfx::can_snapshot()) {
      gfx::Snapshot snap;
      if (gfx::snapshot_take(g_display, snap) == gfx::SnapResult::kOk) {
        uint64_t h = 1469598103934665603ull;
        for (int32_t y = 0; y < snap.h; ++y)
          h = fnv(snap.data + static_cast<size_t>(y) * snap.stride,
                  static_cast<size_t>(snap.w) * 4, h);
        if (const char* d = std::getenv("GFX_DIFF_DUMP"))
          if (std::atoi(d) == f)
            if (FILE* o = std::fopen(
                    (std::string(std::getenv("GFX_DIFF_OUT")) + ".snap")
                        .c_str(),
                    "wb")) {
              for (int32_t y = 0; y < snap.h; ++y)
                std::fwrite(snap.data + static_cast<size_t>(y) * snap.stride, 4,
                            snap.w, o);
              std::fclose(o);
            }
        std::printf("SH %d %dx%d %016llx\n", f, snap.w, snap.h,
                    static_cast<unsigned long long>(h));
        gfx::snapshot_release(snap);
      }
    }
  }
  return 0;
}
