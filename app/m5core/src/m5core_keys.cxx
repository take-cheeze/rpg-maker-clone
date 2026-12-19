// The M5Stack Core's buttons behind cardputer_keys.h: a FACES Gamepad Face
// (I2C 0x08, one active-low byte) when attached, and the three front buttons.
// With no Face there is no D-pad: the front buttons are cancel, down, confirm.

#include <string.h>

#include "cardputer_hw.h"
#include "cardputer_keys.h"
#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_log.h"
#include "m5core_power.h"
#include "wio.hxx"

namespace {

constexpr const char* kTag = "[M5Core]";
constexpr gpio_num_t kButtons[3] = {GPIO_NUM_39, GPIO_NUM_38, GPIO_NUM_37};
constexpr uint8_t kFacesAddr = 0x08;
constexpr int kTimeoutMs = 20;

i2c_master_bus_handle_t g_bus;
i2c_master_dev_handle_t g_dev;
bool g_faces = false;

uint64_t bit(int key) {
  return 1ull << key;
}

}  // namespace

bool cardputer_keys_begin() {
  gpio_config_t io;
  memset(&io, 0, sizeof(io));
  for (const gpio_num_t pin : kButtons)
    io.pin_bit_mask |= 1ULL << pin;
  io.mode = GPIO_MODE_INPUT;  // input-only pins, pulled up on the board
  gpio_config(&io);

  i2c_master_bus_config_t bc;
  memset(&bc, 0, sizeof(bc));
  bc.i2c_port = I2C_NUM_0;
  bc.sda_io_num = static_cast<gpio_num_t>(kI2cSda);
  bc.scl_io_num = static_cast<gpio_num_t>(kI2cScl);
  bc.clk_source = I2C_CLK_SRC_DEFAULT;
  bc.glitch_ignore_cnt = 7;
  bc.flags.enable_internal_pullup = true;
  if (i2c_new_master_bus(&bc, &g_bus) != ESP_OK) {
    ESP_LOGE(kTag, "i2c did not start");
    return true;
  }
  i2c_device_config_t dc;
  memset(&dc, 0, sizeof(dc));
  dc.dev_addr_length = I2C_ADDR_BIT_LEN_7;
  dc.device_address = kFacesAddr;
  dc.scl_speed_hz = 100000;
  g_faces = i2c_master_probe(g_bus, kFacesAddr, kTimeoutMs) == ESP_OK &&
            i2c_master_bus_add_device(g_bus, &dc, &g_dev) == ESP_OK;
  ESP_LOGI(kTag, "Gamepad Face: %s", g_faces ? "found" : "none");
  return true;
}

i2c_master_bus_handle_t m5core_i2c_bus() {
  return g_bus;
}

bool cardputer_keys_present() {
  return true;
}

uint64_t cardputer_keys_scan() {
  uint64_t mask = 0;
  uint8_t face = 0xFF;
  if (g_faces && i2c_master_receive(g_dev, &face, 1, kTimeoutMs) != ESP_OK) {
    ESP_LOGE(kTag, "Gamepad Face read failed");
    face = 0xFF;
  }
  // Up, down, left, right, A, B, select, start from bit 0.
  constexpr int kFaceKeys[8] = {WIO_INPUT_UP,    WIO_INPUT_DOWN, WIO_INPUT_LEFT,
                                WIO_INPUT_RIGHT, WIO_INPUT_C,    WIO_INPUT_B,
                                WIO_INPUT_N0,    WIO_INPUT_N1};
  for (int i = 0; i < 8; ++i)
    if (!(face & (1 << i)))
      mask |= bit(kFaceKeys[i]);
  constexpr int kFrontKeys[3] = {WIO_INPUT_B, WIO_INPUT_DOWN, WIO_INPUT_C};
  for (int i = 0; i < 3; ++i)
    if (!gpio_get_level(kButtons[i]))
      mask |= bit(kFrontKeys[i]);
  return mask;
}
