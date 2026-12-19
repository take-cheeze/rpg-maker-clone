// FatFs's block device for the Maix Amigo's TF slot. The SD library's Sd2Card
// (maix_tf_sd.h) starts the card and writes; reads are done here, a whole
// block per SPI transfer and runs of blocks per command, behind a sector cache:
// FatFs walks a directory again for every name looked up, and a game folder
// holds hundreds of files.

#ifdef MAIX_WITH_SD

#include <Arduino.h>
#include <string.h>

#include "maix_tf_sd.h"

// clang-format off
#include <ff.h>  // before diskio.h, which needs its types
#include <diskio.h>
// clang-format on

namespace {

bool g_ready = false;
constexpr int kTries = 3;
constexpr uint8_t kCs = 26;
constexpr uint32_t kReadHz = 25000000;
constexpr uint32_t kTimeoutMs = 300;

// Single sectors only (directories, the FAT, file ends): direct-mapped.
constexpr uint32_t kCached = 512;
uint8_t g_cache[kCached][512];
LBA_t g_tag[kCached];  // sector + 1, or 0

uint8_t xfer(uint8_t v) {
  return maix_tf_spi().transfer(v);
}

bool wait_byte(uint8_t want) {
  const uint32_t t0 = millis();
  while (xfer(0xFF) != want)
    if (millis() - t0 > kTimeoutMs)
      return false;
  return true;
}

// Sends a command (CRC is off in SPI mode) and returns its R1 reply.
uint8_t command(uint8_t cmd, uint32_t arg) {
  if (cmd != 12)  // CMD12 interrupts a transfer: the card is not idle
    wait_byte(0xFF);
  uint8_t frame[6] = {
      static_cast<uint8_t>(0x40 | cmd), static_cast<uint8_t>(arg >> 24),
      static_cast<uint8_t>(arg >> 16),  static_cast<uint8_t>(arg >> 8),
      static_cast<uint8_t>(arg),        0xFF};
  uint8_t ignored[6];
  maix_tf_spi().transferBytes(frame, ignored, 6);
  if (cmd == 12)
    xfer(0xFF);  // a stuff byte
  uint8_t r = 0xFF;
  for (int i = 0; i < 16 && (r & 0x80); ++i)
    r = xfer(0xFF);
  return r;
}

bool data_block(uint8_t* out) {
  uint8_t token = 0xFF;
  const uint32_t t0 = millis();
  while ((token = xfer(0xFF)) == 0xFF)
    if (millis() - t0 > kTimeoutMs)
      return false;
  if (token != 0xFE)
    return false;
  static uint8_t ones[512];
  if (ones[0] != 0xFF)
    memset(ones, 0xFF, sizeof(ones));
  // In FIFO-sized pieces: one 512-byte transfer never returns.
  for (int at = 0; at < 512; at += 32)
    maix_tf_spi().transferBytes(ones, out + at, 32);
  xfer(0xFF);  // CRC
  xfer(0xFF);
  return true;
}

bool read_blocks(LBA_t sector, uint8_t* out, UINT count) {
  const uint32_t arg = maix_tf_card().type() == SD_CARD_TYPE_SDHC
                           ? static_cast<uint32_t>(sector)
                           : static_cast<uint32_t>(sector) << 9;
  maix_tf_spi().beginTransaction(SPISettings(kReadHz, MSBFIRST, SPI_MODE0));
  digitalWrite(kCs, LOW);
  bool ok = command(count > 1 ? 18 : 17, arg) == 0;
  for (UINT i = 0; ok && i < count; ++i)
    ok = data_block(out + i * 512);
  if (count > 1) {
    command(12, 0);
    ok = wait_byte(0xFF) && ok;
  }
  digitalWrite(kCs, HIGH);
  xfer(0xFF);
  maix_tf_spi().endTransaction();
  return ok;
}

}  // namespace

DSTATUS disk_status(BYTE) {
  return g_ready ? 0 : STA_NOINIT;
}

DSTATUS disk_initialize(BYTE) {
  // Chip-select 26. SPI_HALF_SPEED (4 MHz) is what SDClass::begin used.
  g_ready = maix_tf_card().init(SPI_HALF_SPEED, 26);
  if (!g_ready) {
    Serial.print("maix-sd: card init failed, error ");
    Serial.println(maix_tf_card().errorCode());
  }
  return disk_status(0);
}

DRESULT disk_read(BYTE, BYTE* buf, LBA_t sector, UINT count) {
  if (!g_ready)
    return RES_NOTRDY;
  const uint32_t slot = static_cast<uint32_t>(sector) % kCached;
  if (count == 1 && g_tag[slot] == sector + 1) {
    memcpy(buf, g_cache[slot], 512);
    return RES_OK;
  }
  for (int tries = 1; !read_blocks(sector, buf, count); ++tries) {
    Serial.print("maix-sd: read failed at block ");
    Serial.println(static_cast<uint32_t>(sector));
    if (tries == kTries)
      return RES_ERROR;
  }
  if (count == 1) {
    memcpy(g_cache[slot], buf, 512);
    g_tag[slot] = sector + 1;
  }
  return RES_OK;
}

DRESULT disk_write(BYTE, const BYTE* buf, LBA_t sector, UINT count) {
  if (!g_ready)
    return RES_NOTRDY;
  for (UINT i = 0; i < count; ++i) {
    g_tag[(sector + i) % kCached] = 0;
    int tries = 0;
    while (!maix_tf_card().writeBlock(sector + i, buf + i * 512)) {
      Serial.print("maix-sd: write failed at block ");
      Serial.println(static_cast<uint32_t>(sector + i));
      if (++tries == kTries)
        return RES_ERROR;
    }
  }
  return RES_OK;
}

DRESULT disk_ioctl(BYTE, BYTE cmd, void*) {
  // writeBlock waits for the card itself, so there is nothing to flush.
  return cmd == CTRL_SYNC ? RES_OK : RES_PARERR;
}

#endif  // MAIX_WITH_SD
