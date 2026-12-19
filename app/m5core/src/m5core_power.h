// Suspend and power off, from the buttons.
#pragma once

#include "driver/i2c_master.h"

// The bus the Face and the battery chip share (m5core_keys.cxx); null if it
// did not start.
i2c_master_bus_handle_t m5core_i2c_bus();

// Call once a frame. Holding Start (or both outer front buttons) suspends until
// a front button is pressed; holding Select powers off.
void m5core_power_poll();
// Releases what power off held through the reset; call before the screen
// starts.
void m5core_power_begin();
