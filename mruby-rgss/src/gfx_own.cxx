// GFX_BACKEND (gfx.hxx): a display list of root,
// viewport and sprite nodes, drawn into the port's RGB565 strip a dirty
// rectangle at a time and pushed with the port's flush (rgss_gfx_own.hxx).
//
// LVGL_PIXELS (gfx_own_px.hxx): every pixel is the one LVGL 9.5's software
// renderer wrote for the same list, which every port drew through before this
// compositor replaced it -- its blends, its
// opacity path (lv_obj_refr, lv_obj_init_draw_image_dsc), its clipping
// (lv_obj_redraw: a node clips its children to its own area, the content
// layer's OVERFLOW_VISIBLE included, since it has no extra draw size) and its
// geometry for zoomed and rotated sprites (lv_image's pivot, extra draw size
// and centring, the transform's row chunks) and for add/subtract sprites
// (lv_obj_refr's simple layer).
//
// LVGL_DIRTY: a transformed sprite is sampled from the corners of the piece of
// it each draw covers, so its pixels depend on how the frame's dirty areas cut
// it. The areas are therefore LVGL's own: each edit invalidates what the LVGL
// widget call behind it invalidated (lv_obj_invalidate and friends), sizes and
// positions settle in lv_obj_update_layout's order and at its moments, and the
// list is kept and joined as lv_inv_area and lv_refr_join_area keep it.
// gfx_diff (mruby-rgss/gfx_diff) holds this to the frames LVGL drew
// (gfx_diff.golden).
//
// Nothing is allocated while drawing: the strip is the port's, view rows and
// transformed rows go through scratch the display owns, and the dirty list is
// fixed (a full screen when it runs out).

#include "gfx.hxx"
#include "gfx_own_px.hxx"
#include "rgss_gfx_own.hxx"

#include <algorithm>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>

