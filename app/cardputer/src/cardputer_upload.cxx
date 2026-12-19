// Line commands on the console, answered with one line each:
//   I             the card's size and what its first sector holds
//   F             format it (FAT32), erasing everything
//   S <path>      a file's size and CRC-32, "-" if there is none
//   P <n> <path>  write n bytes, sent in chunks of kChunk, each answered "K"
//   B <baud>      change the console's speed (no effect over USB)
//   Q             restart
// Paths are relative to the card's root.

#include "cardputer_upload.h"

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <mruby.h>

#include "cardputer_hw.h"
#include "cardputer_sd.h"
#include "esp_log.h"
#include "esp_rom_crc.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "sdkconfig.h"
#include "wio.hxx"

#ifdef CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG
#include "driver/usb_serial_jtag.h"
#else
#include "driver/uart.h"
#endif

namespace {

constexpr size_t kChunk = 4096;
constexpr uint32_t kHelloMs = 700;
constexpr uint32_t kByteMs = 5000;
uint8_t g_chunk[kChunk];

#ifdef CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG
bool port_begin() {
  usb_serial_jtag_driver_config_t c = USB_SERIAL_JTAG_DRIVER_CONFIG_DEFAULT();
  c.rx_buffer_size = 2 * kChunk;
  return usb_serial_jtag_driver_install(&c) == ESP_OK;
}
void port_end() {
  usb_serial_jtag_driver_uninstall();
}
int port_read(void* buf, size_t n, uint32_t ms) {
  return usb_serial_jtag_read_bytes(buf, n, pdMS_TO_TICKS(ms));
}
void port_write(const char* s, size_t n) {
  usb_serial_jtag_write_bytes(s, n, pdMS_TO_TICKS(1000));
}
void port_baud(uint32_t) {}
#else
bool port_begin() {
  return uart_driver_install(UART_NUM_0, 2 * kChunk, 0, 0, nullptr, 0) ==
         ESP_OK;
}
void port_end() {
  uart_driver_delete(UART_NUM_0);
}
int port_read(void* buf, size_t n, uint32_t ms) {
  return uart_read_bytes(UART_NUM_0, buf, n, pdMS_TO_TICKS(ms));
}
void port_write(const char* s, size_t n) {
  uart_write_bytes(UART_NUM_0, s, n);
}
void port_baud(uint32_t baud) {
  uart_wait_tx_done(UART_NUM_0, pdMS_TO_TICKS(1000));
  uart_set_baudrate(UART_NUM_0, baud);
}
#endif

// Replies start with "> " so the host can pick them out of the boot log.
void reply(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
void reply(const char* fmt, ...) {
  char line[200] = "> ";
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(line + 2, sizeof(line) - 3, fmt, ap);
  va_end(ap);
  strcat(line, "\n");
  port_write(line, strlen(line));
}

bool read_line(char* out, size_t cap, uint32_t ms) {
  size_t n = 0;
  for (;;) {
    char c;
    if (port_read(&c, 1, ms) != 1)
      return false;
    if (c == '\n') {
      out[n] = 0;
      return true;
    }
    if (c != '\r' && n + 1 < cap)
      out[n++] = c;
  }
}

bool card_path(const char* rel, char* out, size_t cap) {
  return !strstr(rel, "..") &&
         snprintf(out, cap, "%s/%s", kCardMount, rel) < static_cast<int>(cap);
}

void make_parents(char* path) {
  for (char* p = strchr(path + strlen(kCardMount) + 1, '/'); p;
       p = strchr(p + 1, '/')) {
    *p = 0;
    if (mkdir(path, 0777) != 0 && errno != EEXIST)
      reply("warn mkdir %s: %s", path, strerror(errno));
    *p = '/';
  }
}

void size_of(const char* rel) {
  char full[256];
  const int fd = card_path(rel, full, sizeof(full)) && cardputer_card_mount()
                     ? open(full, O_RDONLY)
                     : -1;
  if (fd < 0) {
    reply("-");
    return;
  }
  uint32_t crc = 0;
  size_t size = 0;
  for (;;) {
    const int n = read(fd, g_chunk, kChunk);
    if (n <= 0)
      break;
    crc = esp_rom_crc32_le(crc, g_chunk, n);
    size += n;
  }
  close(fd);
  reply("%u %08x", static_cast<unsigned>(size), static_cast<unsigned>(crc));
}

void put(size_t size, const char* rel) {
  char full[256];
  if (!card_path(rel, full, sizeof(full)) || !cardputer_card_mount()) {
    reply("error no card");
    return;
  }
  make_parents(full);
  // The card has no clock to date the change with: convert the pictures again.
  if (strncmp(rel, "rpg2k/Sound/", 12) != 0 &&
      strncmp(rel, "rpg2k/Music/", 12) != 0 &&
      strcmp(rel, "rpg2k/wio_bitmaps.bin") != 0)
    unlink(CARD_GAME_DIR "/wio_bitmaps.bin");
  const int fd = open(full, O_WRONLY | O_CREAT | O_TRUNC, 0666);
  if (fd < 0) {
    reply("error open: %s", strerror(errno));
    return;
  }
  reply("go");
  uint32_t crc = 0;
  bool ok = true;
  for (size_t left = size; left;) {
    const size_t want = left < kChunk ? left : kChunk;
    for (size_t got = 0; got < want;) {
      const int n = port_read(g_chunk + got, want - got, kByteMs);
      if (n <= 0) {
        close(fd);
        reply("error timeout");
        return;
      }
      got += n;
    }
    ok = ok && write(fd, g_chunk, want) == static_cast<ssize_t>(want);
    crc = esp_rom_crc32_le(crc, g_chunk, want);
    left -= want;
    reply("K");
  }
  ok = close(fd) == 0 && ok;
  if (ok)
    reply("ok %08x", static_cast<unsigned>(crc));
  else
    reply("error write: %s", strerror(errno));
}

void serve() {
  wio_display_text(160, 130, 0xFFFF, 320, "USB upload mode");
  reply("ready");
  char line[320];
  for (;;) {
    if (!read_line(line, sizeof(line), 60 * 1000))
      break;
    if (strcmp(line, "I") == 0) {
      char text[160];
      cardputer_card_describe(text, sizeof(text));
      reply("%s", text);
    } else if (strcmp(line, "F") == 0) {
      wio_display_text(160, 144, 0xFFFF, 320, "formatting");
      reply(cardputer_card_format() ? "ok" : "error format failed");
    } else if (strncmp(line, "S ", 2) == 0) {
      size_of(line + 2);
    } else if (strncmp(line, "P ", 2) == 0) {
      char* rel = nullptr;
      const size_t size = strtoul(line + 2, &rel, 10);
      if (rel && *rel == ' ') {
        wio_display_text(160, 144, 0xFFFF, 320, rel + 1);
        put(size, rel + 1);
      }
    } else if (strncmp(line, "B ", 2) == 0) {
      reply("ok");
      port_baud(strtoul(line + 2, nullptr, 10));
    } else if (strcmp(line, "Q") == 0) {
      break;
    }
  }
  reply("bye");
  vTaskDelay(pdMS_TO_TICKS(200));
  esp_restart();
}

}  // namespace

void cardputer_upload_poll() {
  if (!port_begin()) {
    ESP_LOGE("[Cardputer]", "upload: the console driver did not start");
    return;
  }
  char line[16];
  const TickType_t until = xTaskGetTickCount() + pdMS_TO_TICKS(kHelloMs);
  while (xTaskGetTickCount() < until)
    if (read_line(line, sizeof(line), 100) && strcmp(line, "UPL?") == 0) {
      esp_log_level_set("*", ESP_LOG_NONE);
      serve();
    }
  port_end();
}
