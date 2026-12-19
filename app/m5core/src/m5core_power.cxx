// See m5core_power.h. Suspend is light sleep, which keeps the RAM and so the
// game; power off is deep sleep, which the battery chip then cuts.

#include "m5core_power.h"

#include <stdio.h>

#include "cardputer_hw.h"
#include "cardputer_keys.h"
#include "cardputer_lcd.h"
#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "driver/rtc_io.h"
#include "driver/uart.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "m5core_audio.h"
#include "wio.hxx"

namespace {

constexpr const char* kTag = "[M5Core]";
constexpr gpio_num_t kButtons[3] = {GPIO_NUM_39, GPIO_NUM_38, GPIO_NUM_37};
constexpr gpio_num_t kBacklight = static_cast<gpio_num_t>(kExtBacklight);
constexpr int64_t kSuspendUs = 1500 * 1000;
constexpr int64_t kOffUs = 3000 * 1000;
constexpr uint8_t kIp5306 = 0x75;

// The IP5306 turns its boost off under a light load, which would end a suspend
// on battery: keep it on, or let it go for power off.
void keep_boost(bool on) {
  i2c_master_dev_handle_t dev;
  i2c_device_config_t config = {};
  config.dev_addr_length = I2C_ADDR_BIT_LEN_7;
  config.device_address = kIp5306;
  config.scl_speed_hz = 100000;
  if (!m5core_i2c_bus() ||
      i2c_master_bus_add_device(m5core_i2c_bus(), &config, &dev) != ESP_OK) {
    ESP_LOGW(kTag, "power: no I2C for the battery chip");
    return;
  }
  uint8_t reg = 0, value = 0;
  esp_err_t err = i2c_master_transmit_receive(dev, &reg, 1, &value, 1, 50);
  if (err == ESP_OK) {
    const uint8_t out[2] = {
        reg, static_cast<uint8_t>(on ? value | 0x02 : value & ~0x02)};
    err = i2c_master_transmit(dev, out, sizeof(out), 50);
  }
  if (err != ESP_OK)
    ESP_LOGW(kTag, "power: the battery chip did not answer (%s)",
             esp_err_to_name(err));
  i2c_master_bus_rm_device(dev);
}

void wait_released() {
  while (cardputer_keys_scan())
    vTaskDelay(pdMS_TO_TICKS(20));
  vTaskDelay(pdMS_TO_TICKS(50));  // contact bounce
}

void quiet() {
  m5core_audio_pause();
  cardputer_lcd_sleep(true);
  gpio_set_level(kBacklight, 0);
  fflush(stdout);
  uart_wait_tx_idle_polling(UART_NUM_0);
}

void suspend() {
  ESP_LOGI(kTag, "suspend");
  keep_boost(true);
  quiet();
  wait_released();
  for (const gpio_num_t pin : kButtons)
    gpio_wakeup_enable(pin, GPIO_INTR_LOW_LEVEL);
  esp_sleep_enable_gpio_wakeup();
  const esp_err_t err = esp_light_sleep_start();
  if (err != ESP_OK)
    ESP_LOGE(kTag, "power: light sleep: %s", esp_err_to_name(err));
  for (const gpio_num_t pin : kButtons)
    gpio_wakeup_disable(pin);
  cardputer_lcd_sleep(false);
  gpio_set_level(kBacklight, 1);
  m5core_audio_resume();
  wait_released();  // the waking press is not the game's
  ESP_LOGI(kTag, "resumed");
}

[[noreturn]] void power_off() {
  ESP_LOGI(kTag, "power off");
  wio_display_text(160, 116, 0xFFFF, 320, "Power off");
  vTaskDelay(pdMS_TO_TICKS(1000));
  quiet();
  wait_released();
  keep_boost(false);
  rtc_gpio_init(kBacklight);
  rtc_gpio_set_direction(kBacklight, RTC_GPIO_MODE_OUTPUT_ONLY);
  rtc_gpio_set_level(kBacklight, 0);
  rtc_gpio_hold_en(kBacklight);
  // On USB power the chip stays fed: the left button starts it again.
  esp_sleep_enable_ext0_wakeup(kButtons[0], 0);
  esp_deep_sleep_start();
}

}  // namespace

void m5core_power_begin() {
  rtc_gpio_hold_dis(kBacklight);
  rtc_gpio_deinit(kBacklight);
}

void m5core_power_poll() {
  static int64_t start_since = 0, select_since = 0;
  const uint64_t keys = cardputer_keys_scan();
  const int64_t now = esp_timer_get_time();
  const uint64_t outer = (1ull << WIO_INPUT_B) | (1ull << WIO_INPUT_C);
  const bool start = (keys & (1ull << WIO_INPUT_N1)) ||
                     (!gpio_get_level(kButtons[0]) &&
                      !gpio_get_level(kButtons[2]) && (keys & outer) == outer);
  if (!start)
    start_since = 0;
  else if (!start_since)
    start_since = now;
  else if (now - start_since > kSuspendUs) {
    start_since = 0;
    suspend();
  }
  if (!(keys & (1ull << WIO_INPUT_N0)))
    select_since = 0;
  else if (!select_since)
    select_since = now;
  else if (now - select_since > kOffUs)
    power_off();
}
