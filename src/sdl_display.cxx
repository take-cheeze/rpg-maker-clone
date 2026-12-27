// SDL_DISPLAY: the window the desktop, browser and Android builds show the
// game in. The own compositor (mruby-rgss/src/gfx_own.cxx) draws the game's
// RGB565 picture into a screen-sized frame here, which goes to a texture of the
// same size and is presented stretched over the window, with the window size,
// zoom, renderer, filtering and quit behaviour the SDL builds have always had.

#include "sdl_display.hxx"

#include "rgss_gfx_own.hxx"
#include "rgss_pixel_rows.hxx"
#include "terminal.hxx"
#include "tiny_font.hxx"

#include <SDL2/SDL.h>
#include <ng-log/logging.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <vector>

extern "C" void rgss_sdl_input_zoom(int zoom);  // src/sdl_input.cxx
extern "C" void rgss_sdl_input_map(void (*to_game)(int& x, int& y));
// mruby-rgss/src/input_bridge.cxx
extern "C" void rgss_window_set_hook(bool (*hook)(int, int*, int*));
extern "C" void rgss_message_box_set_hook(int (*hook)(const char*,
                                                      const char*,
                                                      int));

namespace {

SDL_Window* g_window = nullptr;
SDL_Renderer* g_renderer = nullptr;
SDL_Texture* g_texture = nullptr;
RgssOwnDisplay* g_display = nullptr;
int32_t g_w = 0, g_h = 0;
int g_zoom = 1;
// FRAME: the whole picture, which the compositor's areas land in; a strip the
// size of the screen, so each area is drawn whole.
std::vector<uint16_t> g_frame;
std::vector<uint16_t> g_strip;
SdlOverlayDraw g_overlay = nullptr;
bool g_present_requested = false;

// PERF_LABEL: the performance monitor the Android and browser builds show in
// the top-right corner: frames
// a second, CPU, and the average render and present time, over 300 ms
// windows. CPU comes from `g_idle_pct` where the port measures it, else from
// the share of the window spent rendering and presenting.
bool g_perf_shown = false;
uint32_t (*g_idle_pct)(void) = nullptr;
uint32_t g_frame_start = 0;
uint32_t g_win_start = 0, g_win_frames = 0, g_win_render = 0, g_win_flush = 0;
char g_perf_text[64] = "";

void perf_frame(uint32_t render, uint32_t flush) {
  const uint32_t now = SDL_GetTicks();
  if (g_win_start == 0)
    g_win_start = now;
  ++g_win_frames;
  g_win_render += render;
  g_win_flush += flush;
  const uint32_t span = now - g_win_start;
  if (span < 300)
    return;
  const uint32_t fps = g_win_frames * 1000 / span;
  const uint32_t busy = g_win_render + g_win_flush;
  const uint32_t cpu = g_idle_pct ? 100 - std::min<uint32_t>(g_idle_pct(), 100)
                                  : std::min<uint32_t>(busy * 100 / span, 100);
  std::snprintf(g_perf_text, sizeof g_perf_text,
                "%u FPS, %u%% CPU\n%u ms (%u | %u)", static_cast<unsigned>(fps),
                static_cast<unsigned>(cpu),
                static_cast<unsigned>(busy / g_win_frames),
                static_cast<unsigned>(g_win_render / g_win_frames),
                static_cast<unsigned>(g_win_flush / g_win_frames));
  g_win_start = now;
  g_win_frames = g_win_render = g_win_flush = 0;
}

// White on half-black with three pixels of padding, in display pixels.
void draw_perf(SDL_Renderer* r, int x, int y, int w, int h) {
  if (!g_perf_shown || !g_perf_text[0] || g_h <= 0)
    return;
  (void)h;
  const float zoom = static_cast<float>(w) / static_cast<float>(g_w);
  const float px = zoom;
  float tw, th;
  tiny_font::measure(g_perf_text, px, tw, th);
  const float pad = 3 * zoom;
  const SDL_FRect bg{x + w - tw - 2 * pad, static_cast<float>(y), tw + 2 * pad,
                     th + 2 * pad};
  SDL_SetRenderDrawBlendMode(r, SDL_BLENDMODE_BLEND);
  SDL_SetRenderDrawColor(r, 0, 0, 0, 127);
  SDL_RenderFillRectF(r, &bg);
  SDL_SetRenderDrawColor(r, 0xff, 0xff, 0xff, 0xff);
  tiny_font::draw(g_perf_text, bg.x + pad, bg.y + pad, px,
                  [r](float x, float y, float w, float h) {
                    const SDL_FRect f{x, y, w, h};
                    SDL_RenderFillRectF(r, &f);
                  });
}

void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  for (int32_t r = 0; r < h; ++r)
    std::memcpy(&g_frame[static_cast<size_t>(y + r) * g_w + x],
                px + static_cast<size_t>(r) * w,
                static_cast<size_t>(w) * sizeof(uint16_t));
}

