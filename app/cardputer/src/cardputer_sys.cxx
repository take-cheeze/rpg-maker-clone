// The runtime's clock, log, out-of-memory exit and the read-only test, over
// ESP-IDF.

#include <stdio.h>

#include <mruby.h>

#include "Arduino.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "sdkconfig.h"
#include "wio_game.h"

extern "C" {

uint32_t millis(void) {
  return static_cast<uint32_t>(esp_timer_get_time() / 1000);
}

uint32_t micros(void) {
  return static_cast<uint32_t>(esp_timer_get_time());
}

void delay(uint32_t ms) {
  vTaskDelay(pdMS_TO_TICKS(ms ? ms : 1));
}

void delayMicroseconds(uint32_t us) {
  const int64_t end = esp_timer_get_time() + us;
  while (esp_timer_get_time() < end) {
  }
}

#if !defined(M5CORE) && !defined(C5_TOUCH_LCD28)
// RGSS::Audio has no output yet: the speaker is an ES8311 on I2S, not a pin a
// square wave can drive.
void noTone(uint8_t) {}
void tone(uint8_t, unsigned int, unsigned long) {}
#endif

// Flash-mapped data (DROM) is read-only; the SRAM above it is not.
mrb_bool mrb_ro_data_p(const char* p) {
  const uintptr_t a = reinterpret_cast<uintptr_t>(p);
#ifdef CONFIG_IDF_TARGET_ESP32
  return a >= 0x3F400000u && a < 0x3F800000u;
#else
  return a >= 0x3C000000u && a < 0x3E000000u;
#endif
}

}  // extern "C"

void wio_log_write(const char* text, size_t len) {
  fwrite(text, 1, len, stderr);
}

void wio_game_out_of_memory(size_t bytes) {
  ESP_LOGE("[Cardputer]",
           "out of memory: operator new(%u), largest free block %u",
           static_cast<unsigned>(bytes),
           static_cast<unsigned>(
               heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL)));
  for (;;)
    vTaskDelay(pdMS_TO_TICKS(1000));
}
