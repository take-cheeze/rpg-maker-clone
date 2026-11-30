#pragma once

#include <cstdint>

struct RgssOwnDisplay;

// Create a display that renders each frame to the terminal using the
// DEC sixel graphics protocol instead of opening a desktop window.  This lets
// the games be played inside any sixel-capable terminal (xterm -ti vt340,
// mlterm, foot, wezterm, Windows Terminal, ...).
//
// `hor_res`/`ver_res` are the logical game resolution.  `scale` upscales the
// emitted image by an integer nearest-neighbour factor so pixel-art is legible
// in a terminal.
//
// The shared terminal backend (see terminal.hxx) also puts the controlling
// terminal into raw mode and the alternate screen buffer, restored on exit; use
// terminal_poll() to forward keyboard input to RGSS::Input.
RgssOwnDisplay* sixel_display_create(int32_t hor_res,
                                     int32_t ver_res,
                                     int scale);