namespace rgss {
namespace gfx {

namespace {

using px::C32;
using px::kOpaMax;
using px::kOpaMin;

// lv_area_t: inclusive corners.
struct Area {
  int32_t x1 = 0, y1 = 0, x2 = -1, y2 = -1;
  bool empty() const { return x2 < x1 || y2 < y1; }
  int32_t w() const { return x2 - x1 + 1; }
  int32_t h() const { return y2 - y1 + 1; }
  int32_t size() const { return w() * h(); }
};

// An area on the screen, as the lists and a node's last draw keep it.
struct Area16 {
  int16_t x1 = 0, y1 = 0, x2 = -1, y2 = -1;
  Area16() = default;
  Area16(const Area& a)  // NOLINT: one is the other, narrowed to the screen.
      : x1(static_cast<int16_t>(a.x1)),
        y1(static_cast<int16_t>(a.y1)),
        x2(static_cast<int16_t>(a.x2)),
        y2(static_cast<int16_t>(a.y2)) {}
  operator Area() const { return Area{x1, y1, x2, y2}; }
};

// lv_area_intersect: false (and `r` unusable) when they do not meet.
bool intersect(Area& r, const Area& a, const Area& b) {
  r.x1 = std::max(a.x1, b.x1);
  r.y1 = std::max(a.y1, b.y1);
  r.x2 = std::min(a.x2, b.x2);
  r.y2 = std::min(a.y2, b.y2);
  return !r.empty();
}

Area grow(Area a, int32_t s) {
  a.x1 -= s;
  a.y1 -= s;
  a.x2 += s;
  a.y2 += s;
  return a;
}

// lv_area_is_on: the two share a pixel.
bool overlaps(const Area& a, const Area& b) {
  return a.x1 <= b.x2 && a.x2 >= b.x1 && a.y1 <= b.y2 && a.y2 >= b.y1;
}

// lv_area_is_in with no radius.
bool inside(const Area& in, const Area& holder) {
  return in.x1 >= holder.x1 && in.y1 >= holder.y1 && in.x2 <= holder.x2 &&
         in.y2 <= holder.y2;
}

Area join(const Area& a, const Area& b) {
  Area r;
  r.x1 = std::min(a.x1, b.x1);
  r.y1 = std::min(a.y1, b.y1);
  r.x2 = std::max(a.x2, b.x2);
  r.y2 = std::max(a.y2, b.y2);
  return r;
}

// kRoot is gfx_lvgl.cxx's game root under the screen; kOverlay is the canvas
// lib.cxx's vp_refresh_overlay hangs over a viewport's content there.
enum class Kind : uint8_t { kRoot, kFrame, kContent, kSprite, kOverlay };
enum class Src : uint8_t { kNone, kPixels, kView, kColor };

// lv_image's default pivot, LV_PCT(50) of the picture.
constexpr int16_t kPivotCentre = INT16_MIN;
// LV_DPI_DEF: the size lv_obj_create gives a container until it is set.
constexpr int32_t kDefaultSize = 130;

}  // namespace

struct Node {
  Node* parent = nullptr;
  Node* first = nullptr;
  Node* last = nullptr;
  Node* prev = nullptr;
  Node* next = nullptr;
  void* owner = nullptr;
  View* view = nullptr;  // owned
  const uint8_t* px = nullptr;
  // lv_obj's coords: absolute, settled by the layout.
  Area coords;
  // The local style x / y / width / height, and whether each was ever set (a
  // first set refreshes even when it sets the default).
  int32_t x = 0, y = 0, w = 0, h = 0;
  int16_t iw = 0, ih = 0;  // the picture's size
  int16_t ext = 0;         // the extra draw size, as last refreshed
  int16_t pivot_x = kPivotCentre, pivot_y = kPivotCentre;
  uint16_t scale_x = kScaleOne, scale_y = kScaleOne;
  int16_t rotation = 0;
  Kind kind = Kind::kSprite;
  Src src = Src::kNone;
  PixelFormat format = kPixelARGB8888;
  uint8_t opa = 255;
  Blend blend = Blend::kNormal;
  uint8_t share = 0;                // kShare's
  uint8_t color[4] = {0, 0, 0, 0};  // an overlay's B, G, R, A
  bool has_x : 1, has_y : 1, has_w : 1, has_h : 1;
  bool hidden : 1;
  bool nearest : 1;
  bool layout_inv : 1;
  // FAST_LIST: changed since the last draw, and what the node covered then.
  bool touched : 1;
  // PART_ROWS: rows [part_y1, part_y2] of the picture changed, nothing else.
  bool part : 1;
  int16_t part_y1 = 0, part_y2 = 0;
  Area16 drawn;
  Node()
      : has_x(false),
        has_y(false),
        has_w(false),
        has_h(false),
        hidden(false),
        nearest(false),
        layout_inv(true),
        touched(true),
        part(false) {}
};

struct Display {
  RgssOwnConfig cfg;
  Node root;
  bool root_made = false;
  uint32_t last_draw = 0;
  bool layout_inv = false;
  // DIRTY_LIST: lv_inv_area's list, joined at the draw (LV_INV_BUF_SIZE).
  static constexpr int kDirtyMax = 32;
  Area16 dirty[kDirtyMax];
  bool joined[kDirtyMax] = {};
  int ndirty = 0;
  // FAST_LIST: what changed, node by node -- its old and new area, joined as it
  // comes. A frame no transformed or add/subtract sprite shows draws these
  // instead, since its pixels do not depend on how the areas cut it, and LVGL
  // redraws whole parents where these redraw one node.
  Area16 fast[kDirtyMax];
  int nfast = 0;
  bool inv_enabled = true;
  // XFORM_SCRATCH: a transformed sprite's rows, as many as LVGL's
  // transform_and_recolor buffer (MAX_BUF_SIZE: four RGB565 screen rows)
  // holds; made with the first zoom or rotation.
  C32* xform = nullptr;
  size_t xform_px = 0;
  // VIEW_SCRATCH: a view's rows are expanded here, a chunk at a time; a
  // screen row of ARGB8888 is the most one call needs.
  uint8_t* view_rows = nullptr;
  size_t view_bytes = 0;
  // LAYER_ROW: an add/subtract sprite's layer pixels, a screen row of them;
  // made with the first such sprite.
  C32* layer_row = nullptr;
};

namespace {

Display* g_disp = nullptr;

Area screen_rect(const Display& d) {
  return Area{0, 0, d.cfg.width - 1, d.cfg.height - 1};
}

// lv_inv_area.
void inv_area(const Area& a) {
  Display* d = g_disp;
  if (!d || !d->inv_enabled)
    return;
  const Area scr = screen_rect(*d);
  Area r;
  if (!intersect(r, a, scr))
    return;
  for (int i = 0; i < d->ndirty; ++i)
    if (inside(r, d->dirty[i]))
      return;
  if (d->ndirty >= Display::kDirtyMax) {
    d->ndirty = 0;
    r = scr;
  }
  d->dirty[d->ndirty++] = r;
}

void add_fast(const Area& a) {
  Display* d = g_disp;
  if (!d)
    return;
  Area r;
  if (!intersect(r, a, screen_rect(*d)))
    return;
  for (bool merged = true; merged;) {
    merged = false;
    for (int i = 0; i < d->nfast; ++i) {
      const Area f = d->fast[i];
      const Area u = join(r, f);
      if (overlaps(r, f) && u.size() < r.size() + f.size()) {
        r = u;
        d->fast[i] = d->fast[--d->nfast];
        merged = true;
        break;
      }
    }
  }
  if (d->nfast == Display::kDirtyMax) {
    d->fast[0] = screen_rect(*d);
    d->nfast = 1;
    return;
  }
  d->fast[d->nfast++] = r;
}

// lv_obj_invalidate_area: `a`, cut to the node, its extra draw size and its
// ancestors, unless one of them is hidden.
void inv_obj_area(const Node* n, Area a) {
  if (n->hidden)
    return;
  if (!intersect(a, a, grow(n->coords, n->ext)))
    return;
  for (const Node* p = n->parent; p; p = p->parent) {
    if (p->hidden)
      return;
    if (!intersect(a, a, grow(p->coords, p->ext)))
      return;
  }
  inv_area(a);
}

// lv_obj_invalidate.
void inv_obj(const Node* n) {
  inv_obj_area(n, grow(n->coords, n->ext));
}

void mark_layout(Node* n) {
  n->layout_inv = true;
  if (g_disp)
    g_disp->layout_inv = true;
}

bool transformed(const Node* n) {
  return n->rotation != 0 || n->scale_x != kScaleOne || n->scale_y != kScaleOne;
}

// lv_image_get_pivot: the pivot from the picture's origin.
px::Xform xform_of(const Node* n) {
  px::Xform t;
  t.rotation = n->rotation;
  t.scale_x = static_cast<int32_t>(n->scale_x);
  t.scale_y = static_cast<int32_t>(n->scale_y);
  t.pivot_x = n->pivot_x == kPivotCentre ? n->iw * 50 / 100 : n->pivot_x;
  t.pivot_y = n->pivot_y == kPivotCentre ? n->ih * 50 / 100 : n->pivot_y;
  return t;
}

// lv_obj_refresh_ext_draw_size with lv_image's LV_EVENT_REFR_EXT_DRAW_SIZE:
// room for a transformed picture's corners around the node.
void refresh_ext(Node* n) {
  int32_t s = 0;
  if ((n->kind == Kind::kSprite || n->kind == Kind::kOverlay) &&
      transformed(n)) {
    const int32_t w = n->coords.w(), h = n->coords.h();
    int32_t x1, y1, x2, y2;
    px::transformed_area(w, h, xform_of(n), x1, y1, x2, y2);
    s = std::max(s, -x1);
    s = std::max(s, -y1);
    // x2 and y2 are the last pixels drawn. LVGL compares them with the size,
    // and so loses the last column and row of a picture zoomed about its
    // corner; gfx_diff builds with that, as its golden frames are LVGL's.
#ifdef RGSS_GFX_LVGL_EDGE
    s = std::max(s, x2 - w);
    s = std::max(s, y2 - h);
#else
    s = std::max(s, x2 - (w - 1));
    s = std::max(s, y2 - (h - 1));
#endif
  }
  const int32_t old = n->ext;
  n->ext = static_cast<int16_t>(s);
  if (s != old)
    inv_obj(n);
}

bool is_image(const Node* n) {
  return n->kind == Kind::kSprite || n->kind == Kind::kOverlay;
}

// lv_obj_refresh_style for a layout property (x, y, width, height): lv_image
// refreshes its extra draw size on the style change, and the node and its
// parent lay out again.
void refresh_layout_style(Node* n) {
  n->touched = true;
  inv_obj(n);
  // LV_EVENT_STYLE_CHANGED: lv_obj lays its children out again.
  for (Node* c = n->first; c; c = c->next)
    mark_layout(c);
  if (is_image(n))
    refresh_ext(n);
  mark_layout(n);
  if (n->parent)
    mark_layout(n->parent);
  inv_obj(n);
}

// lv_obj_refr_size.
void refr_size(Node* n) {
  if (!n->parent)
    return;
  int32_t w, h;
  if (is_image(n)) {
    w = n->has_w ? n->w : n->iw;
    h = n->has_h ? n->h : n->ih;
  } else {
    w = n->has_w ? n->w : kDefaultSize;
    h = n->has_h ? n->h : kDefaultSize;
  }
  if (n->coords.w() == w && n->coords.h() == h)
    return;
  inv_obj(n);
  n->coords.x2 = n->coords.x1 + w - 1;
  n->coords.y2 = n->coords.y1 + h - 1;
  inv_obj(n);
  refresh_ext(n);
}

void move_by(Node* n, int32_t dx, int32_t dy) {
  n->coords.x1 += dx;
  n->coords.x2 += dx;
  n->coords.y1 += dy;
  n->coords.y2 += dy;
  for (Node* c = n->first; c; c = c->next)
    move_by(c, dx, dy);
}

// lv_obj_refr_pos / lv_obj_move_to.
void refr_pos(Node* n) {
  if (!n->parent)
    return;
  const int32_t dx = n->parent->coords.x1 + n->x - n->coords.x1;
  const int32_t dy = n->parent->coords.y1 + n->y - n->coords.y1;
  if (dx == 0 && dy == 0)
    return;
  inv_obj(n);
  move_by(n, dx, dy);
  inv_obj(n);
}

// layout_update_core: children first, then the node.
void layout_core(Node* n) {
  for (Node* c = n->first; c; c = c->next)
    layout_core(c);
  if (n->layout_inv) {
    n->layout_inv = false;
    refr_size(n);
    refr_pos(n);
  }
}

// lv_obj_update_layout of the screen.
void update_layout() {
  Display* d = g_disp;
  while (d && d->layout_inv) {
    d->layout_inv = false;
    layout_core(&d->root);
  }
}

void warn_once(bool& warned, const char* what) {
  if (warned)
    return;
  warned = true;
  std::fprintf(stderr, "[RGSS] gfx: %s\n", what);
}

void unlink(Node* n) {
  Node* p = n->parent;
  if (!p)
    return;
  (n->prev ? n->prev->next : p->first) = n->next;
  (n->next ? n->next->prev : p->last) = n->prev;
  n->parent = n->prev = n->next = nullptr;
}

void append(Node* p, Node* n) {
  n->parent = p;
  n->prev = p->last;
  n->next = nullptr;
  (p->last ? p->last->next : p->first) = n;
  p->last = n;
}

// lv_obj_class_create_obj: an empty area at the parent's origin, laid out on
// the next update. Nothing is invalidated until then.
Node* new_node(Node* parent, Kind kind) {
  Node* n = new (std::nothrow) Node();
  if (!n) {
    std::fprintf(stderr, "[RGSS] gfx: no memory for a %s node\n",
                 kind == Kind::kSprite ? "sprite" : "viewport");
    std::abort();
  }
  n->kind = kind;
  n->coords = Area{parent->coords.x1, parent->coords.y1, parent->coords.x1 - 1,
                   parent->coords.y1 - 1};
  append(parent, n);
  mark_layout(n);
  mark_layout(parent);
  return n;
}

// obj_delete_core: the subtree goes, children first, without invalidating.
void free_subtree(Node* n) {
  add_fast(n->drawn);
  while (Node* c = n->first) {
    unlink(c);
    free_subtree(c);
  }
  if (n->owner)
    node_released(n->owner);
  if (n->view)
    view_destroy(n->view);
  delete n;
}

// lv_image_set_src: the node redraws, takes the picture's size if it has none
// of its own, and, transformed, makes room for the new picture's corners.
void set_src(Node* n, Src src, int32_t w, int32_t h, PixelFormat f) {
  n->touched = true;
  inv_obj(n);
  n->src = src;
  n->iw = static_cast<int16_t>(w);
  n->ih = static_cast<int16_t>(h);
  n->format = f;
  if (!n->has_w || !n->has_h)
    mark_layout(n);
  if (transformed(n))
    refresh_ext(n);
  inv_obj(n);
}

// The transformed picture's area around the node (lv_image_buf_get_transformed_
// area of the node's size), as lv_image's transform setters invalidate it.
Area transformed_coords(const Node* n, int32_t pad) {
  int32_t x1, y1, x2, y2;
  px::transformed_area(n->coords.w(), n->coords.h(), xform_of(n), x1, y1, x2,
                       y2);
  return Area{n->coords.x1 + x1 - pad, n->coords.y1 + y1 - pad,
              n->coords.x1 + x2 + pad, n->coords.y1 + y2 + pad};
}

// The shape of lv_image_set_rotation / _set_pivot / scale_update: lay out,
// invalidate the old picture, change it, make room for its corners without
// invalidating, invalidate the new one.
template <typename F>
void retransform(Node* n, int32_t pad, F change) {
  n->touched = true;
  update_layout();
  inv_obj_area(n, transformed_coords(n, pad));
  change();
  Display* d = g_disp;
  if (d)
    d->inv_enabled = false;
  refresh_ext(n);
  if (d)
    d->inv_enabled = true;
  inv_obj_area(n, transformed_coords(n, pad));
}

// The transform scratch, made the first time a sprite is zoomed or rotated.
void need_xform_scratch() {
  Display* d = g_disp;
  if (!d || d->xform)
    return;
  const size_t n = static_cast<size_t>(d->cfg.width) * 2;
  d->xform = static_cast<C32*>(std::malloc(n * sizeof(C32)));
  if (!d->xform) {
    std::fprintf(stderr,
                 "[RGSS] gfx: no memory for the transform rows (%u bytes); "
                 "zoomed and rotated sprites are not drawn\n",
                 static_cast<unsigned>(n * sizeof(C32)));
    return;
  }
  d->xform_px = n;
}

// The layer row, made the first time a sprite adds or subtracts.
void need_layer_row() {
  Display* d = g_disp;
  if (!d || d->layer_row)
    return;
  d->layer_row = static_cast<C32*>(
      std::malloc(static_cast<size_t>(d->cfg.width) * sizeof(C32)));
  if (!d->layer_row)
    std::fprintf(stderr,
                 "[RGSS] gfx: no memory for the blend row; add/subtract "
                 "sprites are drawn normally\n");
}

// A frame's colour layer: its last child, after the content layer.
Node* overlay_of(Node* frame) {
  return frame->last && frame->last->kind == Kind::kOverlay ? frame->last
                                                            : nullptr;
}

bool g_warned_i8 = false;
bool g_warned_xform = false;

// ---- Drawing ------------------------------------------------------------

// What a draw writes into: RGB565 strip rows or ARGB8888 snapshot rows.
// With `layer` set, rows go through an add/subtract node's simple layer
// (SIMPLE_LAYER in draw_sprite) on their way.
struct Target {
  Area r;
  uint8_t* px;
  int32_t stride;  // bytes
  bool argb;
  Blend layer = Blend::kNormal;
  uint8_t share = 0;
  C32* layer_row = nullptr;
  uint8_t* at(int32_t x, int32_t y) const {
    return px + (y - r.y1) * stride + (x - r.x1) * (argb ? 4 : 2);
  }
  void put(int32_t x,
           int32_t y,
           const uint8_t* s,
           int32_t n,
           PixelFormat f,
           uint8_t opa,
           Blend mode) const {
    if (argb)
      px::row_to_8888(reinterpret_cast<C32*>(at(x, y)), s, n, f, opa, mode,
                      share);
    else
      px::row_to_565(reinterpret_cast<uint16_t*>(at(x, y)), s, n, f, opa, mode,
                     share);
  }
  void row(int32_t x,
           int32_t y,
           const uint8_t* s,
           int32_t n,
           PixelFormat f,
           uint8_t opa) const {
    if (layer == Blend::kNormal) {
      put(x, y, s, n, f, opa, Blend::kNormal);
      return;
    }
    // The layer's pixels are the picture drawn over transparency; the layer
    // then blends as an ARGB8888 image of full opacity.
    std::memset(layer_row, 0, static_cast<size_t>(n) * sizeof(C32));
    px::row_to_8888(layer_row, s, n, f, opa, Blend::kNormal);
    put(x, y, reinterpret_cast<const uint8_t*>(layer_row), n, kPixelARGB8888,
        255, layer);
  }
};

// The opacity an LVGL image of style opa `o` blends with: lv_obj_refr scales
// the layer's, then lv_obj_init_draw_image_dsc the image's 255 by it.
uint8_t draw_opa(uint8_t o) {
  if (o >= kOpaMax)
    return 255;
  return px::mix2(255, px::mix2(255, o));
}

// The picture's area: lv_image's LV_IMAGE_ALIGN_CENTER inside the node.
Area image_area(const Node* n) {
  const int32_t x = n->coords.x1 + (n->coords.w() / 2 - n->iw / 2);
  const int32_t y = n->coords.y1 + (n->coords.h() / 2 - n->ih / 2);
  return Area{x, y, x + n->iw - 1, y + n->ih - 1};
}

void draw_view_rows(const Node* n,
                    const Area& img,
                    const Target& t,
                    const Area& r,
                    uint8_t opa);

// A node that shows one colour everywhere (B, G, R, A into `c`): a colour
// overlay, or a view that says so (UNIFORM_VIEW).
bool solid_color(const Node* n, uint8_t c[4]) {
  if (n->src == Src::kColor) {
    std::memcpy(c, n->color, 4);
    return true;
  }
  return n->src == Src::kView && n->view && view_uniform(*n->view, c);
}

// The untransformed picture of `n` over `r`, as img_draw_core's plain blend and
// the view decoder's row chunks draw it.
void draw_plain(const Node* n,
                const Area& img,
                const Target& t,
                const Area& r,
                uint8_t opa) {
  Display& d = *g_disp;
  uint8_t c[4];
  if (solid_color(n, c)) {
    const int32_t cols = r.w();
    if (!t.argb && t.layer == Blend::kNormal) {
      const uint32_t mix = opa >= kOpaMax ? c[3] : px::mix2(c[3], opa);
      for (int32_t y = r.y1; y <= r.y2; ++y)
        px::fill_over_565(reinterpret_cast<uint16_t*>(t.at(r.x1, y)), cols,
                          load32(c), mix);
      return;
    }
    // One row of the colour, blended into every row of `r`.
    C32* row = reinterpret_cast<C32*>(d.view_rows);
    for (int32_t i = 0; i < cols; ++i)
      std::memcpy(row + i, c, 4);
    for (int32_t y = r.y1; y <= r.y2; ++y)
      t.row(r.x1, y, d.view_rows, cols, kPixelARGB8888, opa);
    return;
  }
  const unsigned bpp = pixel_size(n->format);
  const int32_t sx = r.x1 - img.x1;
  const int32_t cols = r.w();
  if (n->src == Src::kPixels) {
    for (int32_t y = r.y1; y <= r.y2; ++y)
      t.row(r.x1, y,
            n->px + (static_cast<size_t>(y - img.y1) * n->iw + sx) * bpp, cols,
            n->format, opa);
    return;
  }
  // DIRECT_565: rows the view can put straight onto the RGB565 strip; any
  // other row is expanded and blended on its own.
  if (!t.argb && t.layer == Blend::kNormal && opa >= kOpaMax) {
    for (int32_t y = r.y1; y <= r.y2; ++y) {
      if (view_put_565(*n->view, sx, sx + cols - 1, y - img.y1,
                       reinterpret_cast<uint16_t*>(t.at(r.x1, y))))
        continue;
      Area one = r;
      one.y1 = one.y2 = y;
      draw_view_rows(n, img, t, one, opa);
    }
    return;
  }
  draw_view_rows(n, img, t, r, opa);
}

// The view of `n` over `r`, expanded into the scratch rows and blended.
void draw_view_rows(const Node* n,
                    const Area& img,
                    const Target& t,
                    const Area& r,
                    uint8_t opa) {
  Display& d = *g_disp;
  const unsigned bpp = pixel_size(n->format);
  const int32_t sx = r.x1 - img.x1;
  const int32_t cols = r.w();
  // A view: columns a scratch row wide at most, rows as many as the engine's
  // chunk and the scratch allow.
  const int32_t seg_max = static_cast<int32_t>(d.view_bytes / bpp);
  for (int32_t c0 = 0; c0 < cols; c0 += seg_max) {
    const int32_t seg = std::min(seg_max, cols - c0);
    const uint32_t stride = static_cast<uint32_t>(seg) * bpp;
    const int32_t chunk = std::max<int32_t>(
        1, std::min<int32_t>(view_chunk_rows(*n->view, seg, bpp),
                             static_cast<int32_t>(d.view_bytes / stride)));
    for (int32_t y = r.y1; y <= r.y2; y += chunk) {
      const int32_t rows = std::min(chunk, r.y2 - y + 1);
      uint32_t row_bytes = stride;
      const uint8_t* p =
          view_rows(*n->view, sx + c0, sx + c0 + seg - 1, y - img.y1, rows,
                    d.view_rows, stride, bpp, &row_bytes);
      for (int32_t i = 0; i < rows; ++i)
        t.row(r.x1 + c0, y + i, p + i * row_bytes, seg, n->format, opa);
    }
  }
}

// transform_and_recolor: the transformed picture over `clip`, in chunks of
// rows its buffer holds, each sampled from the chunk's own corners.
void draw_transformed(const Node* n,
                      const Area& img,
                      const Target& t,
                      const Area& clip,
                      uint8_t opa) {
  Display& d = *g_disp;
  if (n->src != Src::kPixels) {
    warn_once(g_warned_xform, "a zoomed or rotated view is not drawn");
    return;
  }
  if (!d.xform)
    return;
  const px::Xform x = xform_of(n);
  int32_t x1, y1, x2, y2;
  px::transformed_area(n->iw, n->ih, x, x1, y1, x2, y2);
  Area r;
  if (!intersect(r, clip,
                 Area{img.x1 + x1, img.y1 + y1, img.x1 + x2, img.y1 + y2}))
    return;
  const int32_t bw = r.w();
  const int32_t buf_h = std::min<int32_t>(
      static_cast<int32_t>(d.xform_px / static_cast<size_t>(bw)), r.h());
  const unsigned bpp = pixel_size(n->format);
  for (int32_t y = r.y1; y <= r.y2; y += buf_h) {
    const int32_t yl = std::min<int32_t>(y + buf_h - 1, r.y2);
    const auto sample = n->nearest ? px::transform_nearest : px::transform;
    sample(n->px, n->iw, n->ih, n->iw * static_cast<int32_t>(bpp), n->format, x,
           r.x1 - img.x1, y - img.y1, r.x2 - img.x1, yl - img.y1, d.xform);
    for (int32_t i = 0; i <= yl - y; ++i)
      t.row(r.x1, y + i, reinterpret_cast<const uint8_t*>(d.xform + i * bw), bw,
            kPixelARGB8888, opa);
  }
}

// lv_image's LV_EVENT_DRAW_MAIN within `clip`.
void draw_image(const Node* n, const Target& t, const Area& clip, uint8_t opa) {
  const Area img = image_area(n);
  if (transformed(n)) {
    draw_transformed(n, img, t, clip, opa);
    return;
  }
  Area r;
  if (intersect(r, clip, img))
    draw_plain(n, img, t, r, opa);
}

// lv_obj_refr of a sprite or overlay, `clip` being its parent's for children.
void draw_sprite(const Node* n, const Target& t, const Area& clip) {
  Area obj_clip;
  if (!intersect(obj_clip, clip, grow(n->coords, n->ext)))
    return;
  if (n->src == Src::kNone || n->iw <= 0 || n->ih <= 0)
    return;
  if (n->src != Src::kColor && n->format != kPixelARGB8888 &&
      n->format != kPixelRGB888) {
    warn_once(g_warned_i8, "an indexed sprite buffer is not drawn");
    return;
  }
  const uint8_t opa = draw_opa(n->opa);
  if (n->blend == Blend::kNormal || !g_disp->layer_row) {
    if (opa > kOpaMin)
      draw_image(n, t, obj_clip, opa);
    return;
  }
  // SIMPLE_LAYER: lv_obj_refr draws an add/subtract node into a transparent
  // ARGB8888 layer, in chunks of LV_DRAW_LAYER_SIMPLE_BUF_SIZE, and blends each
  // chunk over the screen. A pixel of the layer is the picture's alone, so each
  // row goes through the layer as it is drawn (Target::row); only the chunks'
  // bounds, which a transform samples from, are kept. Its loop never runs for
  // a layer one row tall.
  if (obj_clip.y1 == obj_clip.y2 || opa <= kOpaMin)
    return;
  Target lt = t;
  lt.layer = n->blend;
  lt.share = n->share;
  lt.layer_row = g_disp->layer_row;
  const int32_t rows = 24 * 1024 / obj_clip.w() / 4;
  for (int32_t y = obj_clip.y1; y <= obj_clip.y2; y += rows) {
    Area chunk = obj_clip;
    chunk.y1 = y;
    chunk.y2 = std::min<int32_t>(y + rows - 1, obj_clip.y2);
    draw_image(n, lt, chunk, opa);
  }
}

// lv_obj_redraw of a container: its children, clipped to it.
void draw_tree(const Node* n, const Target& t, const Area& clip) {
  if (n->hidden)
    return;
  if (is_image(n)) {
    draw_sprite(n, t, clip);
    return;
  }
  Area child_clip;
  if (!intersect(child_clip, clip, n->coords))
    return;
  for (const Node* c = n->first; c; c = c->next)
    draw_tree(c, t, child_clip);
}

// COVER: the last sprite in drawing order that paints every pixel of `s`
// (an untransformed RGB888 image at a covering opacity and normal blend).
// Nothing under it is drawn, which skips the expansion of the views beneath.
// LVGL draws them all (an lv_image never passes lv_obj's background cover
// check); the pixels are the same, since this sprite overwrites them.
bool covers(const Node* n, const Area& clip, const Area& s) {
  if (n->hidden)
    return false;
  if (n->kind == Kind::kSprite) {
    Area c;
    uint8_t col[4];
    // An opaque picture, or one opaque colour (a faded-out screen's overlay,
    // which then saves drawing the whole scene under it).
    const bool opaque =
        (n->src == Src::kPixels && n->format == kPixelRGB888) ||
        (solid_color(n, col) && (col[3] == 255 || n->format == kPixelRGB888));
    return opaque && n->opa >= kOpaMax && n->blend == Blend::kNormal &&
           !transformed(n) && intersect(c, clip, grow(n->coords, n->ext)) &&
           intersect(c, c, image_area(n)) && inside(s, c);
  }
  return false;
}

// Draws `n`'s subtree from the covering sprite up: `on` turns true at it.
void draw_tree_from(const Node* n,
                    const Target& t,
                    const Area& clip,
                    const Node* cover,
                    bool& on) {
  if (n->hidden)
    return;
  if (is_image(n)) {
    on = on || n == cover;
    if (on)
      draw_sprite(n, t, clip);
    return;
  }
  Area child_clip;
  if (!intersect(child_clip, clip, n->coords))
    return;
  for (const Node* c = n->first; c; c = c->next)
    draw_tree_from(c, t, child_clip, cover, on);
}

const Node* find_cover(const Node* n, const Area& clip, const Area& s) {
  if (n->hidden)
    return nullptr;
  if (is_image(n))
    return covers(n, clip, s) ? n : nullptr;
  Area child_clip;
  if (!intersect(child_clip, clip, n->coords) || !inside(s, child_clip))
    return nullptr;
  for (const Node* c = n->last; c; c = c->prev)
    if (const Node* found = find_cover(c, child_clip, s))
      return found;
  return nullptr;
}

void draw_list(Display& d, const Target& t) {
  const Node* cover = find_cover(&d.root, t.r, t.r);
  if (!cover) {
    // The screen's own black background, under everything.
    for (int32_t y = t.r.y1; y <= t.r.y2; ++y) {
      if (t.argb) {
        C32* p = reinterpret_cast<C32*>(t.at(t.r.x1, y));
        for (int32_t x = 0; x < t.r.w(); ++x)
          p[x] = C32{0, 0, 0, 0xff};
      } else {
        std::memset(t.at(t.r.x1, y), 0, static_cast<size_t>(t.r.w()) * 2);
      }
    }
    draw_tree(&d.root, t, t.r);
    return;
  }
  bool on = false;
  draw_tree_from(&d.root, t, t.r, cover, on);
}

void draw_area(Display& d, const Area& r) {
  const int32_t w = r.w();
  const int32_t rows =
      std::max<int32_t>(1, static_cast<int32_t>(d.cfg.strip_px / w));
  for (int32_t y = r.y1; y <= r.y2; y += rows) {
    Target t;
    t.r = r;
    t.r.y1 = y;
    t.r.y2 = std::min<int32_t>(r.y2, y + rows - 1);
    t.px = reinterpret_cast<uint8_t*>(d.cfg.strip);
    t.stride = w * 2;
    t.argb = false;
    draw_list(d, t);
    d.cfg.flush(r.x1, t.r.y1, w, t.r.h(), d.cfg.strip);
  }
}

// lv_refr_join_area.
void join_dirty(Display& d) {
  for (int in = 0; in < d.ndirty; ++in) {
    if (d.joined[in])
      continue;
    for (int from = 0; from < d.ndirty; ++from) {
      if (d.joined[from] || in == from)
        continue;
      const Area a = d.dirty[in], b = d.dirty[from];
      if (!overlaps(a, b))
        continue;
      const Area u = join(a, b);
      if (u.size() < a.size() + b.size()) {
        d.dirty[in] = u;
        d.joined[from] = true;
      }
    }
  }
}

}  // namespace

// ---- Display and frame ------------------------------------------------------

// gfx_lvgl.cxx makes its root the first time it is asked for, which redraws
// the screen.
Node* root(Display* d) {
  if (!d->root_made) {
    d->root_made = true;
    inv_area(screen_rect(*d));
  }
  return &d->root;
}

void display_size(Display* d, int32_t& w, int32_t& h) {
  w = d->cfg.width;
  h = d->cfg.height;
}

namespace {

// FAST_WALK: each node's area this frame against the last, into the fast
// list; `sensitive` is set when a transformed or add/subtract sprite shows,
// whose pixels the cut of the areas decides.
void walk(Node* n, const Area& clip, bool dirty, bool& sensitive) {
  dirty = dirty || n->touched;
  n->touched = false;
  Area vis;
  if (is_image(n)) {
    if (!n->hidden && n->src != Src::kNone &&
        intersect(vis, clip, grow(n->coords, n->ext))) {
      if (transformed(n) || n->blend != Blend::kNormal)
        sensitive = true;
    } else {
      vis = Area{};
    }
  } else {
    Area child_clip;
    if (n->hidden || !intersect(child_clip, clip, n->coords))
      child_clip = Area{};
    for (Node* c = n->first; c; c = c->next)
      walk(c, child_clip, dirty, sensitive);
  }
  const Area last = n->drawn;
  if (dirty || vis.x1 != last.x1 || vis.y1 != last.y1 || vis.x2 != last.x2 ||
      vis.y2 != last.y2) {
    add_fast(n->drawn);
    add_fast(vis);
  } else if (n->part) {
    const Area img = image_area(n);
    Area rows;
    if (intersect(
            rows, vis,
            Area{img.x1, img.y1 + n->part_y1, img.x2, img.y1 + n->part_y2}))
      add_fast(rows);
  }
  n->part = false;
  n->drawn = vis;
}

}  // namespace

// lv_display_refr_timer.
void draw_now(Display& d) {
  update_layout();
  bool sensitive = false;
  walk(&d.root, screen_rect(d), false, sensitive);
  bool drew = false;
  {
    DrawHold hold;
    if (d.cfg.full_refresh) {
      // LV_DISPLAY_RENDER_MODE_FULL: whatever LVGL invalidated, the screen.
      if (d.ndirty > 0) {
        draw_area(d, screen_rect(d));
        drew = true;
      }
    } else if (sensitive) {
      join_dirty(d);
      for (int i = 0; i < d.ndirty; ++i)
        if (!d.joined[i]) {
          draw_area(d, d.dirty[i]);
          drew = true;
        }
    } else {
      for (int i = 0; i < d.nfast; ++i)
        draw_area(d, d.fast[i]);
      drew = d.nfast > 0;
    }
  }
  if (drew && d.cfg.frame_done)
    d.cfg.frame_done();
  d.ndirty = 0;
  d.nfast = 0;
  std::memset(d.joined, 0, sizeof d.joined);
}

bool can_framebuffer(Display* d) {
  return d && d->cfg.framebuffer;
}

uint16_t* framebuffer(Display* d) {
  return can_framebuffer(d) ? d->cfg.framebuffer() : nullptr;
}

void framebuffer_done(Display* d) {
  if (d->cfg.frame_done)
    d->cfg.frame_done();
}

void frame_draw() {
  Display* d = g_disp;
  if (!d)
    return;
  if (d->cfg.pump)
    d->cfg.pump();
  // lv_timer_handler's refresh timer: due once the period has passed since it
  // last ran.
  const uint32_t now = d->cfg.tick_ms();
  if (d->cfg.refresh_period_ms && now - d->last_draw < d->cfg.refresh_period_ms)
    return;
  d->last_draw = now;
  draw_now(*d);
}

uint32_t tick_ms() {
  return g_disp ? g_disp->cfg.tick_ms() : 0;
}

void delay_ms(uint32_t ms) {
  if (g_disp)
    g_disp->cfg.delay_ms(ms);
}

bool can_snapshot() {
  return true;
}

// lv_snapshot_take of the screen: the layout settled, then the whole list
// again, over the screen's black, into ARGB8888.
SnapResult snapshot_take(Display* d, Snapshot& out) {
  const int32_t w = d->cfg.width, h = d->cfg.height;
  C32* buf = static_cast<C32*>(std::malloc(
      static_cast<size_t>(w) * static_cast<size_t>(h) * sizeof(C32)));
  if (!buf) {
    std::fprintf(stderr, "[RGSS] gfx: no memory for a %dx%d snapshot\n",
                 static_cast<int>(w), static_cast<int>(h));
    return SnapResult::kFailed;
  }
  update_layout();
  Target t;
  t.r = screen_rect(*d);
  t.px = reinterpret_cast<uint8_t*>(buf);
  t.stride = w * 4;
  t.argb = true;
  {
    DrawHold hold;
    draw_list(*d, t);
  }
  out.w = w;
  out.h = h;
  out.stride = static_cast<uint32_t>(w) * 4;
  out.data = reinterpret_cast<const uint8_t*>(buf);
  out.impl = buf;
  return SnapResult::kOk;
}

void snapshot_release(Snapshot& s) {
  std::free(s.impl);
  s.impl = nullptr;
}

// ---- Nodes ------------------------------------------------------------------

Node* sprite_new(Node* parent) {
  return new_node(parent, Kind::kSprite);
}

// A frame clips to its area and holds the content layer, which is moved by
// (-ox, -oy) and, as in LVGL, clips too.
Node* viewport_new(Node* parent) {
  Node* frame = new_node(parent, Kind::kFrame);
  new_node(frame, Kind::kContent);
  return frame;
}

Node* viewport_content(Node* frame) {
  return frame->first;
}

Node* viewport_overlay(Node*, bool) {
  return nullptr;
}

// What lib.cxx's vp_refresh_overlay does with gfx_lvgl.cxx's overlay canvas,
// edit for edit, so the frame redraws exactly where LVGL's did: a canvas of
// the colour, the viewport's size, made on the first colour, hidden by a clear
// one, refilled only when the colour or the size changed.
bool viewport_set_color(Node* frame,
                        uint8_t b,
                        uint8_t g,
                        uint8_t r,
                        uint8_t a) {
  const bool visible = a > 0;
  Node* ov = overlay_of(frame);
  if (!ov) {
    if (!visible)
      return true;
    ov = new_node(frame, Kind::kOverlay);
    node_set_pos(ov, 0, 0);
  }
  if (!visible) {
    node_set_hidden(ov, true);
    ov->color[3] = 0;  // forget the key
    return true;
  }
  const int32_t w =
      std::max<int32_t>(frame->has_w ? frame->w : kDefaultSize, 1);
  const int32_t h =
      std::max<int32_t>(frame->has_h ? frame->h : kDefaultSize, 1);
  const uint8_t c[4] = {b, g, r, a};
  if (std::memcmp(ov->color, c, 4) == 0 && ov->src == Src::kColor &&
      ov->iw == w && ov->ih == h) {
    node_set_hidden(ov, false);
    return true;
  }
  if (ov->src != Src::kColor || ov->iw != w || ov->ih != h) {
    set_src(ov, Src::kColor, w, h, kPixelARGB8888);
    node_set_size(ov, w, h);
  }
  std::memcpy(ov->color, c, 4);
  node_set_hidden(ov, false);
  node_raise(ov);
  node_invalidate(ov);
  return true;
}

void node_bind(Node* n, void* owner) {
  n->owner = owner;
}

// lv_obj_delete.
void node_delete(Node* n) {
  if (!n->parent)
    return;
  inv_obj(n);
  Node* p = n->parent;
  unlink(n);
  free_subtree(n);
  mark_layout(p);
}

Node* node_parent(Node* n) {
  return n->parent;
}

// lv_obj_move_foreground: the parent redraws.
void node_raise(Node* n) {
  Node* p = n->parent;
  if (!p || p->last == n)
    return;
  n->touched = true;
  unlink(n);
  append(p, n);
  inv_obj(p);
}

// lv_obj_set_parent.
void node_reparent(Node* n, Node* parent) {
  if (n->parent == parent)
    return;
  n->touched = true;
  inv_obj(n);
  Node* old = n->parent;
  unlink(n);
  append(parent, n);
  mark_layout(old);
  mark_layout(n);
  inv_obj(n);
}

void node_invalidate(Node* n) {
  n->touched = true;
  inv_obj(n);
}

void node_invalidate_rows(Node* n, int32_t y1, int32_t y2) {
  y1 = std::max<int32_t>(y1, 0);
  y2 = std::min<int32_t>(y2, n->ih - 1);
  if (y1 > y2)
    return;
  // A transformed picture's rows are not the screen's.
  if (!is_image(n) || transformed(n) || n->touched) {
    node_invalidate(n);
    return;
  }
  if (n->part) {
    y1 = std::min<int32_t>(y1, n->part_y1);
    y2 = std::max<int32_t>(y2, n->part_y2);
  }
  n->part = true;
  n->part_y1 = static_cast<int16_t>(y1);
  n->part_y2 = static_cast<int16_t>(y2);
  const Area img = image_area(n);
  inv_obj_area(n, Area{img.x1, img.y1 + y1, img.x2, img.y1 + y2});
}

// lv_obj_set_x / _set_y: a value differing from the style's, or the first.
void node_set_x(Node* n, int32_t x) {
  if (n->has_x && n->x == x)
    return;
  n->has_x = true;
  n->x = x;
  refresh_layout_style(n);
}

void node_set_y(Node* n, int32_t y) {
  if (n->has_y && n->y == y)
    return;
  n->has_y = true;
  n->y = y;
  refresh_layout_style(n);
}

void node_set_pos(Node* n, int32_t x, int32_t y) {
  node_set_x(n, x);
  node_set_y(n, y);
}

void node_set_size(Node* n, int32_t w, int32_t h) {
  if (!n->has_w || n->w != w) {
    n->has_w = true;
    n->w = w;
    refresh_layout_style(n);
  }
  if (!n->has_h || n->h != h) {
    n->has_h = true;
    n->h = h;
    refresh_layout_style(n);
  }
}

// lv_obj_add_flag / _remove_flag(LV_OBJ_FLAG_HIDDEN).
void node_set_hidden(Node* n, bool hidden) {
  if (n->hidden == hidden)
    return;
  n->touched = true;
  if (hidden) {
    inv_obj(n);
    n->hidden = true;
    return;
  }
  n->hidden = false;
  inv_obj(n);
  if (n->parent)
    mark_layout(n->parent);
  mark_layout(n);
}

// ---- Sprites ----------------------------------------------------------------

void sprite_set_pixels(Node* n,
                       uint8_t* px,
                       int32_t w,
                       int32_t h,
                       PixelFormat f) {
  n->px = px;
  set_src(n, Src::kPixels, w, h, f);
}

// lv_image_set_src(NULL): no picture, no size of its own.
void sprite_clear(Node* n) {
  n->touched = true;
  inv_obj(n);
  n->src = Src::kNone;
  n->px = nullptr;
  n->iw = n->ih = 0;
  if (!n->has_w || !n->has_h)
    mark_layout(n);
}

// lv_obj_set_style_opa: invalidates whatever the value.
void sprite_set_opacity(Node* n, uint8_t opa) {
  n->touched = true;
  inv_obj(n);
  n->opa = opa;
}

// lv_image_set_scale_x: the raw value is compared, then 0 becomes 1.
void sprite_set_scale_x(Node* n, uint32_t scale) {
  scale = std::min<uint32_t>(scale, 0xffff);
  if (scale == n->scale_x)
    return;
  need_xform_scratch();
  retransform(n, 1, [&] {
    n->scale_x = static_cast<uint16_t>(std::max<uint32_t>(scale, 1));
  });
}

void sprite_set_scale_y(Node* n, uint32_t scale) {
  scale = std::min<uint32_t>(scale, 0xffff);
  if (scale == n->scale_y)
    return;
  need_xform_scratch();
  retransform(n, 1, [&] {
    n->scale_y = static_cast<uint16_t>(std::max<uint32_t>(scale, 1));
  });
}

void sprite_set_rotation(Node* n, int32_t tenths) {
  while (tenths >= 3600)
    tenths -= 3600;
  while (tenths < 0)
    tenths += 3600;
  if (n->rotation == tenths)
    return;
  need_xform_scratch();
  retransform(n, 0, [&] { n->rotation = static_cast<int16_t>(tenths); });
}

void sprite_set_pivot(Node* n, int32_t x, int32_t y) {
  // An int16_t pivot: a sprite's origin lies within its bitmap.
  const auto px = static_cast<int16_t>(
      std::max<int32_t>(INT16_MIN + 1, std::min<int32_t>(x, INT16_MAX)));
  const auto py = static_cast<int16_t>(
      std::max<int32_t>(INT16_MIN + 1, std::min<int32_t>(y, INT16_MAX)));
  if (n->pivot_x == px && n->pivot_y == py)
    return;
  retransform(n, 0, [&] {
    n->pivot_x = px;
    n->pivot_y = py;
  });
}

bool sprite_transformed(Node* n) {
  return transformed(n);
}

// lv_obj_set_style_blend_mode: invalidates whatever the value.
void sprite_set_blend(Node* n, Blend b, uint8_t share) {
  if (b != Blend::kNormal)
    need_layer_row();
  n->touched = true;
  inv_obj(n);
  n->blend = b;
  n->share = share;
  inv_obj(n);
}

void sprite_set_nearest(Node* n, bool on) {
  if (n->nearest == on)
    return;
  n->nearest = on;
  n->touched = true;
  inv_obj(n);
}

bool views_ready() {
  return true;
}

View* sprite_view(Node* n) {
  return n->view;
}

void sprite_attach_view(Node* n, View* v) {
  n->view = v;
}

void sprite_show_view(Node* n, View* v, PixelFormat f, int32_t w, int32_t h) {
  n->view = v;
  n->px = nullptr;
  set_src(n, Src::kView, w, h, f);
}

}  // namespace gfx
}  // namespace rgss