uint16_t* framebuffer() {
  return g_frame.data();
}

// WIDEN: the texture has the 32-bit format of the software renderer's surface,
// because SDL only stretches fast between equal formats: from an RGB565 one it
// goes pixel by pixel, over ten times slower. The rounding is SDL's.
void widen_frame() {
  void* pixels;
  int pitch;
  if (SDL_LockTexture(g_texture, nullptr, &pixels, &pitch) != 0) {
    LOG_FIRST_N(ERROR, 1) << "SDL: cannot lock the texture: " << SDL_GetError();
    return;
  }
  for (int32_t y = 0; y < g_h; ++y) {
    const uint16_t* s = &g_frame[static_cast<size_t>(y) * g_w];
    auto* d = reinterpret_cast<uint32_t*>(static_cast<uint8_t*>(pixels) +
                                          static_cast<size_t>(y) * pitch);
    rgss::widen_565(d, s, g_w);
  }
  SDL_UnlockTexture(g_texture);
}

// The frame into the texture, the texture over the window.
void present() {
  if (!g_renderer || !g_texture)
    return;
  const uint32_t flush_start = SDL_GetTicks();
  widen_frame();
  SDL_RenderClear(g_renderer);
  int x, y, w, h;
  sdl_display_game_rect(x, y, w, h);
  const SDL_Rect dst{x, y, w, h};
  SDL_RenderCopy(g_renderer, g_texture, nullptr, &dst);
  if (g_overlay)
    g_overlay(g_renderer, x, y, w, h);
  draw_perf(g_renderer, x, y, w, h);
  SDL_RenderPresent(g_renderer);
  if (g_perf_shown)
    perf_frame(flush_start - g_frame_start, SDL_GetTicks() - flush_start);
}

// FRAMEHASH (RGSS_FRAMEHASH=1): every Graphics.update draws, and each drawn
// frame prints "FH <n> <hash>", the FNV-1a hash of the RGB565 picture, for
// scripts/compare/framehash.rb.
bool g_framehash = false;
unsigned long g_framehash_n = 0;

void frame_drawn() {
  if (g_framehash) {
    uint64_t h = 1469598103934665603ull;
    const auto* b = reinterpret_cast<const uint8_t*>(g_frame.data());
    for (size_t i = 0; i < g_frame.size() * sizeof(uint16_t); ++i)
      h = (h ^ b[i]) * 1099511628211ull;
    std::printf("FH %lu %016llx\n", g_framehash_n++,
                static_cast<unsigned long long>(h));
    std::fflush(stdout);
  }
  present();
}

uint32_t tick_ms() {
  return SDL_GetTicks();
}

void delay_ms(uint32_t ms) {
  SDL_Delay(ms);
}

// Once a frame: the queue drained, so the input watch (src/sdl_input.cxx) sees
// every event; an exposed window redrawn; a closed one ends the process unless
// the game answers for it.
void pump() {
  g_frame_start = SDL_GetTicks();
  // SDL_QUIT follows the last window's close; alone it is a signal, which no
  // game may hold up.
  bool closed = false;
  SDL_Event e;
  while (SDL_PollEvent(&e)) {
    if (e.type == SDL_WINDOWEVENT) {
      switch (e.window.event) {
        case SDL_WINDOWEVENT_CLOSE:
          closed = true;
          break;
        case SDL_WINDOWEVENT_TAKE_FOCUS:
        case SDL_WINDOWEVENT_EXPOSED:
        case SDL_WINDOWEVENT_SIZE_CHANGED:
          present();
          break;
        default:
          break;
      }
    }
    if (e.type == SDL_QUIT && !(closed && window_close_ask())) {
      SDL_Quit();
      std::exit(0);
    }
  }
  if (g_present_requested) {
    g_present_requested = false;
    present();
  }
}

#if !defined(__EMSCRIPTEN__) && !defined(__ANDROID__)
// A point of the window in the game's pixels.
void mouse_to_game(int& x, int& y) {
  int left, top, w, h;
  sdl_display_game_rect(left, top, w, h);
  if (w <= 0 || h <= 0)
    return;
  x = (x - left) * g_w / w;
  y = (y - top) * g_h / h;
}

