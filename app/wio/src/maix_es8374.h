// The Maix Amigo's audio codec (ES8374, I2C1 address 0x10): slave to the K210's
// I2S0, MCLK at 256 times the sample rate.
#pragma once

#include <stdint.h>

// Sets the codec up for playback to the speaker. `volume` is 0..96 in steps of
// 1 dB, 96 being full. False when a register access fails.
bool maix_es8374_init(int volume);