RgssOwnDisplay* rgss_own_display_create(const RgssOwnConfig* config) {
  using rgss::gfx::Display;
  using rgss::gfx::g_disp;
  if (g_disp)
    return reinterpret_cast<RgssOwnDisplay*>(g_disp);
  if (!config || !config->strip || !config->flush || !config->tick_ms ||
      !config->delay_ms ||
      config->strip_px < static_cast<size_t>(config->width)) {
    std::fprintf(stderr,
                 "[RGSS] gfx: a display needs a strip of a row or more, "
                 "a flush and a clock\n");
    return nullptr;
  }
  Display* d = new (std::nothrow) Display();
  const size_t view_bytes = static_cast<size_t>(config->width) * 4;
  uint8_t* view_rows =
      d ? static_cast<uint8_t*>(std::malloc(view_bytes)) : nullptr;
  if (!d || !view_rows) {
    std::fprintf(stderr, "[RGSS] gfx: no memory for the display\n");
    delete d;
    return nullptr;
  }
  d->cfg = *config;
  d->view_rows = view_rows;
  d->view_bytes = view_bytes;
  d->root.kind = rgss::gfx::Kind::kRoot;
  d->root.coords = rgss::gfx::Area{0, 0, config->width - 1, config->height - 1};
  d->root.layout_inv = false;
  // lv_timer_create: the refresh timer's first period runs from now.
  d->last_draw = config->tick_ms();
  g_disp = d;
  // The display's first refresh draws the whole screen.
  rgss::gfx::inv_area(rgss::gfx::screen_rect(*d));
  rgss::gfx::add_fast(rgss::gfx::screen_rect(*d));
  return reinterpret_cast<RgssOwnDisplay*>(d);
}

