// Wio Terminal firmware: a temporary loader that writes files to the
// board's microSD card over the same USB-CDC serial connection used for
// flashing, for dev machines with no card reader to pull the card into.
// It plays no role in running a game and is not meant to stay flashed:
// run it, push files with scripts/wio/sd_upload.py, then reflash wio.
//
// Line protocol over Serial, one request at a time:
//   PING\n                 -> "PONG SD_OK\n" or "PONG SD_FAIL\n"
//   LIST <path>\n         -> one "D <name>" or "F <bytes> <name>" line per
//   entry,
//                             then "END\n" (or "ERR <reason>\n")
//   GET <path>\n          -> "OK <bytes>\n" then the file's raw bytes, or
//                             "ERR <reason>\n"
//   PUT <size> <path>\n    -> "OK\n" (every missing parent directory of
//                             <path> made), then the host sends <size> raw
//                             bytes in chunks of at most 4096, waiting for
//                             "+\n" after each one, then "DONE <written>\n";
//                             "ERR <reason>\n" ends the file early instead.
// The per-chunk reply is the flow control: the card can stall for seconds
// (FAT allocation), and the CDC receive buffer is far smaller than a file.
//
// <path> is absolute and UTF-8, and may hold spaces (it runs to the end of
// the line). It goes through the same UTF-16 FatFs build as the game
// (app/wio/wio_sd.py), so Japanese file names come out as the game reads them.

#include <Arduino.h>
#include <SPI.h>

#include <cstring>

#include "fatfs/ff.h"

// Seeed_sdcard_hal.cpp: registers the card as a FatFs drive, the drive number
// or 0xFF.
uint8_t sdcard_init(uint8_t cs, SPIClass* spi, int hz);

#ifndef WIO_SD_HZ
#define WIO_SD_HZ 4000000
#endif

