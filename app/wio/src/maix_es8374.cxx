// The register sequence of Sipeed's MaixPy driver (sipeed/MaixUI
// driver/es8374.py, the same as MaixPy-v1_scripts modules/others/es8374):
// ES8374(), setVoiceVolume(v), then start(ADC_DAC) as its sound.py does, with
// its defaults (I2S slave, standard format, 16 bit, MCLK/LRCK 256, MCLK/SCLK
// 4).

#ifdef MAIX_WITH_SD

#include "maix_es8374.h"

#include <Arduino.h>

#include "maix.hxx"

namespace {

constexpr uint8_t kAddr = 0x10;

// reg = (reg & keep) | set; with keep 0 the register is not read.
struct Op {
  uint8_t reg, keep, set;
};

constexpr Op W(uint8_t reg, uint8_t value) {
  return {reg, 0x00, value};
}
constexpr Op And(uint8_t reg, uint8_t mask) {
  return {reg, mask, 0x00};
}
constexpr Op Or(uint8_t reg, uint8_t bits) {
  return {reg, 0xFF, bits};
}
constexpr Op Put(uint8_t reg, uint8_t keep, uint8_t bits) {
  return {reg, keep, bits};
}

// clang-format off
constexpr Op kInit[] = {
    // stop(ADC_DAC): mute, then power the DAC, the speaker and the ADC down.
    Put(0x36, 0xDF, 0x20),
    Or(0x1A, 0x08), And(0x1A, 0xDF),
    W(0x1D, 0x12), W(0x1E, 0x20), Or(0x15, 0x20),
    Or(0x10, 0xC0), Or(0x21, 0xC0),
    // init_reg(): reset, clocks on, slave mode.
    W(0x00, 0x3F), W(0x00, 0x03), W(0x01, 0x7F), And(0x0F, 0x7F),
    // PLL registers, as the driver sets them.
    W(0x6F, 0xA0), W(0x72, 0x41), W(0x09, 0x01), W(0x0C, 0x08),
    W(0x0D, 0x13), W(0x0E, 0xE0), W(0x0A, 0x8A), W(0x0B, 0x08), W(0x09, 0x41),
    // i2sConfigClock: MCLK/SCLK 4, MCLK/LRCK 256.
    Put(0x0F, 0xE0, 0x04), W(0x06, 0x01), W(0x07, 0x00),
    W(0x24, 0x08), W(0x36, 0x00), W(0x12, 0x30), W(0x13, 0x20),
    // configI2SFormat(ADC), (DAC): standard I2S, 16 bit.
    And(0x10, 0xFC), Put(0x10, 0xE3, 0x0C),
    And(0x11, 0xFC), Put(0x11, 0xE3, 0x0C),
    W(0x21, 0x50), W(0x22, 0xFF), W(0x21, 0x14), W(0x22, 0x55),
    W(0x08, 0x21),  // class D divider
    W(0x00, 0x80),  // start
    W(0x25, 0x00), W(0x38, 0x00),
    W(0x14, 0x8A), W(0x15, 0x40), W(0x1A, 0xA0), W(0x1B, 0x19),
    W(0x1C, 0x90), W(0x1D, 0x01), W(0x1F, 0x00), W(0x1E, 0x20),
    W(0x28, 0x70), W(0x26, 0x4E), W(0x27, 0x10), W(0x29, 0x00),
    W(0x2B, 0x00), W(0x25, 0x00), W(0x38, 0x00), W(0x37, 0x30),
    W(0x6D, 0x60), W(0x71, 0x05), W(0x73, 0x70),
    // configDACOutput: the speaker mixer and driver.
    W(0x1D, 0x02), Or(0x1C, 0x80), W(0x1D, 0x02), W(0x1F, 0x00), W(0x1E, 0xA0),
    // configADCInput, setVoiceVolume(0).
    Put(0x21, 0xCF, 0x14), W(0x21, 0x24), W(0x38, 0xC0), W(0x37, 0x00),
    // setMICGain(18), setD2sePga, then 16 bit again.
    W(0x22, 0x66), Put(0x21, 0xFB, 0x04),
    And(0x10, 0xFC), And(0x10, 0xE3), And(0x11, 0xE3),
    And(0x11, 0xFC), And(0x10, 0xE3), And(0x11, 0xE3),
    And(0x10, 0xFC), And(0x10, 0xE3),
    Put(0x10, 0xE3, 0x0C), Put(0x11, 0xE3, 0x0C),
};

// After setVoiceVolume(v): start(ADC_DAC).
constexpr Op kStart[] = {
    And(0x21, 0x3F), And(0x10, 0x3F),
    Or(0x1A, 0x08), And(0x1A, 0xDF), W(0x1D, 0x12), W(0x1E, 0x20),
    And(0x15, 0xDF),
    Or(0x1A, 0x20), And(0x1A, 0xF7), W(0x1D, 0x02), W(0x1E, 0xA0),
    And(0x36, 0xDF),  // unmute
};
// clang-format on

bool apply(const Op& op) {
  uint8_t value = 0;
  if (op.keep && !maix_i2c_read_reg(kAddr, op.reg, &value))
    return false;
  for (int tries = 0; tries < 3; ++tries) {
    if (maix_i2c_write_reg(kAddr, op.reg, (value & op.keep) | op.set))
      return true;
    delay(2);
  }
  return false;
}

template <size_t N>
bool run(const Op (&ops)[N]) {
  for (const Op& op : ops) {
    if (!apply(op)) {
      Serial.printf("maix-audio: codec register 0x%02x failed\n", op.reg);
      return false;
    }
  }
  return true;
}

}  // namespace

bool maix_es8374_init(int volume) {
  volume = volume < 0 ? 0 : volume > 96 ? 96 : volume;
  if (!run(kInit) || !apply(W(0x38, 192 - volume * 2)) || !run(kStart))
    return false;
  // Read back, so a log shows the codec holds what was written.
  uint8_t dac = 0, spk = 0, mute = 0;
  maix_i2c_read_reg(kAddr, 0x38, &dac);
  maix_i2c_read_reg(kAddr, 0x1E, &spk);
  maix_i2c_read_reg(kAddr, 0x36, &mute);
  Serial.printf("maix-audio: codec regs 0x38=%02x 0x1e=%02x 0x36=%02x\n", dac,
                spk, mute);
  return true;
}

#endif  // MAIX_WITH_SD
