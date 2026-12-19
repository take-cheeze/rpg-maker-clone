// FatFs's block device for the Maix Amigo's TF slot: single 512-byte blocks
// through the SD library's Sd2Card (maix_tf_sd.h).

#ifdef MAIX_WITH_SD

#include <Arduino.h>

#include "maix_tf_sd.h"

// clang-format off
#include <ff.h>  // before diskio.h, which needs its types
#include <diskio.h>
// clang-format on

namespace {

bool g_ready = false;
constexpr int kTries = 3;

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
  for (UINT i = 0; i < count; ++i) {
    int tries = 0;
    while (!maix_tf_card().readBlock(sector + i, buf + i * 512)) {
      Serial.print("maix-sd: read failed at block ");
      Serial.println(static_cast<uint32_t>(sector + i));
      if (++tries == kTries)
        return RES_ERROR;
    }
  }
  return RES_OK;
}

DRESULT disk_write(BYTE, const BYTE* buf, LBA_t sector, UINT count) {
  if (!g_ready)
    return RES_NOTRDY;
  for (UINT i = 0; i < count; ++i) {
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
