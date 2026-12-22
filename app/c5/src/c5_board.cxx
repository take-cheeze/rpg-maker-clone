#include "c5_board.h"

#include <string.h>

#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

namespace {

constexpr const char* kTag = "[C5]";
// The CH32V003 IO expander's registers (Board_IO.h in the Waveshare Arduino
// library).
constexpr uint8_t kExpanderAddr = 0x24;
constexpr uint8_t kRegMode = 0x02;
constexpr uint8_t kRegOutput = 0x03;
constexpr uint8_t kRegPwm = 0x05;
constexpr uint8_t kExioTouchRst = 0;
constexpr uint8_t kExioLcdRst = 1;
constexpr uint8_t kExioAmp = 3;  // low until the audio is up
// The CST3530's 32-bit register addresses (esp_lcd_touch_cst3530.c in the
// Waveshare demo).
constexpr uint8_t kTouchAddr = 0x58;
constexpr uint8_t kCodecAddr = 0x18;
// The ES8311's registers for a slave DAC on 16-bit I2S at 22050 Hz with BCLK
// (32 per frame) as its clock: the sequence and divider row of Espressif's
// esp_codec_dev es8311.c.
constexpr uint8_t kCodecInit[][2] = {
    {0x44, 0x08},
    {0x44, 0x08},
    {0x01, 0x30},
    {0x02, 0x00},
    {0x03, 0x10},
    {0x16, 0x24},
    {0x04, 0x10},
    {0x05, 0x00},
    {0x0B, 0x00},
    {0x0C, 0x00},
    {0x10, 0x1F},
    {0x11, 0x7F},
    {0x00, 0x80},
    {0x01, 0xBF},
    {0x06, 0x03},
    {0x13, 0x10},
    {0x1B, 0x0A},
    {0x1C, 0x6A},
    {0x44, 0x58},
    // the dividers: BCLK times 8 is the internal clock, 256 per sample
    {0x02, 0x18},
    {0x05, 0x00},
    {0x03, 0x10},
    {0x04, 0x10},
    {0x07, 0x00},
    {0x08, 0xFF},
    // I2S, 16 bits, then power up
    {0x09, 0x0C},
    {0x0A, 0x0C},
    {0x17, 0xBF},
    {0x0E, 0x02},
    {0x12, 0x00},
    {0x14, 0x1A},
    {0x0D, 0x01},
    {0x15, 0x40},
    {0x37, 0x08},
    {0x45, 0x00},
    // unmuted, -8 dB (0xBF is 0 dB, half a dB a step)
    {0x31, 0x00},
    {0x32, 0xAF}};
constexpr uint32_t kTouchDataReg = 0xD0070000;
constexpr uint32_t kTouchEndReadReg = 0xD00002AB;
constexpr int kBootGpio = 28;
constexpr int kTimeoutMs = 20;
constexpr uint32_t kBusHz = 400000;
// The panel is 240 wide and 320 high as made; the game's view is turned 90
// degrees.
constexpr int32_t kPanelW = 240;
constexpr int32_t kPanelH = 320;

i2c_master_dev_handle_t g_expander;
i2c_master_dev_handle_t g_touch;
i2c_master_dev_handle_t g_codec;
bool g_begun;
bool g_ok;
uint8_t g_output;

void put_be32(uint32_t v, uint8_t out[4]) {
  out[0] = static_cast<uint8_t>(v >> 24);
  out[1] = static_cast<uint8_t>(v >> 16);
  out[2] = static_cast<uint8_t>(v >> 8);
  out[3] = static_cast<uint8_t>(v);
}

bool expander_write(uint8_t reg, uint8_t value) {
  const uint8_t buf[2] = {reg, value};
  return i2c_master_transmit(g_expander, buf, 2, kTimeoutMs) == ESP_OK;
}

void set_exio(uint8_t pin, bool high) {
  g_output = high ? (g_output | (1u << pin)) : (g_output & ~(1u << pin));
  if (!expander_write(kRegOutput, g_output))
    ESP_LOGE(kTag, "IO expander did not take EXIO%u", pin);
}

i2c_master_dev_handle_t add_device(i2c_master_bus_handle_t bus, uint8_t addr) {
  i2c_device_config_t dc;
  memset(&dc, 0, sizeof(dc));
  dc.dev_addr_length = I2C_ADDR_BIT_LEN_7;
  dc.device_address = addr;
  dc.scl_speed_hz = kBusHz;
  i2c_master_dev_handle_t dev = nullptr;
  if (i2c_master_bus_add_device(bus, &dc, &dev) != ESP_OK)
    return nullptr;
  return dev;
}

}  // namespace

