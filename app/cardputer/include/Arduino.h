// The slice of the Arduino core that the Wio engine library
// (mruby-rgss/src/wio_audio.cxx, wio_input_bridge.cxx) includes, over ESP-IDF:
// no Arduino framework is linked.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t millis(void);
uint32_t micros(void);
void delay(uint32_t ms);
void delayMicroseconds(uint32_t us);
static inline void yield(void) {}

// The speaker is an I2S codec (ES8311), so the square-wave backend of
// wio_audio.cxx has no pin to drive (cardputer_audio.cxx).
#ifdef __cplusplus
void tone(uint8_t pin, unsigned int frequency, unsigned long duration = 0);
#else
void tone(uint8_t pin, unsigned int frequency, unsigned long duration);
#endif
void noTone(uint8_t pin);

#ifdef __cplusplus
}
#endif
