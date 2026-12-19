// Maix Amigo firmware: a temporary loader that writes files to the board's
// microSD card over USB-CDC serial, for a dev machine with no card reader
// to pull the card into. Not part of the port's roadmap -- it plays no role
// in running a game -- and not meant to stay flashed: run it, push game
// data with scripts/maix/sd_upload.rb, then reflash maix_game_sd (or whatever
// firmware you actually want running).
//
// The protocol (paths are UTF-8 and may hold spaces):
//   PING                 -> "PONG SD_OK" or "PONG SD_FAIL"
//   STAT <path>          -> "SIZE <bytes>" or "NONE"
//   PUT2 <path> <size>   -> "OK", then <size> bytes, escaped (below), in
//                           pieces of kChunk decoded bytes, each but the last
//                           answered "CHUNK_OK", which the host waits for;
//                           then "DONE <written> <crc32 hex>" or "ERR <why>".
// The framework's UARTHS receive ISR drops 0x00 bytes
// (`if (data != 0)` in uarths_rec_callback), so the payload sends 0x00 as
// 01 01 and 0x01 as 01 02.
//
// Lives under app/wio/src/ only because platformio.ini sets a single,
// project-wide `src_dir` (see maix_amigo_main.cxx's own comment for why).

#include <Arduino.h>
#include <bsp.h>
#include <fcntl.h>
#include <sleep.h>

#include "maix_fs.h"

namespace {

// One SD write per piece; must match scripts/maix/sd_upload.rb's CHUNK_SIZE.
constexpr uint32_t kChunk = 2048;
uint8_t g_chunk[kChunk];
bool g_sd_ok = false;

int park_core1(void*) {
  for (;;)
    sleep(1000);
  return 0;
}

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

// -1 once the host is quiet past the serial timeout.
int read_byte() {
  char c;
  return Serial.readBytes(&c, 1) == 1 ? static_cast<uint8_t>(c) : -1;
}

// Fills g_chunk with n decoded bytes; false on a timeout or a bad escape.
bool read_chunk(uint32_t n) {
  for (uint32_t i = 0; i < n; ++i) {
    int c = read_byte();
    if (c == 1) {
      c = read_byte();
      c = c == 1 ? 0 : c == 2 ? 1 : -1;
    }
    if (c < 0)
      return false;
    g_chunk[i] = static_cast<uint8_t>(c);
  }
  return true;
}

uint32_t crc32_update(uint32_t crc, const uint8_t* data, uint32_t n) {
  for (uint32_t i = 0; i < n; ++i) {
    crc ^= data[i];
    for (int bit = 0; bit < 8; ++bit)
      crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
  }
  return crc;
}

// Drops the rest of an aborted payload, so it is not read as commands.
void drain() {
  Serial.setTimeout(500);
  while (read_byte() >= 0) {
  }
  Serial.setTimeout(5000);
}

void fail_put(const char* why, int err) {
  Serial.print(String("ERR ") + why + " " + err + "\n");
  drain();
}

void handle_put(const String& rest) {
  const int sp = rest.lastIndexOf(' ');
  if (sp < 0) {
    Serial.println("ERR bad PUT2");
    return;
  }
  const String path = rest.substring(0, sp);
  const uint32_t size = (uint32_t)rest.substring(sp + 1).toInt();
  if (!g_sd_ok) {
    Serial.println("ERR no SD");
    return;
  }

  int r = maix_fs_make_parents(path.c_str());
  if (r < 0) {
    Serial.print(String("ERR mkdir ") + r + "\n");
    return;
  }
  const int f = maix_fs_open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC);
  if (f < 0) {
    Serial.print(String("ERR open ") + f + "\n");
    return;
  }

  Serial.println("OK");

  uint32_t remaining = size;
  uint32_t written = 0;
  uint32_t crc = 0xFFFFFFFFu;
  while (remaining > 0) {
    const uint32_t n = remaining > kChunk ? kChunk : remaining;
    if (!read_chunk(n)) {
      maix_fs_close(f);
      fail_put("short read", 0);
      return;
    }
    crc = crc32_update(crc, g_chunk, n);
    const long put = maix_fs_write(f, g_chunk, n);
    if (put != static_cast<long>(n)) {
      maix_fs_close(f);
      fail_put("write", static_cast<int>(put));
      return;
    }
    written += n;
    remaining -= n;
    if (remaining > 0)
      Serial.println("CHUNK_OK");
  }
  r = maix_fs_close(f);
  if (r < 0)
    Serial.print(String("ERR close ") + r + "\n");
  else
    Serial.print(String("DONE ") + written + " " +
                 String(static_cast<unsigned long>(~crc), HEX) + "\n");
}

void handle_stat(const String& path) {
  uint32_t size = 0;
  bool is_dir = false;
  if (g_sd_ok && maix_fs_stat(path.c_str(), &size, &is_dir) == 0 && !is_dir)
    Serial.print(String("SIZE ") + size + "\n");
  else
    Serial.println("NONE");
}

}  // namespace

void setup(void) {
  // Higher than the console/game firmwares' 115200: this loader's only job is
  // bulk transfer. UARTHSClass::begin() programs the K210's UARTHS divider
  // directly from whatever rate is passed (uarths_config in the Kendryte
  // SDK), not a fixed table -- kflash's own upload already runs well above
  // 115200 on this same USB-serial bridge. Pair with a matching --baud on the
  // host side (scripts/maix/sd_upload.rb's default).
  Serial.begin(1500000);
  Serial.setTimeout(5000);
  // With core 1 left as the framework leaves it, the board froze at random.
  register_core1(park_core1, nullptr);
  g_sd_ok = maix_fs_mount() == 0;
  Serial.println(g_sd_ok ? "MAIX-UPLOADER READY SD_OK"
                         : "MAIX-UPLOADER READY SD_FAIL");
}

void loop(void) {
  const String line = read_line();
  if (line == "PING")
    Serial.println(g_sd_ok ? "PONG SD_OK" : "PONG SD_FAIL");
  else if (line.startsWith("PUT2 "))
    handle_put(line.substring(5));
  else if (line.startsWith("STAT "))
    handle_stat(line.substring(5));
  else if (line.length() > 0)
    Serial.println("ERR unknown command");
}
