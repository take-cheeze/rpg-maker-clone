// stdout and stderr on the board: the USB serial port, where the [Wio], [QSPI],
// [RPG2k] and [RGSS] log lines go. Bytes written while no host has the port
// open are dropped (Serial_::write), so a board with no computer attached runs
// as fast as one with.

#include <Arduino.h>

#include "wio_game.h"
#include "wio_game_rom.h"

// SERIAL_LOG: scripts/wio/renode_play.bash hooks this to collect the log.
__attribute__((noinline)) void wio_log_write(const char* text, size_t len) {
  Serial.write(reinterpret_cast<const uint8_t*>(text), len);
}

extern "C" {

// The seeed core links with --wrap=_write and its own __wrap__write drops the
// bytes; this one is linked first.
int __wrap__write(int fd, const char* buf, int len) {
  if (fd == 1 || fd == 2) {
    wio_log_write(buf, static_cast<size_t>(len));
    return len;
  }
  return wio_game_file_write(fd, buf, len);
}

}  // extern "C"
