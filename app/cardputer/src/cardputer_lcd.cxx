#include "cardputer_lcd.h"

#include <string.h>

#include "cardputer_hw.h"
#include "driver/gpio.h"
#include "driver/spi_master.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#ifdef C5_TOUCH_LCD28
#include "c5_board.h"
#endif

namespace {

// The panel of the built-in screen has a bus of its own. The C5 has one SPI
// host to spare (the shared bus), and its panel is on that bus, so the host is
// never used there.
#ifdef C5_TOUCH_LCD28
constexpr spi_host_device_t kInternalHost = SPI2_HOST;
#else
constexpr spi_host_device_t kInternalHost = SPI3_HOST;
#endif

constexpr const char* kTag = "[Cardputer]";
constexpr int kMaxChunk = 320 * 16 * 2;  // one strip of the screen

spi_device_handle_t g_dev;
int g_dc = kLcdDc;
int g_xoff = 0;
int g_yoff = 0;
bool g_spi2_up = false;
spi_transaction_t g_queued;
bool g_in_flight = false;

struct Cmd {
  uint8_t cmd;
  uint8_t len;
  uint8_t data[4];
  uint8_t delay_ms;
};

void dc_cb(spi_transaction_t* t) {
  gpio_set_level(static_cast<gpio_num_t>(g_dc),
                 reinterpret_cast<uintptr_t>(t->user) ? 1 : 0);
}

void send(bool data, const void* buf, size_t len) {
  if (len == 0)
    return;
  cardputer_lcd_wait();
  spi_transaction_t t;
  memset(&t, 0, sizeof(t));
  t.length = len * 8;
  t.tx_buffer = buf;
  t.user = reinterpret_cast<void*>(static_cast<uintptr_t>(data));
  spi_device_polling_transmit(g_dev, &t);
}

void command(const Cmd& c) {
  send(false, &c.cmd, 1);
  send(true, c.data, c.len);
  if (c.delay_ms)
    vTaskDelay(pdMS_TO_TICKS(c.delay_ms));
}

// ST7789V2, 135x240 glass: MX|MV turns it landscape; its RAM window starts at
// column 40, row 53.
const Cmd kSt7789[] = {
    {0x01, 0, {}, 150},    // SWRESET
    {0x11, 0, {}, 120},    // SLPOUT
    {0x3A, 1, {0x55}, 0},  // COLMOD: RGB565
    {0x36, 1, {0x60}, 0},  // MADCTL: MX | MV
    {0x21, 0, {}, 0},      // INVON: the panel is wired inverted
    {0x13, 0, {}, 10},     // NORON
    {0x29, 0, {}, 20},     // DISPON
};

const Cmd kIli9341[] = {
    {0x01, 0, {}, 150},          // SWRESET
    {0x11, 0, {}, 120},          // SLPOUT
    {0x3A, 1, {0x55}, 0},        // COLMOD: RGB565
    {0x36, 1, {kExtMadctl}, 0},  // MADCTL (cardputer_hw.h)
    {0x13, 0, {}, 10},           // NORON
    {0x29, 0, {}, 20},           // DISPON
};

// The C5's ST7789 240x320 on the shared bus: the same window and pixels,
// landscape by kExtMadctl.
const Cmd kSt7789Ext[] = {
    {0x01, 0, {}, 150},          // SWRESET
    {0x11, 0, {}, 120},          // SLPOUT
    {0x3A, 1, {0x55}, 0},        // COLMOD: RGB565
    {0x36, 1, {kExtMadctl}, 0},  // MADCTL (cardputer_hw.h)
    {0x21, 0, {}, 0},            // INVON: the panel is wired inverted
    {0x13, 0, {}, 10},           // NORON
    {0x29, 0, {}, 20},           // DISPON
};

// The reset line: a GPIO, or the C5's IO expander (c5_board.h).
void set_reset(int rst, bool high) {
#ifdef C5_TOUCH_LCD28
  if (rst < 0) {
    c5_board_set_lcd_reset(high);
    return;
  }
#endif
  gpio_set_level(static_cast<gpio_num_t>(rst), high ? 1 : 0);
}

}  // namespace

bool cardputer_spi2_begin() {
  if (g_spi2_up)
    return true;
  spi_bus_config_t bus;
  memset(&bus, 0, sizeof(bus));
  bus.mosi_io_num = kSpiMosi;
  bus.miso_io_num = kSpiMiso;
  bus.sclk_io_num = kSpiSclk;
  bus.quadwp_io_num = -1;
  bus.quadhd_io_num = -1;
  bus.max_transfer_sz = kMaxChunk;
  g_spi2_up = spi_bus_initialize(SPI2_HOST, &bus, SPI_DMA_CH_AUTO) == ESP_OK;
  if (!g_spi2_up)
    ESP_LOGE(kTag, "spi2 bus did not start");
  return g_spi2_up;
}