void rgss_own_set_refresh_period(RgssOwnDisplay* d, uint32_t ms) {
  reinterpret_cast<rgss::gfx::Display*>(d)->cfg.refresh_period_ms = ms;
}

void rgss_own_draw_now(RgssOwnDisplay* d) {
  rgss::gfx::draw_now(*reinterpret_cast<rgss::gfx::Display*>(d));
}

// lv_display_set_resolution: the root follows the screen, which redraws
// whole. The width-sized scratch is made again for the new width.
void rgss_own_set_size(RgssOwnDisplay* display,
                       int32_t width,
                       int32_t height,
                       uint16_t* strip,
                       size_t strip_px) {
  using rgss::gfx::C32;
  auto* d = reinterpret_cast<rgss::gfx::Display*>(display);
  if (!strip || strip_px < static_cast<size_t>(width)) {
    std::fprintf(stderr, "[RGSS] gfx: a %dx%d screen needs a row of strip\n",
                 static_cast<int>(width), static_cast<int>(height));
    return;
  }
  const size_t view_bytes = static_cast<size_t>(width) * 4;
  uint8_t* view_rows = static_cast<uint8_t*>(std::malloc(view_bytes));
  if (!view_rows) {
    std::fprintf(stderr, "[RGSS] gfx: no memory for a %dx%d screen\n",
                 static_cast<int>(width), static_cast<int>(height));
    return;
  }
  std::free(d->view_rows);
  d->view_rows = view_rows;
  d->view_bytes = view_bytes;
  const bool had_xform = d->xform, had_layer = d->layer_row;
  std::free(d->xform);
  std::free(d->layer_row);
  d->xform = nullptr;
  d->xform_px = 0;
  d->layer_row = nullptr;
  d->cfg.width = width;
  d->cfg.height = height;
  d->cfg.strip = strip;
  d->cfg.strip_px = strip_px;
  if (had_xform)
    rgss::gfx::need_xform_scratch();
  if (had_layer)
    rgss::gfx::need_layer_row();
  d->root.coords = rgss::gfx::Area{0, 0, width - 1, height - 1};
  rgss::gfx::mark_layout(&d->root);
  d->ndirty = 0;
  rgss::gfx::inv_area(rgss::gfx::screen_rect(*d));
  rgss::gfx::add_fast(rgss::gfx::screen_rect(*d));
}

extern "C" void rgss_set_display(mrb_state* M, RgssOwnDisplay* display) {
  rgss::gfx::display_attached(M,
                              reinterpret_cast<rgss::gfx::Display*>(display));
}