// What a game's scripts ask of the window (rgss_window_request). SDL's stand-in
// driver without a screen refuses full screen by itself.
bool window_request(int request, int* w, int* h) {
  if (request == 0) {
    if (*w <= 0 || *h <= 0)
      return false;
    SDL_SetWindowSize(g_window, *w, *h);
    SDL_SetWindowPosition(g_window, SDL_WINDOWPOS_CENTERED,
                          SDL_WINDOWPOS_CENTERED);
  } else if (request == 1) {
    const bool on = SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN;
    if (SDL_SetWindowFullscreen(g_window,
                                on ? 0 : SDL_WINDOW_FULLSCREEN_DESKTOP) != 0)
      return false;
  } else {
    SDL_DisplayMode mode;
    if (SDL_GetDesktopDisplayMode(0, &mode) != 0)
      return false;
    *w = mode.w;
    *h = mode.h;
    return true;
  }
  g_present_requested = true;
  SDL_GetWindowSize(g_window, w, h);
  return true;
}

// MessageBox for a game's scripts: `type` and the answer are Windows' own.
int message_box(const char* text, const char* title, int type) {
  struct Button {
    int id;
    const char* label;
  };
  constexpr Button kOk = {1, "OK"}, kCancel = {2, "Cancel"},
                   kRetry = {4, "Retry"}, kYes = {6, "Yes"}, kNo = {7, "No"};
  static const std::vector<Button> kSets[] = {
      {kOk},
      {kOk, kCancel},
      {{3, "Abort"}, kRetry, {5, "Ignore"}},
      {kYes, kNo, kCancel},
      {kYes, kNo},
      {kRetry, kCancel},
      {kCancel, {10, "Try Again"}, {11, "Continue"}},
  };
  const size_t set = type & 15;
  if (set >= std::size(kSets))
    return 0;
  const std::vector<Button>& choices = kSets[set];
  const size_t chosen = std::min<size_t>(type >> 8 & 15, choices.size() - 1);
  std::vector<SDL_MessageBoxButtonData> buttons;
  for (size_t i = 0; i < choices.size(); ++i) {
    Uint32 keys = 0;
    if (i == chosen)
      keys |= SDL_MESSAGEBOX_BUTTON_RETURNKEY_DEFAULT;
    if (choices[i].id == kCancel.id)
      keys |= SDL_MESSAGEBOX_BUTTON_ESCAPEKEY_DEFAULT;
    buttons.push_back({keys, choices[i].id, choices[i].label});
  }
  const int icon = type >> 4 & 15;
  const Uint32 flags = icon == 1   ? SDL_MESSAGEBOX_ERROR
                       : icon == 3 ? SDL_MESSAGEBOX_WARNING
                                   : SDL_MESSAGEBOX_INFORMATION;
  const SDL_MessageBoxData box = {
      flags,          g_window, title, text, static_cast<int>(buttons.size()),
      buttons.data(), nullptr};
  int answer = -1;
  if (SDL_ShowMessageBox(&box, &answer) != 0)
    return 0;
  if (answer > 0)
    return answer;
  // Closed without a button: Cancel where there is one. Windows has no way to
  // close a box of Yes and No, which then counts as No.
  for (const Button& button : choices)
    if (button.id == kCancel.id)
      return kCancel.id;
  return choices.back().id;
}
#endif

bool make_texture() {
  if (g_texture)
    SDL_DestroyTexture(g_texture);
  g_texture = SDL_CreateTexture(g_renderer, SDL_PIXELFORMAT_RGB888,
                                SDL_TEXTUREACCESS_STREAMING, g_w, g_h);
  if (!g_texture) {
    LOG(ERROR) << "SDL: no " << g_w << "x" << g_h
               << " texture: " << SDL_GetError();
    return false;
  }
  SDL_SetTextureBlendMode(g_texture, SDL_BLENDMODE_NONE);
  return true;
}

}  // namespace

