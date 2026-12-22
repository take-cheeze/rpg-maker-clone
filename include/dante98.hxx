// RPG Tsukuru Dante98 / Dante98 II games (PC-9801), run by OpenDT's engines
// (3rd/opendt) in a window of their own: they need no mruby. Desktop only.
#pragma once

#include <cstdint>
#include <string>

struct Dante98Options {
  std::string game_dir;
  // 0: the game's own 640x400.
  int window_width = 0, window_height = 0;
  int64_t timeout_ms = -1;
  // As the original run without arguments: Dante98 skips its opening, Dante98
  // II has its debug menu.
  bool test_play = false;
  bool no_wait = false;
  // Written with the last frame shown when the game ends, unless empty.
  std::string screenshot;
};

bool dante98_is_game(const std::string& game_dir);

// Plays the game until it ends or the window is closed; the process's status.
int dante98_run(const Dante98Options& options);
