#include "cardputer_keys.h"

#include <string.h>

#include "cardputer_hw.h"
#include "driver/i2c_master.h"
#include "esp_log.h"
#include "wio.hxx"

namespace {

constexpr const char* kTag = "[Cardputer]";
constexpr uint8_t kRegCfg = 0x01;
constexpr uint8_t kRegIntStat = 0x02;
constexpr uint8_t kRegKeyEventA = 0x04;
constexpr uint8_t kRegKpGpio1 = 0x1D;
constexpr uint8_t kRegKpGpio2 = 0x1E;
constexpr uint8_t kRegKpGpio3 = 0x1F;
constexpr int kFifoDepth = 10;
constexpr int kI2cTimeoutMs = 20;

i2c_master_dev_handle_t g_dev;
bool g_ok = false;
bool g_down[128];

bool write_reg(uint8_t reg, uint8_t value) {
  const uint8_t buf[2] = {reg, value};
  return i2c_master_transmit(g_dev, buf, 2, kI2cTimeoutMs) == ESP_OK;
}

bool read_reg(uint8_t reg, uint8_t* value) {
  return i2c_master_transmit_receive(g_dev, &reg, 1, value, 1, kI2cTimeoutMs) ==
         ESP_OK;
}

// The keys' TCA8418 event codes (row * 10 + column + 1), as AREA512's
// keyboard.cpp decodes them. The arrow legends are printed on ; , . / and need
// Fn to type them as arrows; a game wants them bare.
uint64_t bit_of(uint8_t code) {
  switch (code) {
    case 57:  // ;
    case 12:  // w
      return 1ull << WIO_INPUT_UP;
    case 58:  // .
    case 17:  // s
      return 1ull << WIO_INPUT_DOWN;
    case 54:  // ,
    case 13:  // a
      return 1ull << WIO_INPUT_LEFT;
    case 64:  // /
    case 23:  // d
      return 1ull << WIO_INPUT_RIGHT;
    case 67:  // Enter
    case 68:  // Space
    case 18:  // z
      return 1ull << WIO_INPUT_C;
    case 65:  // Backspace
    case 24:  // x
    case 1:   // `
      return 1ull << WIO_INPUT_B;
    case 7:  // Shift
      return 1ull << WIO_INPUT_A;
    case 51:
      return 1ull << WIO_INPUT_N0;
    case 5:
      return 1ull << WIO_INPUT_N1;
    case 11:
      return 1ull << WIO_INPUT_N2;
    case 15:
      return 1ull << WIO_INPUT_N3;
    case 21:
      return 1ull << WIO_INPUT_N4;
    case 25:
      return 1ull << WIO_INPUT_N5;
    case 31:
      return 1ull << WIO_INPUT_N6;
    case 35:
      return 1ull << WIO_INPUT_N7;
    case 41:
      return 1ull << WIO_INPUT_N8;
    case 45:
      return 1ull << WIO_INPUT_N9;
    case 61:
      return 1ull << WIO_INPUT_PLUS;  // =
    case 55:
      return 1ull << WIO_INPUT_MINUS;  // _
    default:
      return 0;
  }
}

}  // namespace

bool cardputer_keys_begin() {
  i2c_master_bus_config_t bc;
  memset(&bc, 0, sizeof(bc));
  bc.i2c_port = I2C_NUM_0;
  bc.sda_io_num = static_cast<gpio_num_t>(kI2cSda);
  bc.scl_io_num = static_cast<gpio_num_t>(kI2cScl);
  bc.clk_source = I2C_CLK_SRC_DEFAULT;
  bc.glitch_ignore_cnt = 7;
  bc.flags.enable_internal_pullup = true;
  i2c_master_bus_handle_t bus;
  if (i2c_new_master_bus(&bc, &bus) != ESP_OK)
    return false;
  i2c_device_config_t dc;
  memset(&dc, 0, sizeof(dc));
  dc.dev_addr_length = I2C_ADDR_BIT_LEN_7;
  dc.device_address = kTca8418Addr;
  dc.scl_speed_hz = 400000;
  if (i2c_master_bus_add_device(bus, &dc, &g_dev) != ESP_OK)
    return false;
  // Rows 0-7 and columns 0-9 are the key matrix; the interrupt pin is not used
  // (the game polls every frame).
  g_ok = write_reg(kRegKpGpio1, 0xFF) && write_reg(kRegKpGpio2, 0xFF) &&
         write_reg(kRegKpGpio3, 0x03) && write_reg(kRegCfg, 0x80 | 0x01) &&
         write_reg(kRegIntStat, 0xFF);
  for (int i = 0; g_ok && i < kFifoDepth + 4; ++i) {
    uint8_t event = 0;
    if (!read_reg(kRegKeyEventA, &event) || event == 0)
      break;
  }
  if (!g_ok)
    ESP_LOGE(kTag, "TCA8418 not answering at 0x%02x", kTca8418Addr);
  return g_ok;
}

bool cardputer_keys_present() {
  return g_ok;
}

uint64_t cardputer_keys_scan() {
  if (!g_ok)
    return 0;
  for (int i = 0; i < kFifoDepth; ++i) {
    uint8_t event = 0;
    if (!read_reg(kRegKeyEventA, &event)) {
      ESP_LOGE(kTag, "TCA8418 read failed");
      break;
    }
    if (event == 0)
      break;
    g_down[event & 0x7F] = (event & 0x80) != 0;
  }
  write_reg(kRegIntStat, 0xFF);
  uint64_t mask = 0;
  for (uint8_t code = 1; code < 80; ++code)
    if (g_down[code])
      mask |= bit_of(code);
  return mask;
}
