// Maix Amigo input (PlatformIO side): the case's gamepad, its three edge keys
// and the touch panel, scanned into one bitmask and forwarded to RGSS::Input on
// each change (lib.cxx's input_poll calls rgss_maix_poll under MAIX_BUILD).
//
// The pad (GD32F150 at 0x4A) and the touch controller (FT6X36 at 0x38) are on
// I2C1, with the audio codec (maix_audio.cxx, core 0 only). They are read
// through the controller's registers: Arduino's Wire fails reads from the pad
// and leaves the bus stuck until a power cycle, and the SDK's i2c_recv_data
// waits forever for a device that says nothing.

#include "maix.hxx"
#include "maix_gamepad_layout.h"

#include <Arduino.h>
#include <fpioa.h>
#include <i2c.h>

#include <mruby.h>
#include <mruby/class.h>
#include <mruby/value.h>

extern volatile i2c_t* const i2c[I2C_MAX_NUM];

namespace {

constexpr int kSdaPin = 27;
constexpr int kSclPin = 24;
// The pad manages 400 kHz; 100 kHz is less upset by the speaker's amplifier.
constexpr uint32_t kI2cHz = 100000;
constexpr uint32_t kReadMs = 5;
constexpr uint8_t kPadAddr = 0x4A;
constexpr uint8_t kTouchAddr = 0x38;
constexpr uint8_t kRegTouches = 0x02;

// A device on I2C1; one that stops answering is asked only now and then, so it
// costs a frame the timeout once a second at most.
struct Device {
  uint8_t addr;
  const char* name;
  uint8_t failures;
  uint32_t retry_at;
};
Device g_pad = {kPadAddr, "gamepad", 0, 0};
Device g_touch = {kTouchAddr, "touch", 0, 0};

bool g_i2c_ready = false;

// A device that lost a clock mid-byte holds SDA low and blocks everyone until
// it is clocked out: nine pulses and a STOP by hand, the pins back as GPIOs.
void i2c_recover() {
  pinMode(kSdaPin, INPUT_PULLUP);
  pinMode(kSclPin, INPUT_PULLUP);
  delayMicroseconds(10);
  if (digitalRead(kSdaPin) == LOW || digitalRead(kSclPin) == LOW) {
    Serial.printf("maix-input: I2C stuck (SDA %d, SCL %d), recovering\n",
                  digitalRead(kSdaPin), digitalRead(kSclPin));
  }
  for (int i = 0; i < 9; ++i) {
    pinMode(kSclPin, OUTPUT);
    digitalWrite(kSclPin, LOW);
    delayMicroseconds(5);
    pinMode(kSclPin, INPUT_PULLUP);
    delayMicroseconds(5);
  }
  pinMode(kSdaPin, OUTPUT);
  digitalWrite(kSdaPin, LOW);
  delayMicroseconds(5);
  pinMode(kSdaPin, INPUT_PULLUP);
  delayMicroseconds(5);
  fpioa_set_function(kSclPin, FUNC_I2C1_SCLK);
  fpioa_set_function(kSdaPin, FUNC_I2C1_SDA);
  g_i2c_ready = false;
}

// Points the controller at `addr`, which needs it idle and disabled.
void i2c_target(uint8_t addr) {
  if (!g_i2c_ready) {
    i2c_init(I2C_DEVICE_1, addr, 7, kI2cHz);
    g_i2c_ready = true;
    return;
  }
  volatile i2c_t* a = i2c[I2C_DEVICE_1];
  const uint32_t t0 = millis();
  while ((a->status & I2C_STATUS_ACTIVITY) && millis() - t0 < kReadMs) {
  }
  a->enable = 0;
  a->tar = I2C_TAR_ADDRESS(addr);
  a->enable = I2C_ENABLE_ENABLE;
}

// Writes the register number when `reg` is given, then reads `n` bytes.
bool i2c_read(Device* d, const uint8_t* reg, uint8_t* out, int n) {
  if (d->failures >= 3 && static_cast<int32_t>(millis() - d->retry_at) < 0)
    return false;
  i2c_target(d->addr);
  volatile i2c_t* a = i2c[I2C_DEVICE_1];
  (void)a->clr_tx_abrt;
  // At most the FIFO's 8: a controller (or Renode's stand-in) that keeps
  // reporting data must not hang the frame.
  for (int i = 0; i < 8 && a->rxflr; ++i)
    (void)a->data_cmd;
  if (reg)
    a->data_cmd = I2C_DATA_CMD_DATA(*reg);
  int asked = 0, got = 0;
  const uint32_t t0 = millis();
  while (got < n) {
    while (a->rxflr && got < n)
      out[got++] = a->data_cmd;
    while (asked < n && a->txflr < 8) {
      a->data_cmd = I2C_DATA_CMD_CMD;
      ++asked;
    }
    if (a->tx_abrt_source != 0 || millis() - t0 > kReadMs) {
      if (d->failures == 0) {
        Serial.print("maix-input: no answer from the ");
        Serial.println(d->name);
      }
      if (d->failures < 3)
        ++d->failures;
      d->retry_at = millis() + 1000;
      i2c_recover();
      return false;
    }
  }
  d->failures = 0;
  return true;
}

// Writes `n` bytes as one transaction.
bool i2c_write(Device* d, const uint8_t* bytes, int n) {
  i2c_target(d->addr);
  volatile i2c_t* a = i2c[I2C_DEVICE_1];
  (void)a->clr_tx_abrt;
  for (int i = 0; i < n; ++i)
    a->data_cmd = I2C_DATA_CMD_DATA(bytes[i]);
  const uint32_t t0 = millis();
  while (!(a->status & I2C_STATUS_TFE) || (a->status & I2C_STATUS_ACTIVITY)) {
    if (a->tx_abrt_source != 0 || millis() - t0 > kReadMs)
      break;
  }
  if (a->tx_abrt_source == 0 && millis() - t0 <= kReadMs)
    return true;
  i2c_recover();
  return false;
}

// The pad: a byte of buttons and a byte that is 252 unless X or Y is held.
uint32_t pad_keys() {
  uint8_t b[2];
  if (!i2c_read(&g_pad, nullptr, b, 2))
    return 0;
  // B, A, select, start, up, down, left, right from bit 0. RPG2000 uses
  // neither select nor start.
  constexpr int kBits[8] = {
      MAIX_INPUT_B,    MAIX_INPUT_C,    -1, -1, MAIX_INPUT_UP, MAIX_INPUT_DOWN,
      MAIX_INPUT_LEFT, MAIX_INPUT_RIGHT};
  uint32_t keys = 0;
  for (int i = 0; i < 8; ++i)
    if ((b[0] & (1 << i)) && kBits[i] >= 0)
      keys |= 1u << kBits[i];
  if (b[1] == 254)  // X
    keys |= 1u << MAIX_INPUT_B;
  if (b[1] == 253)  // Y
    keys |= 1u << MAIX_INPUT_A;
  return keys;
}

// The on-screen pad (maix_gamepad.cxx draws it) under the first touch point.
uint32_t touch_keys() {
  uint8_t b[5];  // count, XH, XL, YH, YL
  if (!i2c_read(&g_touch, &kRegTouches, b, 5) || (b[0] & 0x0F) == 0)
    return 0;
  const int16_t tx = static_cast<int16_t>(((b[1] & 0x0F) << 8) | b[2]);
  const int16_t ty = static_cast<int16_t>(((b[3] & 0x0F) << 8) | b[4]);
  int16_t x, y;
  using namespace maix_gamepad;
  TouchToPanel(tx, ty, &x, &y);
  if (InRect(x, y, kUp))
    return 1u << MAIX_INPUT_UP;
  if (InRect(x, y, kDown))
    return 1u << MAIX_INPUT_DOWN;
  if (InRect(x, y, kLeft))
    return 1u << MAIX_INPUT_LEFT;
  if (InRect(x, y, kRight))
    return 1u << MAIX_INPUT_RIGHT;
  if (InCircle(x, y, kConfirm))
    return 1u << MAIX_INPUT_C;
  if (InCircle(x, y, kCancel))
    return 1u << MAIX_INPUT_B;
  return 0;
}

// Touch state applied to RGSS::Input on the previous poll, so only
// transitions are forwarded.
uint64_t g_prev = 0;

void send_key(mrb_state* M, int key, bool press) {
  RClass* rgss = mrb_module_get(M, "RGSS");
  if (!rgss)
    return;
  RClass* input = mrb_module_get_under(M, rgss, "Input");
  if (!input)
    return;
  mrb_funcall(M, mrb_obj_value(input), press ? "press" : "release", 1,
              mrb_fixnum_value(key));
}

// The three keys on the case's edge, left to right, to ground when pressed. A
// key counts only once it has read released: Renode's unmodelled pins read low.
struct SideKey {
  uint8_t pin;
  int key;
};
constexpr SideKey kSideKeys[] = {{23, MAIX_INPUT_UP},
                                 {16, MAIX_INPUT_C},
                                 {20, MAIX_INPUT_DOWN}};
uint32_t g_released = 0;

uint32_t side_keys() {
  uint32_t bits = 0;
  for (const SideKey& k : kSideKeys) {
    if (digitalRead(k.pin) == HIGH)
      g_released |= 1u << k.key;
    else
      bits |= g_released & (1u << k.key);
  }
  return bits;
}

}  // namespace

// The codec is set up once, so a failure is retried by nothing: no back-off.
bool maix_i2c_write_reg(uint8_t addr, uint8_t reg, uint8_t value) {
  Device d = {addr, "codec", 0, 0};
  const uint8_t bytes[2] = {reg, value};
  return i2c_write(&d, bytes, 2);
}

bool maix_i2c_read_reg(uint8_t addr, uint8_t reg, uint8_t* value) {
  Device d = {addr, "codec", 0, 0};
  return i2c_read(&d, &reg, value, 1);
}

void maix_input_init(void) {
  i2c_recover();  // a reset does not reset the devices
  for (const SideKey& k : kSideKeys)
    pinMode(k.pin, INPUT_PULLUP);
}

uint32_t maix_input_scan(void) {
  return pad_keys() | touch_keys() | side_keys();
}

extern "C" void rgss_maix_poll(mrb_state* M) {
  const uint64_t cur = maix_input_scan();
  const uint64_t changed = cur ^ g_prev;
  if (changed) {
    for (int key = 0; key < MAIX_INPUT_KEY_COUNT; ++key) {
      const uint64_t bit = 1ull << key;
      if (changed & bit)
        send_key(M, key, (cur & bit) != 0);
    }
    g_prev = cur;
  }
}
