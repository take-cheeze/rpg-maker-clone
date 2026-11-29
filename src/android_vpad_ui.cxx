// Visible virtual-gamepad overlay for the Android port.
//
// src/sdl_input.cxx already maps SDL finger events onto RGSS::Input keys by
// window zone (left 40% floating D-pad, right side split into B/cancel and
// C/confirm-A) -- but zones are invisible, so nothing on screen tells a player
// the controls exist or which thumb spot does what. This file draws that same
// layout over the game picture on every present (sdl_display_set_overlay),
// with SDL's renderer, so it sits above every game viewport and survives scene
// switches.
//
// The buttons are pure affordance: input still flows through sdl_input.cxx's
// zone logic alone, so a finger anywhere in a left-side zone steers exactly as
// before, drawn arrow or not. A pad-driven key press shows as that button
// inverted; rgss_vpad_overlay_key only records it, and the next present draws
// it.
//
// Android-only (CMakeLists.txt's ANDROID branch adds this source): desktop
// windows have real keyboards, and the browser build draws its keypad in HTML
// (src/shell.html).

#include "sdl_display.hxx"
#include "tiny_font.hxx"

#include <SDL2/SDL.h>

#include <cmath>
#include <vector>

namespace {

// RGSS::Input key ids drawn here. Mirrors enum RgssKey in src/sdl_input.cxx
// (UP=0 DOWN=1 LEFT=2 RIGHT=3 B=5 C=6); the zones never emit anything else.
enum {
  KEY_UP = 0,
  KEY_DOWN = 1,
  KEY_LEFT = 2,
  KEY_RIGHT = 3,
  KEY_B = 5,
  KEY_C = 6
};

bool g_pressed[7] = {};
int32_t g_game_w = 0;
int32_t g_game_h = 0;

// The Sapphire Chip logo's colours: cream on near-black, inverted while
// pressed.
constexpr SDL_Color kInk{0x10, 0x14, 0x1f, 0xff};
constexpr SDL_Color kCream{0xe8, 0xe4, 0xd8, 0xff};

SDL_Color with_alpha(SDL_Color c, uint8_t a) {
  c.a = a;
  return c;
}

// A filled disc, or a ring `width` wide, as a triangle fan.
void disc(SDL_Renderer* r,
          float cx,
          float cy,
          float rad,
          float width,
          SDL_Color c) {
  const int segments = std::max(24, static_cast<int>(rad));
  const float inner = width > 0 ? std::max(0.f, rad - width) : 0.f;
  std::vector<SDL_Vertex> v;
  v.reserve(segments * 6);
  for (int i = 0; i < segments; ++i) {
    const float a0 = 2.f * static_cast<float>(M_PI) * i / segments;
    const float a1 = 2.f * static_cast<float>(M_PI) * (i + 1) / segments;
    const SDL_FPoint o0{cx + rad * std::cos(a0), cy + rad * std::sin(a0)};
    const SDL_FPoint o1{cx + rad * std::cos(a1), cy + rad * std::sin(a1)};
    const SDL_FPoint i0{cx + inner * std::cos(a0), cy + inner * std::sin(a0)};
    const SDL_FPoint i1{cx + inner * std::cos(a1), cy + inner * std::sin(a1)};
    for (const SDL_FPoint& p : {o0, o1, i0, i0, o1, i1})
      v.push_back(SDL_Vertex{p, c, SDL_FPoint{0, 0}});
  }
  SDL_RenderGeometry(r, nullptr, v.data(), static_cast<int>(v.size()), nullptr,
                     0);
}

void triangle(SDL_Renderer* r,
              SDL_FPoint a,
              SDL_FPoint b,
              SDL_FPoint c,
              SDL_Color col) {
  const SDL_Vertex v[3] = {
      {a, col, {0, 0}}, {b, col, {0, 0}}, {c, col, {0, 0}}};
  SDL_RenderGeometry(r, nullptr, v, 3, nullptr, 0);
}

// One pad button of `size` display pixels at (x, y), `zoom` window pixels
// each: a circle with a 2 pixel border and its glyph.
void button(SDL_Renderer* r,
            float ox,
            float oy,
            float zoom,
            float x,
            float y,
            float size,
            int key,
            char glyph) {
  const bool down = g_pressed[key];
  const float rad = size * zoom / 2;
  const float cx = ox + (x + size / 2) * zoom;
  const float cy = oy + (y + size / 2) * zoom;
  SDL_SetRenderDrawBlendMode(r, SDL_BLENDMODE_BLEND);
  disc(r, cx, cy, rad, 0,
       down ? with_alpha(kCream, 229) : with_alpha(kInk, 102));
  disc(r, cx, cy, rad, 2 * zoom, with_alpha(kCream, 178));
  const SDL_Color fg = down ? kInk : kCream;
  const float s = 3.5f * zoom;  // half the glyph, LVGL's 14px font
  if (glyph == 'B' || glyph == 'C') {
    const char text[2] = {glyph, 0};
    const float px = zoom * 1.5f;
    SDL_SetRenderDrawColor(r, fg.r, fg.g, fg.b, fg.a);
    tiny_font::draw(text, cx - 2.5f * px, cy - 3.5f * px, px,
                    [r](float x, float y, float w, float h) {
                      const SDL_FRect f{x, y, w, h};
                      SDL_RenderFillRectF(r, &f);
                    });
  } else if (glyph == 'U') {
    triangle(r, {cx, cy - s}, {cx - s, cy + s / 2}, {cx + s, cy + s / 2}, fg);
  } else if (glyph == 'D') {
    triangle(r, {cx, cy + s}, {cx + s, cy - s / 2}, {cx - s, cy - s / 2}, fg);
  } else if (glyph == 'L') {
    triangle(r, {cx - s, cy}, {cx + s / 2, cy + s}, {cx + s / 2, cy - s}, fg);
  } else {
    triangle(r, {cx + s, cy}, {cx - s / 2, cy - s}, {cx - s / 2, cy + s}, fg);
  }
}

// The layout LVGL drew on its top layer, in the display's own pixels: the
// display was the window divided by the zoom that fits the game's height, so
// it is the game's height tall and as wide as the window's shape makes it.
void draw_pad(SDL_Renderer* r, int gx, int gy, int gw, int gh) {
  (void)gx;
  (void)gw;
  int win_w = 0, win_h = 0;
  SDL_GetRendererOutputSize(r, &win_w, &win_h);
  if (g_game_h <= 0 || gh <= 0)
    return;
  const float zoom = static_cast<float>(gh) / static_cast<float>(g_game_h);
  const float hor = std::round(win_w / zoom);
  const float ver = std::round(win_h / zoom);
  const float ox = 0, oy = static_cast<float>(gy);
  const float unit = std::min(hor, ver);
  const float cell = std::floor(unit / 6);
  const float margin = std::floor(cell / 2);
  const float confirm = std::floor(unit / 4);
  const float cancel = std::floor(unit / 5);

  // D-pad cross, bottom-left: four arrows in a plus.
  const float dx = margin, dy = ver - margin - cell * 3;
  button(r, ox, oy, zoom, dx + cell, dy, cell, KEY_UP, 'U');
  button(r, ox, oy, zoom, dx, dy + cell, cell, KEY_LEFT, 'L');
  button(r, ox, oy, zoom, dx + cell * 2, dy + cell, cell, KEY_RIGHT, 'R');
  button(r, ox, oy, zoom, dx + cell, dy + cell * 2, cell, KEY_DOWN, 'D');

  // C (confirm/A) big in the bottom-right corner; B (cancel) above it, its
  // centre in the upper half of the window, where sdl_input.cxx's B zone is.
  button(r, ox, oy, zoom, hor - margin - confirm, ver - margin - confirm,
         confirm, KEY_C, 'C');
  button(r, ox, oy, zoom,
         hor - cancel -
             (margin + std::floor(confirm / 2) - std::floor(cancel / 2)),
         std::floor(ver * 2 / 5) - std::floor(cancel / 2), cancel, KEY_B, 'B');
}

}  // namespace

// One pad-driven key transition (from the SDL event watch in
// src/sdl_input.cxx); the next present shows it.
extern "C" void rgss_vpad_overlay_key(int key, bool press) {
  if (key < 0 || key >= static_cast<int>(sizeof g_pressed) ||
      g_pressed[key] == press)
    return;
  g_pressed[key] = press;
  sdl_display_request_present();
}

// Draws the pad over every present from now on. The game's own resolution
// sizes it against the letterboxed picture.
extern "C" void rgss_vpad_overlay_init(int game_w, int game_h) {
  g_game_w = game_w;
  g_game_h = game_h;
  sdl_display_set_overlay(draw_pad);
}
