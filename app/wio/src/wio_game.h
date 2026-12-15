// The game loop both Wio game firmwares run: the real board's (env:wio,
// wio_game_main.cxx) and Renode's (env:wio_renode_game,
// wio_renode_game_main.cxx). It opens the VM, brings up the gems, points the
// engine at the game's files (the microSD card or the QSPI game image, with the
// QSPI image and file caches) and steps RPG2k#main_loop. What a firmware does
// with a failure is its own: each defines wio_game_out_of_memory.
#pragma once

#include <cstddef>
#include <cstdint>

#include "wio_image_cache.h"

struct mrb_state;

struct WioGameOptions {
  // Auto-select New Game on the title (a scripted run); the board waits for
  // the player.
  bool new_game = false;
  long preview_map = 0;
  long battle_troop = 0;
  bool battle_play = false;
  bool eager_db = false;
  bool eager_ce = false;
  // RELEASE_MAP_VIEW (wio_game.cxx): off only to compare frames with it
  bool release_map_view = true;
  // --rpg2k_view_test (src/main.cxx): a Picture name, empty for none
  const char* view_test = "";
  bool cache_ldb = WIO_FILE_CACHE_LDB != 0;
  // True runs the frames back to back; false paces them at 60 a second on
  // millis() (mruby-rgss/src/lib.cxx, gfx_update).
  bool no_render_wait = false;
  int gc_step = WIO_GC_STEP_RATIO;
  int gc_interval = WIO_GC_INTERVAL_RATIO;
  // Called right after mrb_open_core, before any gem (HEAPWALK).
  void (*opened)(mrb_state* M) = nullptr;
};

// mrb_open_core, the GC ratios, the gems and a full GC. nullptr when the VM
// could not be opened; otherwise the state, with M->exc set when a gem failed.
// *step names the step that failed.
mrb_state* wio_game_open(const WioGameOptions& opt, const char** step);
// The game files' caches and maps, the engine's constants and RPG2k.new. False
// with M->exc set when RPG2k.new raised.
bool wio_game_new(mrb_state* M, const WioGameOptions& opt, bool from_sd);
// One RPG2k#main_loop. False with M->exc set when it raised; a game that quit
// leaves an exit exception (wio_game_exited).
bool wio_game_frame(mrb_state* M);
bool wio_game_exited(mrb_state* M);
// Writes "Class: message" of M->exc into buf and clears it.
void wio_game_describe_exc(mrb_state* M, char* buf, size_t cap);
// The scene's class name into buf; true when it differs from the last call's.
bool wio_game_scene(mrb_state* M, char* buf, size_t cap);
// The name the last wio_game_scene saw ("" before the first), with no call
// into the game.
const char* wio_game_last_scene();
// A [Wio] line on stderr (the serial port, or Renode's log), formatted on the
// stack: safe when the heap is exhausted.
void wio_logf(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
// Where the log goes, defined by each firmware: the serial port
// (wio_serial_log.cxx) or Renode's log window (wio_renode_diag.cxx). Not
// write(2): that reaches the card's file writes too.
void wio_log_write(const char* text, size_t len);

// Defined by each firmware: operator new found no room even after a full GC.
[[noreturn]] void wio_game_out_of_memory(size_t bytes);
// Optional (weak): told of each C++ allocation (+bytes) and free (-bytes) of
// kWioGameBigNew bytes or more, the bitmaps' pixel buffers.
constexpr size_t kWioGameBigNew = 4096;
void wio_game_big_new(long bytes) __attribute__((weak));
