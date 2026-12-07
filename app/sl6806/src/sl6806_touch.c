// The P20 Player's CST816-family touch controller, bit-banged I2C on the two TWI1 pads (bank 1 pins 14/15; the SDA/SCL
// order is probed, the P20 answers with SDA on pin 15). Polled: the controller's INT line was never seen low under a
// finger from a payload, so a touch is read off register 0x00 instead.

#include "sl6806_touch.h"

#include <Arduino.h>

#include "sl6806_padctl.h"
#include "variant.h"

#define TP_RESET_PAD 0x000180F0u  // output, drive 3 (the vendor's word)
#define TP_PAD_A 0x00017618u      // bank 1 pin 14
#define TP_PAD_B 0x00017E18u      // bank 1 pin 15
#define PAD_WHICH(id) ((uint32_t)(id)&0x000FF800u)
#define PAD_RELEASED(id) (PAD_WHICH(id) | (1u << 4) | 8u)
#define TP_ADDR 0x15u
#define TP_REG_DATA 0x00u
#define TP_REG_CHIPID 0xA7u
#define HALF_US 5
#define STRETCH_US 2000

static uint32_t pad_sda = TP_PAD_A;
static uint32_t pad_scl = TP_PAD_B;
static int g_ok;

static void sda_low(void) {
  sl6806_pad_set_func(pad_sda, SL6806_PAD_FUNC_OUTPUT);
}
static void sda_release(void) {
  sl6806_pad_set_func(pad_sda, SL6806_PAD_FUNC_INPUT);
}
static void scl_low(void) {
  sl6806_pad_set_func(pad_scl, SL6806_PAD_FUNC_OUTPUT);
}
static int sda_read(void) {
  return sl6806_pad_read(pad_sda);
}
static void half(void) {
  delayMicroseconds(HALF_US);
}

// False when the clock stays held low past STRETCH_US: a stuck bus, not a slow chip.
static int scl_release(void) {
  sl6806_pad_set_func(pad_scl, SL6806_PAD_FUNC_INPUT);
  for (uint32_t waited = 0; sl6806_pad_read(pad_scl) == 0; ++waited) {
    if (waited >= STRETCH_US)
      return 0;
    delayMicroseconds(1);
  }
  return 1;
}

static void bus_init(void) {
  sl6806_pad_configure(PAD_RELEASED(pad_sda));
  sl6806_pad_configure(PAD_RELEASED(pad_scl));
  sl6806_pad_write(pad_sda, 0);
  sl6806_pad_write(pad_scl, 0);
}

static void bus_recover(void) {
  for (int i = 0; i < 9 && sda_read() == 0; i++) {
    scl_low();
    half();
    (void)scl_release();
    half();
  }
}

static void i2c_start(void) {
  sda_release();
  (void)scl_release();
  half();
  sda_low();
  half();
  scl_low();
  half();
}

static void i2c_stop(void) {
  sda_low();
  half();
  (void)scl_release();
  half();
  sda_release();
  half();
}

static int i2c_write(uint8_t byte) {
  for (int i = 7; i >= 0; i--) {
    if ((byte >> i) & 1)
      sda_release();
    else
      sda_low();
    half();
    if (!scl_release())
      return 0;
    half();
    scl_low();
  }
  sda_release();
  half();
  if (!scl_release())
    return 0;
  const int ack = sda_read() == 0;
  half();
  scl_low();
  return ack;
}

static uint8_t i2c_read(int ack) {
  uint8_t v = 0;
  sda_release();
  for (int i = 0; i < 8; i++) {
    half();
    if (!scl_release())
      return v;
    v = (uint8_t)((v << 1) | (sda_read() & 1));
    half();
    scl_low();
  }
  if (ack)
    sda_low();
  else
    sda_release();
  half();
  (void)scl_release();
  half();
  scl_low();
  sda_release();
  return v;
}

static int tp_read(uint8_t reg, uint8_t* buf, int n) {
  i2c_start();
  if (!i2c_write((uint8_t)(TP_ADDR << 1)) || !i2c_write(reg)) {
    i2c_stop();
    return 0;
  }
  i2c_start();
  if (!i2c_write((uint8_t)((TP_ADDR << 1) | 1))) {
    i2c_stop();
    return 0;
  }
  for (int i = 0; i < n; i++)
    buf[i] = i2c_read(i != n - 1);
  i2c_stop();
  return 1;
}

static int probe(uint8_t* id) {
  bus_init();
  bus_recover();
  return tp_read(TP_REG_CHIPID, id, 1);
}

int sl6806_touch_begin(uint8_t* chip_id) {
  sl6806_gpio_vendor_register(sl6806_padctl_vendor());
  sl6806_pad_configure(TP_RESET_PAD);
  // The vendor's reset pulse, run right before it reads the chip id.
  digitalWrite(PIN_TP_RESET, LOW);
  delay(10);
  digitalWrite(PIN_TP_RESET, HIGH);
  delay(50);
  uint8_t id = 0;
  g_ok = probe(&id);
  if (!g_ok) {
    pad_sda = TP_PAD_B;
    pad_scl = TP_PAD_A;
    g_ok = probe(&id);
  }
  if (chip_id)
    *chip_id = id;
  return g_ok;
}

int sl6806_touch_read(SL6806Touch* t) {
  uint8_t b[7];
  t->down = 0;
  if (!g_ok || !tp_read(TP_REG_DATA, b, 7))
    return 0;
  const unsigned event = b[3] >> 6;
  // Event 1 is lift-off; 0 (down) and 2 (contact) hold a finger.
  t->down = (b[2] & 0x0Fu) != 0 && event != 1;
  t->x = (int16_t)(((b[3] & 0x0Fu) << 8) | b[4]);
  t->y = (int16_t)(((b[5] & 0x0Fu) << 8) | b[6]);
  return 1;
}
