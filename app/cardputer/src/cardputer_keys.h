// The ADV keyboard: a TCA8418 matrix controller on I2C (the v1.1's GPIO matrix
// is not supported).
#pragma once

#include <stdint.h>

bool cardputer_keys_begin();
// Drains the controller's event FIFO; the keys held as a bitmask of (1ull <<
// WioKey).
uint64_t cardputer_keys_scan();
// Whether the controller answered at begin.
bool cardputer_keys_present();
