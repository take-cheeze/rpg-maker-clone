// GFX_BACKEND: what the RGSS natives (lib.cxx) need from whatever puts their
// pictures on a screen. The engine builds a display list of nodes -- a root,
// Viewports (a clipping frame around a scrolled content layer) and Sprites --
// edits it as the game runs, and asks the backend to draw it once a frame.
// gfx_own.cxx implements it on an RGB565 strip compositor that each port
// pushes to its screen (rgss_gfx_own.hxx). The engine sees no backend type: a
// Node is opaque to it.
#pragma once

#include <cstddef>
#include <cstdint>

struct mrb_state;

namespace rgss {

// The layouts a Bitmap's pixels come in: bytes B, G, R(, A) per pixel, or one
// palette index per pixel (I8). The values are the ones LVGL's
// lv_color_format_t gave them, unchanged.
enum PixelFormat {
  kPixelI8 = 0x0A,
  kPixelRGB888 = 0x0F,
  kPixelARGB8888 = 0x10
};

// uint8_t, so arithmetic on it promotes the way it always has.
constexpr uint8_t pixel_size(PixelFormat f) {
  return f == kPixelARGB8888 ? 4
         : f == kPixelRGB888 ? 3
         : f == kPixelI8     ? 1
                             : 0;
}

namespace gfx {

struct Node;
struct Display;

// The scale a sprite is drawn at when not zoomed (1.0).
constexpr uint32_t kScaleOne = 256;

enum class Blend : uint8_t {
  kNormal,
  kAdd,
  kSubtract,
  kMultiply,
  kOverlay,
  kShare,  // between kNormal and kAdd, by a share of 255
  kMin,    // of the pixel below and the alpha-weighted picture
  kMax,
};

// A sprite picture whose rows the engine expands while the backend draws it
// (DRAW_TIME_SPRITE in lib.cxx) instead of a pixel buffer. The engine derives
// its view from this; the backend keeps a view's format and size in its node,
// so the view itself holds nothing.
struct View {};

// ---- Display and frame ------------------------------------------------------

// The node every game-side picture hangs off, made on first use.
Node* root(Display* d);
void display_size(Display* d, int32_t& w, int32_t& h);
// Draws what changed since the last frame.
void frame_draw();
uint32_t tick_ms();
void delay_ms(uint32_t ms);
// The port's RGB565 picture of the screen, for an engine that writes whole
// frames into it with no nodes of its own; null when the port wants no frame
// now. framebuffer_done shows what was written. Only where can_framebuffer.
bool can_framebuffer(Display* d);
uint16_t* framebuffer(Display* d);
void framebuffer_done(Display* d);

// The screen as drawn, ARGB8888 rows `stride` bytes apart.
struct Snapshot {
  int32_t w, h;
  uint32_t stride;
  const uint8_t* data;
  void* impl;
};
enum class SnapResult { kOk, kNoScreen, kFailed };
bool can_snapshot();
SnapResult snapshot_take(Display* d, Snapshot& out);
void snapshot_release(Snapshot& s);

// ---- Nodes ------------------------------------------------------------------

Node* sprite_new(Node* parent);
// A clipping frame with its content layer (viewport_content), which may
// overflow it and which the frame's position does not scroll.
Node* viewport_new(Node* parent);
Node* viewport_content(Node* frame);
// The colour layer drawn over the content, made when `create` is set.
Node* viewport_overlay(Node* frame, bool create);
// Lays B, G, R at alpha `a` (0: none) over the whole frame, when the backend
// can blend a flat colour itself; false asks for viewport_overlay instead.
bool viewport_set_color(Node* frame,
                        uint8_t b,
                        uint8_t g,
                        uint8_t r,
                        uint8_t a);

// Ties `owner` (the wrapper's DisplayHead, which outlives its node) to the
// node: when the node goes, by node_delete or with its parent, the backend
// calls node_released(owner). Not the wrapper object itself: under mrbbc an
// object pointer is not an RData.
void node_bind(Node* n, void* owner);
void node_delete(Node* n);
Node* node_parent(Node* n);
// Draws the node over its siblings; ties keep the order of the raises.
void node_raise(Node* n);
void node_reparent(Node* n, Node* parent);
// The node's pixels changed: draw it again.
void node_invalidate(Node* n);
// Only rows [y1, y2] of the node's picture changed.
void node_invalidate_rows(Node* n, int32_t y1, int32_t y2);
void node_set_pos(Node* n, int32_t x, int32_t y);
void node_set_x(Node* n, int32_t x);
void node_set_y(Node* n, int32_t y);
void node_set_size(Node* n, int32_t w, int32_t h);
// A hidden node hides its children too.
void node_set_hidden(Node* n, bool hidden);

// ---- Sprites ----------------------------------------------------------------

// Draws `px` (w x h in `f`, not copied: the caller keeps it alive).
void sprite_set_pixels(Node* n,
                       uint8_t* px,
                       int32_t w,
                       int32_t h,
                       PixelFormat f);
void sprite_clear(Node* n);
void sprite_set_opacity(Node* n, uint8_t opa);
void sprite_set_scale_x(Node* n, uint32_t scale);
void sprite_set_scale_y(Node* n, uint32_t scale);
// Tenths of a degree clockwise, about the pivot.
void sprite_set_rotation(Node* n, int32_t tenths);
void sprite_set_pivot(Node* n, int32_t x, int32_t y);
bool sprite_transformed(Node* n);
void sprite_set_blend(Node* n, Blend b, uint8_t share = 0);
// Whether a zoomed or turned picture shows its nearest pixels, not mixed ones.
void sprite_set_nearest(Node* n, bool on);

// Whether views can be drawn at all; the first call sets them up.
bool views_ready();
View* sprite_view(Node* n);
// The node owns `v` from here: view_destroy runs when the node goes.
void sprite_attach_view(Node* n, View* v);
// Draws `v` as w x h of `f`, untransformed.
void sprite_show_view(Node* n, View* v, PixelFormat f, int32_t w, int32_t h);

// ---- Engine side: defined in lib.cxx, called by the backend
// ------------------

void node_released(void* owner);
// Held while the backend draws, when a collection would delete the nodes it
// walks.
struct DrawHold {
  DrawHold();
  ~DrawHold();
  DrawHold(const DrawHold&) = delete;
};
// How many rows of `v`, `w` pixels of `bpp` bytes wide, to expand at a time.
int32_t view_chunk_rows(const View& v, int32_t w, unsigned bpp);
// UNIFORM_VIEW: whether every pixel `v` shows is one colour (B, G, R, A into
// `bgra`), which the backend then fills instead of expanding rows.
bool view_uniform(const View& v, uint8_t bgra[4]);
// Rows [y, y + rows) of `v`, pixels x1..x2 as `bpp`-byte pixels: expanded
// into `out` (`stride` apart), or, when the view already holds them that way,
// where it does. Returns the first row; `*row_bytes` is the distance between
// rows. A pointer into the view stays good until the next call.
const uint8_t* view_rows(const View& v,
                         int32_t x1,
                         int32_t x2,
                         int32_t y,
                         int32_t rows,
                         uint8_t* out,
                         uint32_t stride,
                         unsigned bpp,
                         uint32_t* row_bytes);
// DIRECT_565: row `y` of `v`, pixels x1..x2, drawn straight onto RGB565
// pixels `out` at full opacity, when that gives what expanding and blending
// it would; false (nothing written) when it would not.
bool view_put_565(const View& v,
                  int32_t x1,
                  int32_t x2,
                  int32_t y,
                  uint16_t* out);
void view_destroy(View* v);
// The port's display, for Graphics.width and friends.
void display_attached(mrb_state* M, Display* d);

}  // namespace gfx
}  // namespace rgss