bool cardputer_lcd_begin() {
  const bool ext = kScreen != LcdKind::kSt7789Internal;
  // The C5's reset and backlight are IO expander pins: no GPIO is configured
  // for them.
#ifdef C5_TOUCH_LCD28
  if (!c5_board_begin())
    return false;
#endif
  const int rst = ext ? kExtRst : kLcdRst;
  const int cs = ext ? kExtCs : kLcdCs;
  g_dc = ext ? kExtDc : kLcdDc;
  g_xoff = ext ? 0 : 40;
  g_yoff = ext ? 0 : 53;

  const int backlight = ext ? kExtBacklight : kLcdBacklight;
  // A pin of -1 (none) is masked out here; the shift is never negative.
  uint64_t outs = 1ULL << g_dc;
  if (rst >= 0)
    outs |= 1ULL << (rst & 63);
  if (backlight >= 0)
    outs |= 1ULL << (backlight & 63);
  gpio_config_t io;
  memset(&io, 0, sizeof(io));
  io.pin_bit_mask = outs;
  io.mode = GPIO_MODE_OUTPUT;
  gpio_config(&io);

  if (ext) {
    // The card shares the bus and is not selected until it mounts: a floating
    // CS would let it take the panel's bytes.
    gpio_set_direction(static_cast<gpio_num_t>(kSdCs), GPIO_MODE_OUTPUT);
    gpio_set_level(static_cast<gpio_num_t>(kSdCs), 1);
    if (!cardputer_spi2_begin())
      return false;
  } else {
    spi_bus_config_t bus;
    memset(&bus, 0, sizeof(bus));
    bus.mosi_io_num = kLcdMosi;
    bus.miso_io_num = -1;
    bus.sclk_io_num = kLcdSclk;
    bus.quadwp_io_num = -1;
    bus.quadhd_io_num = -1;
    bus.max_transfer_sz = kMaxChunk;
    if (spi_bus_initialize(kInternalHost, &bus, SPI_DMA_CH_AUTO) != ESP_OK)
      return false;
  }
  spi_device_interface_config_t dev;
  memset(&dev, 0, sizeof(dev));
  dev.clock_speed_hz = (ext ? kExtMhz : 40) * 1000 * 1000;
  dev.mode = 0;
  dev.spics_io_num = cs;
  // Nothing is read back, so the pins' round trip does not limit the clock.
  dev.flags = SPI_DEVICE_NO_DUMMY;
  dev.queue_size = 1;
  dev.pre_cb = dc_cb;
  if (spi_bus_add_device(ext ? SPI2_HOST : kInternalHost, &dev, &g_dev) !=
      ESP_OK)
    return false;

  set_reset(rst, false);
  vTaskDelay(pdMS_TO_TICKS(20));
  set_reset(rst, true);
  vTaskDelay(pdMS_TO_TICKS(120));
  if (kScreen == LcdKind::kSt7789Shared) {
    for (const Cmd& c : kSt7789Ext)
      command(c);
  } else if (ext) {
    for (const Cmd& c : kIli9341)
      command(c);
  } else {
    for (const Cmd& c : kSt7789)
      command(c);
  }
  if (backlight >= 0)
    gpio_set_level(static_cast<gpio_num_t>(backlight), 1);
#ifdef C5_TOUCH_LCD28
  c5_board_set_backlight(100);
#endif
  return true;
}

void cardputer_lcd_window(int x, int y, int w, int h) {
  const int x0 = x + g_xoff;
  const int x1 = x0 + w - 1;
  const int y0 = y + g_yoff;
  const int y1 = y0 + h - 1;
  const uint8_t ca[4] = {
      static_cast<uint8_t>(x0 >> 8), static_cast<uint8_t>(x0),
      static_cast<uint8_t>(x1 >> 8), static_cast<uint8_t>(x1)};
  const uint8_t ra[4] = {
      static_cast<uint8_t>(y0 >> 8), static_cast<uint8_t>(y0),
      static_cast<uint8_t>(y1 >> 8), static_cast<uint8_t>(y1)};
  const uint8_t caset = 0x2A, raset = 0x2B, ramwr = 0x2C;
  send(false, &caset, 1);
  send(true, ca, 4);
  send(false, &raset, 1);
  send(true, ra, 4);
  send(false, &ramwr, 1);
}

void cardputer_lcd_write(const uint16_t* swapped, size_t count) {
  const uint8_t* p = reinterpret_cast<const uint8_t*>(swapped);
  size_t bytes = count * 2;
  while (bytes) {
    const size_t n = bytes < kMaxChunk ? bytes : kMaxChunk;
    send(true, p, n);
    p += n;
    bytes -= n;
  }
}

void cardputer_lcd_queue(const uint16_t* swapped, size_t count) {
  cardputer_lcd_wait();
  memset(&g_queued, 0, sizeof(g_queued));
  g_queued.length = count * 16;
  g_queued.tx_buffer = swapped;
  g_queued.user = reinterpret_cast<void*>(static_cast<uintptr_t>(true));
  const esp_err_t err = spi_device_queue_trans(g_dev, &g_queued, portMAX_DELAY);
  if (err == ESP_OK)
    g_in_flight = true;
  else
    ESP_LOGE(kTag, "lcd: %s", esp_err_to_name(err));
}

void cardputer_lcd_wait() {
  if (!g_in_flight)
    return;
  spi_transaction_t* done = nullptr;
  const esp_err_t err =
      spi_device_get_trans_result(g_dev, &done, portMAX_DELAY);
  if (err != ESP_OK)
    ESP_LOGE(kTag, "lcd: %s", esp_err_to_name(err));
  g_in_flight = false;
}

void cardputer_lcd_sleep(bool on) {
  if (on) {
    command({0x28, 0, {}, 0});  // DISPOFF
    command({0x10, 0, {}, 5});  // SLPIN
  } else {
    command({0x11, 0, {}, 120});  // SLPOUT
    command({0x29, 0, {}, 0});    // DISPON
  }
}
