// The SDL window the desktop, browser and Android builds draw the game into
// (src/sdl_display.cxx).
#pragma once

#include <cstdint>

struct SDL_Renderer;
struct SDL_Window;
struct RgssOwnDisplay;

// Opens a `width` x `height` window shown at `zoom` times that size, with the
// renderer the SDL hints already set ask for, and the own compositor's display
// on it. Null, with the reason logged, when SDL cannot.
RgssOwnDisplay* sdl_display_create(int32_t width, int32_t height, int zoom);
// The game's resolution changes: the frame and texture follow, and the window
// keeps its zoom.
void sdl_display_set_resolution(int32_t width, int32_t height);
SDL_Window* sdl_display_window();

// Drawn over the game picture on every present, in window pixels; the game
// picture's place in the window is `x, y, w, h`. One hook: the Android pad, or
// the browser's frame-rate label.
typedef void (*SdlOverlayDraw)(SDL_Renderer* r, int x, int y, int w, int h);
void sdl_display_set_overlay(SdlOverlayDraw draw);
// Where the window's pixels show the game picture (Android letterboxes it).
void sdl_display_game_rect(int& x, int& y, int& w, int& h);
// The overlay changed: present again on the next event pump.
void sdl_display_request_present();
// Shows or hides the frame-rate label in the top-right corner. `idle_pct`,
// when given, is the port's own idle percentage for its CPU reading.
void sdl_display_show_perf(bool shown, uint32_t (*idle_pct)(void));
bool sdl_display_perf_shown();
