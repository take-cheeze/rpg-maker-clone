// The unattended-run scenario shared by the Wio and SL6806 firmware
// (wio_scenario.cxx): /rpg2k/wio_scenario.txt on the card.
#pragma once

#include "wio_game.h"

// Reads the file into +opt+ and the run's limits. No file is a normal boot.
void wio_scenario_load(WioGameOptions& opt);
// Call once per finished frame (+frames+ counted from 0): writes a due
// screenshot and returns true once the frame count is reached, after deleting
// the file so the next boot is a normal one.
bool wio_scenario_frame(long frames);
