// The SDK's spi_receive_data_standard waits forever once its FIFO overflows,
// which an interrupt during a long read causes. Here a transfer never exceeds
// the FIFO, and it starts only after its command is queued.

#ifdef MAIX_WITH_SD

#include "maix_flash.h"

#include <atomic>

#include <spi.h>

namespace {

constexpr uint32_t kHz = 25000000;
constexpr size_t kFifo = 32;
// ssienr polls; a full transfer takes about 15 us.
constexpr uint32_t kSpins = 1000000;

std::atomic_flag g_lock = ATOMIC_FLAG_INIT;

// Sends `cmd` and reads `n` <= kFifo bytes (EEPROM read mode).
bool transfer(const uint8_t* cmd, int cmd_len, uint8_t* out, size_t n) {
  volatile spi_t* s = spi[SPI_DEVICE_3];
  // ctrlr0 bits 10-11 on SPI3: the transfer mode, 3 for EEPROM read.
  s->ctrlr0 = (s->ctrlr0 & ~(3u << 10)) | (3u << 10);
  s->ctrlr1 = n - 1;
  s->ssienr = 1;
  for (int i = 0; i < cmd_len; ++i)
    s->dr[0] = cmd[i];
  s->ser = 1u << SPI_CHIP_SELECT_0;
  uint32_t spins = 0;
  while (s->rxflr < n && ++spins < kSpins) {
  }
  const bool ok = spins < kSpins;
  for (size_t i = 0; ok && i < n; ++i)
    out[i] = s->dr[0];
  s->ser = 0;
  s->ssienr = 0;
  return ok;
}

bool locked(const uint8_t* cmd, int cmd_len, uint8_t* out, size_t n) {
  while (g_lock.test_and_set(std::memory_order_acquire)) {
  }
  const bool ok = transfer(cmd, cmd_len, out, n);
  g_lock.clear(std::memory_order_release);
  return ok;
}

}  // namespace

uint32_t maix_flash_init(void) {
  spi_init(SPI_DEVICE_3, SPI_WORK_MODE_0, SPI_FF_STANDARD, 8, 0);
  spi_set_clk_rate(SPI_DEVICE_3, kHz);
  const uint8_t cmd = 0x9F;  // JEDEC ID
  uint8_t id[3] = {0, 0, 0};
  if (!locked(&cmd, 1, id, 3))
    return 0;
  return static_cast<uint32_t>(id[0]) << 16 | id[1] << 8 | id[2];
}

bool maix_flash_read(uint32_t address, void* out, size_t n) {
  uint8_t* p = static_cast<uint8_t*>(out);
  while (n > 0) {
    const size_t part = n < kFifo ? n : kFifo;
    const uint8_t cmd[4] = {0x03, static_cast<uint8_t>(address >> 16),
                            static_cast<uint8_t>(address >> 8),
                            static_cast<uint8_t>(address)};
    if (!locked(cmd, 4, p, part))
      return false;
    address += part;
    p += part;
    n -= part;
  }
  return true;
}

#endif  // MAIX_WITH_SD