RgssOwnDisplay* sdl_display_create(int32_t width, int32_t height, int zoom) {
#ifdef __EMSCRIPTEN__
  // An Asyncify build's SDL sleeps after each present to show it; the page
  // shows it at the end of the frame anyway, and the sleep's unwind cannot
  // leave a fiber (mrbrt.c's Asyncify switch).
  SDL_SetHint(SDL_HINT_EMSCRIPTEN_ASYNCIFY, "0");
#endif
  if (SDL_Init(SDL_INIT_VIDEO) != 0) {
    LOG(ERROR) << "SDL: no video: " << SDL_GetError();
    return nullptr;
  }
  SDL_StartTextInput();
  g_w = width;
  g_h = height;
  g_zoom = zoom;
  g_window =
      SDL_CreateWindow("RPG Maker Clone", SDL_WINDOWPOS_UNDEFINED,
                       SDL_WINDOWPOS_UNDEFINED, width * zoom, height * zoom, 0);
  if (!g_window) {
    LOG(ERROR) << "SDL: no window: " << SDL_GetError();
    return nullptr;
  }
#ifdef __ANDROID__
  const Uint32 renderer_flags = SDL_RENDERER_ACCELERATED;
#else
  const Uint32 renderer_flags = SDL_RENDERER_SOFTWARE;
#endif
  g_renderer = SDL_CreateRenderer(g_window, -1, renderer_flags);
  if (!g_renderer) {
    LOG(ERROR) << "SDL: no renderer: " << SDL_GetError();
    return nullptr;
  }
  g_frame.assign(static_cast<size_t>(width) * height, 0xffff);
  g_strip.assign(static_cast<size_t>(width) * height, 0);
  if (!make_texture())
    return nullptr;
  // Some platforms (Emscripten) want the size again once the renderer exists.
  SDL_SetWindowSize(g_window, width * zoom, height * zoom);
#if !defined(__EMSCRIPTEN__) && !defined(__ANDROID__)
  rgss_sdl_input_map(mouse_to_game);
  rgss_window_set_hook(window_request);
  rgss_message_box_set_hook(message_box);
#endif

  RgssOwnConfig cfg{};
  cfg.width = width;
  cfg.height = height;
  cfg.strip = g_strip.data();
  cfg.strip_px = g_strip.size();
  cfg.flush = flush;
  cfg.frame_done = frame_drawn;
  cfg.framebuffer = framebuffer;
  cfg.pump = pump;
  cfg.tick_ms = tick_ms;
  cfg.delay_ms = delay_ms;
#ifdef __ANDROID__
  cfg.refresh_period_ms = 16;
#else
  cfg.refresh_period_ms = 33;
#endif
  g_framehash = std::getenv("RGSS_FRAMEHASH") != nullptr;
  if (g_framehash)
    cfg.refresh_period_ms = 0;
  g_display = rgss_own_display_create(&cfg);
  pump();
  return g_display;
}

void sdl_display_set_resolution(int32_t width, int32_t height) {
  if (!g_display || (width == g_w && height == g_h))
    return;
  g_w = width;
  g_h = height;
  g_frame.assign(static_cast<size_t>(width) * height, 0);
  g_strip.assign(static_cast<size_t>(width) * height, 0);
  make_texture();
  rgss_own_set_size(g_display, width, height, g_strip.data(), g_strip.size());
#ifndef __ANDROID__
  // Only a small screen is doubled (src/main.cxx): one that grew is not.
  if (width >= 640 && g_zoom != 1) {
    g_zoom = 1;
    rgss_sdl_input_zoom(1);
  }
  SDL_SetWindowSize(g_window, width * g_zoom, height * g_zoom);
#ifndef __EMSCRIPTEN__
  // It grows from its corner, which can put the far side off the screen.
  SDL_SetWindowPosition(g_window, SDL_WINDOWPOS_CENTERED,
                        SDL_WINDOWPOS_CENTERED);
#endif
#endif
}

SDL_Window* sdl_display_window() {
  return g_window;
}

void sdl_display_set_overlay(SdlOverlayDraw draw) {
  g_overlay = draw;
  g_present_requested = true;
}

void sdl_display_request_present() {
  g_present_requested = true;
}

void sdl_display_show_perf(bool shown, uint32_t (*idle_pct)(void)) {
  g_perf_shown = shown;
  g_idle_pct = idle_pct;
  g_present_requested = true;
}

bool sdl_display_perf_shown() {
  return g_perf_shown;
}

// The whole window, except on Android, whose window is the phone's screen: the
// picture is scaled to its height and centred, leaving the sides to the pad
// (android_vpad_ui.cxx), and in full screen, where it keeps its shape.
void sdl_display_game_rect(int& x, int& y, int& w, int& h) {
  x = 0;
  y = 0;
  SDL_GetRendererOutputSize(g_renderer, &w, &h);
#ifdef __ANDROID__
  if (g_h > 0 && h > 0) {
    const int gw = static_cast<int>(static_cast<int64_t>(g_w) * h / g_h);
    x = (w - gw) / 2;
    w = gw;
  }
#elif !defined(__EMSCRIPTEN__)
  if (SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN && g_h > 0) {
    const int full_w = w, full_h = h;
    if (static_cast<int64_t>(w) * g_h > static_cast<int64_t>(h) * g_w)
      w = static_cast<int>(static_cast<int64_t>(h) * g_w / g_h);
    else
      h = static_cast<int>(static_cast<int64_t>(w) * g_h / g_w);
    x = (full_w - w) / 2;
    y = (full_h - h) / 2;
  }
#endif
}