namespace {

FATFS g_fs;
FIL g_file;
bool g_sd_ok = false;
uint8_t g_drive = 0;

// Reads one '\n'-terminated line (line does not include the '\n'). Blocks
// until a line arrives -- this loader has nothing else to do meanwhile.
String read_line() {
  String line;
  for (;;) {
    while (!Serial.available()) {
    }
    const char c = (char)Serial.read();
    if (c == '\n')
      return line;
    if (c != '\r')
      line += c;
  }
}

// "<drive>:" + the UTF-8 path as UTF-16, or false if it is not valid UTF-8
// or does not fit.
bool fat_path(const char* utf8, WCHAR* out, size_t cap) {
  size_t n = 0;
  auto put = [&](uint32_t u) {
    if (n + 1 >= cap)
      return false;
    out[n++] = static_cast<WCHAR>(u);
    return true;
  };
  if (!put('0' + g_drive) || !put(':'))
    return false;
  const unsigned char* s = reinterpret_cast<const unsigned char*>(utf8);
  while (*s) {
    uint32_t c = *s++;
    int more = c < 0x80             ? 0
               : (c & 0xE0) == 0xC0 ? 1
               : (c & 0xF0) == 0xE0 ? 2
               : (c & 0xF8) == 0xF0 ? 3
                                    : -1;
    if (more < 0)
      return false;
    if (more)
      c &= 0x3F >> more;
    for (; more > 0; --more) {
      if ((*s & 0xC0) != 0x80)
        return false;
      c = (c << 6) | (*s++ & 0x3F);
    }
    if (c >= 0x10000) {  // the long name stores a surrogate pair
      c -= 0x10000;
      if (!put(0xD800 | (c >> 10)) || !put(0xDC00 | (c & 0x3FF)))
        return false;
    } else if (!put(c)) {
      return false;
    }
  }
  out[n] = 0;
  return true;
}

// Makes every missing directory above the file `path` names.
bool make_parents(WCHAR* path) {
  // skip "N:/" so the root itself is never made
  for (WCHAR* p = path + 3; *p; ++p) {
    if (*p != '/')
      continue;
    *p = 0;
    const FRESULT r = f_mkdir(path);
    *p = '/';
    if (r != FR_OK && r != FR_EXIST)
      return false;
  }
  return true;
}

// The UTF-8 form of a UTF-16 name read from the card (surrogate pairs joined).
String utf8_of(const WCHAR* w) {
  String out;
  for (; *w; ++w) {
    uint32_t c = *w;
    if (c >= 0xD800 && c < 0xDC00 && w[1] >= 0xDC00 && w[1] < 0xE000) {
      c = 0x10000 + ((c - 0xD800) << 10) + (w[1] - 0xDC00);
      ++w;
    }
    if (c < 0x80) {
      out += static_cast<char>(c);
    } else if (c < 0x800) {
      out += static_cast<char>(0xC0 | (c >> 6));
      out += static_cast<char>(0x80 | (c & 0x3F));
    } else if (c < 0x10000) {
      out += static_cast<char>(0xE0 | (c >> 12));
      out += static_cast<char>(0x80 | ((c >> 6) & 0x3F));
      out += static_cast<char>(0x80 | (c & 0x3F));
    } else {
      out += static_cast<char>(0xF0 | (c >> 18));
      out += static_cast<char>(0x80 | ((c >> 12) & 0x3F));
      out += static_cast<char>(0x80 | ((c >> 6) & 0x3F));
      out += static_cast<char>(0x80 | (c & 0x3F));
    }
  }
  return out;
}

void handle_list(const String& rest) {
  if (rest.length() == 0 || rest[0] != '/') {
    Serial.println("ERR bad LIST");
    return;
  }
  if (!g_sd_ok) {
    Serial.println("ERR no SD");
    return;
  }
  static WCHAR path[256];
  if (!fat_path(rest.c_str(), path, sizeof(path) / sizeof(path[0]))) {
    Serial.println("ERR bad path");
    return;
  }
  DIR dir;
  FRESULT r = f_opendir(&dir, path);
  if (r != FR_OK) {
    Serial.print("ERR opendir failed ");
    Serial.println(static_cast<int>(r));
    return;
  }
  FILINFO info;
  for (;;) {
    r = f_readdir(&dir, &info);
    if (r != FR_OK || info.fname[0] == 0)
      break;
    const WCHAR* name = info.fname;
    if (info.fattrib & AM_DIR)
      Serial.print("D " + utf8_of(name) + "\n");
    else
      Serial.print(String("F ") + static_cast<unsigned long>(info.fsize) + " " +
                   utf8_of(name) + "\n");
  }
  f_closedir(&dir);
  if (r != FR_OK) {
    Serial.print("ERR readdir failed ");
    Serial.println(static_cast<int>(r));
    return;
  }
  Serial.println("END");
}

void handle_get(const String& rest) {
  if (rest.length() == 0 || rest[0] != '/') {
    Serial.println("ERR bad GET");
    return;
  }
  if (!g_sd_ok) {
    Serial.println("ERR no SD");
    return;
  }
  static WCHAR path[256];
  if (!fat_path(rest.c_str(), path, sizeof(path) / sizeof(path[0]))) {
    Serial.println("ERR bad path");
    return;
  }
  FRESULT r = f_open(&g_file, path, FA_READ);
  if (r != FR_OK) {
    Serial.print("ERR open failed ");
    Serial.println(static_cast<int>(r));
    return;
  }
  const uint32_t size = static_cast<uint32_t>(f_size(&g_file));
  Serial.print(String("OK ") + size + "\n");
  static uint8_t buf[4096];
  uint32_t left = size;
  while (left > 0) {
    UINT br = 0;
    const size_t chunk = left < sizeof(buf) ? left : sizeof(buf);
    r = f_read(&g_file, buf, static_cast<UINT>(chunk), &br);
    if (r != FR_OK || br != chunk) {
      f_close(&g_file);
      Serial.print("ERR read failed ");
      Serial.println(static_cast<int>(r));
      return;
    }
    Serial.write(buf, chunk);
    left -= static_cast<uint32_t>(chunk);
  }
  f_close(&g_file);
}

void handle_put(const String& rest) {
  const int sp = rest.indexOf(' ');
  if (sp <= 0 || sp + 1 >= static_cast<int>(rest.length()) ||
      rest[sp + 1] != '/') {
    Serial.println("ERR bad PUT");
    return;
  }
  const uint32_t size = static_cast<uint32_t>(rest.substring(0, sp).toInt());
  if (!g_sd_ok) {
    Serial.println("ERR no SD");
    return;
  }
  static WCHAR path[256];
  if (!fat_path(rest.c_str() + sp + 1, path, sizeof(path) / sizeof(path[0]))) {
    Serial.println("ERR bad path");
    return;
  }
  if (!make_parents(path)) {
    Serial.println("ERR mkdir failed");
    return;
  }
  FRESULT r = f_open(&g_file, path, FA_CREATE_ALWAYS | FA_WRITE);
  if (r != FR_OK) {
    Serial.print("ERR open failed ");
    Serial.println(static_cast<int>(r));
    return;
  }

  Serial.println("OK");

  static uint8_t buf[4096];
  uint32_t remaining = size;
  uint32_t written = 0;
  while (remaining > 0) {
    size_t chunk = remaining < sizeof(buf) ? remaining : sizeof(buf);
    // A short transfer that ends on a 64-byte USB packet boundary can stall
    // in the CDC receive path; it comes one byte short (sd_upload.py does the
    // same split).
    if (chunk < sizeof(buf) && chunk % 64 == 0)
      --chunk;
    const size_t got = Serial.readBytes(reinterpret_cast<char*>(buf), chunk);
    if (got != chunk) {
      f_close(&g_file);
      Serial.println("ERR short read");
      return;
    }
    UINT bw = 0;
    r = f_write(&g_file, buf, static_cast<UINT>(got), &bw);
    if (r != FR_OK || bw != got) {
      f_close(&g_file);
      Serial.print("ERR write failed ");
      Serial.println(static_cast<int>(r));
      return;
    }
    written += bw;
    remaining -= static_cast<uint32_t>(got);
    Serial.println("+");
  }
  r = f_close(&g_file);
  if (r != FR_OK) {
    Serial.print("ERR close failed ");
    Serial.println(static_cast<int>(r));
    return;
  }
  Serial.print(String("DONE ") + written + "\n");
}

}  // namespace

void setup(void) {
  Serial.begin(115200);
  Serial.setTimeout(5000);
  g_drive = sdcard_init(SDCARD_SS_PIN, &SDCARD_SPI, WIO_SD_HZ);
  if (g_drive == 0xFF)
    return;
  SDCARD_SPI.begin();
  const WCHAR drive[] = {static_cast<WCHAR>('0' + g_drive), ':', 0};
  g_sd_ok = f_mount(&g_fs, drive, 1) == FR_OK;
}

void loop(void) {
  const String line = read_line();
  if (line == "PING")
    Serial.println(g_sd_ok ? "PONG SD_OK" : "PONG SD_FAIL");
  else if (line.startsWith("PUT "))
    handle_put(line.substring(4));
  else if (line.startsWith("LIST "))
    handle_list(line.substring(5));
  else if (line.startsWith("GET "))
    handle_get(line.substring(4));
  else if (line.length() > 0)
    Serial.println("ERR unknown command");
}