bool c5_board_begin() {
  if (g_begun)
    return g_ok;
  g_begun = true;

  i2c_master_bus_config_t bc;
  memset(&bc, 0, sizeof(bc));
  bc.i2c_port = I2C_NUM_0;
  bc.sda_io_num = GPIO_NUM_0;
  bc.scl_io_num = GPIO_NUM_1;
  bc.clk_source = I2C_CLK_SRC_DEFAULT;
  bc.glitch_ignore_cnt = 7;
  bc.flags.enable_internal_pullup = true;
  i2c_master_bus_handle_t bus = nullptr;
  if (i2c_new_master_bus(&bc, &bus) != ESP_OK) {
    ESP_LOGE(kTag, "I2C bus did not start");
    return false;
  }
  g_expander = add_device(bus, kExpanderAddr);
  g_touch = add_device(bus, kTouchAddr);
  g_codec = add_device(bus, kCodecAddr);
  if (!g_expander || !g_touch) {
    ESP_LOGE(kTag, "I2C devices did not attach");
    return false;
  }

  // Both resets released, the amplifier off, the backlight at 0 until the panel
  // is up.
  g_output = (1u << kExioTouchRst) | (1u << kExioLcdRst);
  const uint8_t mode =
      (1u << kExioTouchRst) | (1u << kExioLcdRst) | (1u << kExioAmp);
  g_ok = expander_write(kRegOutput, g_output) &&
         expander_write(kRegMode, mode) && expander_write(kRegPwm, 0);
  if (!g_ok) {
    ESP_LOGE(kTag, "IO expander at 0x%02x did not answer", kExpanderAddr);
    return false;
  }

  // The CST3530 is reset through EXIO0 (the timing of Board_Touch_Reset).
  set_exio(kExioTouchRst, false);
  vTaskDelay(pdMS_TO_TICKS(100));
  set_exio(kExioTouchRst, true);
  vTaskDelay(pdMS_TO_TICKS(500));

  gpio_config_t boot;
  memset(&boot, 0, sizeof(boot));
  boot.pin_bit_mask = 1ULL << kBootGpio;
  boot.mode = GPIO_MODE_INPUT;
  boot.pull_up_en = GPIO_PULLUP_ENABLE;
  if (gpio_config(&boot) != ESP_OK) {
    ESP_LOGE(kTag, "BOOT key did not configure");
    g_ok = false;
  }
  return g_ok;
}

void c5_board_set_lcd_reset(bool high) {
  set_exio(kExioLcdRst, high);
}

void c5_board_set_amp(bool on) {
  if (g_ok)
    set_exio(kExioAmp, on);
}

bool c5_board_codec_begin() {
  if (!g_ok || !g_codec)
    return false;
  for (const auto& r : kCodecInit)
    if (i2c_master_transmit(g_codec, r, 2, kTimeoutMs) != ESP_OK) {
      ESP_LOGE(kTag, "ES8311 did not take register 0x%02x", r[0]);
      return false;
    }
  return true;
}

void c5_board_set_backlight(uint8_t percent) {
  if (percent > 100)
    percent = 100;
  const uint8_t pwm = static_cast<uint8_t>(percent * 255 / 100);
  if (!expander_write(kRegPwm, pwm))
    ESP_LOGE(kTag, "backlight PWM not set");
}

bool c5_board_touch_read(int32_t* x, int32_t* y) {
  if (!g_ok)
    return false;
  // One burst: the 9 bytes that hold the first point, then the end-of-read
  // write the controller wants after each read.
  uint8_t addr[4];
  put_be32(kTouchDataReg, addr);
  uint8_t buf[9];
  if (i2c_master_transmit_receive(g_touch, addr, sizeof(addr), buf, sizeof(buf),
                                  kTimeoutMs) != ESP_OK) {
    ESP_LOGE(kTag, "touch read failed");
    return false;
  }
  put_be32(kTouchEndReadReg, addr);
  if (i2c_master_transmit(g_touch, addr, sizeof(addr), kTimeoutMs) != ESP_OK)
    ESP_LOGE(kTag, "touch end-of-read failed");
  // buf[3] holds the count, buf[8]'s high nibble the first point's validity
  // (the Waveshare driver's test).
  if ((buf[3] & 0x0F) == 0 || (buf[8] & 0xF0) == 0)
    return false;
  const int32_t px = ((buf[7] & 0x0F) << 8) + buf[4];
  const int32_t py = ((buf[7] & 0xF0) << 4) + buf[5];
  if (px >= kPanelW || py >= kPanelH)
    return false;
  // Landscape as the display is set (MX|MV, kExtMadctl): the portrait top edge
  // is the game view's left. Unverified on the board; flip the two terms if the
  // touch is mirrored.
  *x = py;
  *y = kPanelW - 1 - px;
  return true;
}

bool c5_board_boot_pressed() {
  // The pin is configured only by c5_board_begin.
  return g_ok && gpio_get_level(static_cast<gpio_num_t>(kBootGpio)) == 0;
}
