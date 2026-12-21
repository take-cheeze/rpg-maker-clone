// Is the Type-C port wired to the TXW81x USB 2.0 device controller? Switches
// the D+ pull-up on with no USB stack behind it and shows what the controller
// sees. D+/D- are the pads of PC6/PC7 (Left/Up), so those buttons double as a
// self test: holding both drives SE0, which the controller reports as a bus
// reset.
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <cstring>

namespace {

volatile uint32_t& reg32(uint32_t at) {
  return *reinterpret_cast<volatile uint32_t*>(at);
}

constexpr uint32_t kSysKey = 0x40020000, kSysCon1 = 0x40020008,
                   kClkCon2 = 0x4002004c, kPhyCfg0 = 0x400200e8,
                   kPhyCfg1 = 0x400200ec, kPhyCfg2 = 0x400200f0,
                   kPhyCfg3 = 0x400200f4, kPhyDbg0 = 0x400200f8,
                   kPhyDbg1 = 0x400200fc;
constexpr uint32_t kUnlockKey = 0x3fac87e4;
constexpr uint32_t kBit14to16 = 0xe000, kUsbClk = 1u << 18, kPhyRun = 1u << 18,
                   kSieRun = 1u << 29;

// GPIOC, read only.
constexpr uint32_t kPortCPull = 0x40020c10, kPortCIn = 0x40020c20;

// Mentor MUSB register layout, byte wide.
volatile uint8_t* const kUsb = reinterpret_cast<volatile uint8_t*>(0x400f0000);
constexpr int kFAddr = 0x00, kPower = 0x01, kIntrTxE = 0x06, kIntrUsb = 0x0a,
              kIntrUsbE = 0x0b, kFrame = 0x0c, kIndex = 0x0e, kCsr0 = 0x12,
              kCount0 = 0x18, kFifo0 = 0x20, kDevCtl = 0x60;
constexpr uint8_t kSoftConn = 0x40;

struct Saved {
  uint32_t clk2, con1, cfg0, cfg1, cfg2, cfg3;
} g_saved;

struct Seen {
  uint8_t intr, csr0;
  uint32_t resets, suspends, resumes, frame_changes, setups;
  uint16_t frame;
  uint8_t setup[8];
} g_seen;

bool g_on = false;

// One 10 px text row, cleared to the full width first.
void line(int row, uint16_t color, const char* text) {
  wio_display_text(160, 4 + row * 13, color, 320, text);
}

struct Text {
  char s[48];
  int n = 0;
  Text& str(const char* t) {
    while (*t && n < 47)
      s[n++] = *t++;
    s[n] = 0;
    return *this;
  }
  Text& hex(uint32_t v, int digits) {
    char t[9];
    for (int i = 0; i < digits; ++i)
      t[i] = "0123456789ABCDEF"[(v >> ((digits - 1 - i) * 4)) & 15];
    t[digits] = 0;
    return str(t);
  }
  Text& dec(uint32_t v) {
    char t[11];
    int i = 10;
    t[i] = 0;
    do {
      t[--i] = static_cast<char>('0' + v % 10);
      v /= 10;
    } while (v);
    return str(t + i);
  }
};

// Shown before the write it names, so a hang leaves the culprit on screen.
void step(const char* what) {
  line(1, 0xffe0, what);
  v99_lcd_present();
  v99_delay(500);
}

void settle() {
  for (volatile int i = 0; i < 64; i = i + 1) {
  }
}

// Other tasks lock system control again after their own writes, so each write
// unlocks with interrupts off.
void set_bits(uint32_t at, uint32_t clear, uint32_t set) {
  __asm__ volatile("psrclr ie" ::: "memory");
  reg32(kSysKey) = kUnlockKey;
  reg32(at) = (reg32(at) & ~clear) | set;
  reg32(kSysKey) = ~kUnlockKey;
  __asm__ volatile("psrset ie" ::: "memory");
}

void usb_on() {
  g_saved = {reg32(kClkCon2), reg32(kSysCon1), reg32(kPhyCfg0),
             reg32(kPhyCfg1), reg32(kPhyCfg2), reg32(kPhyCfg3)};
  g_seen = {};

  step("1 CLK_CON2 BIT18: USB CLOCK ON");
  set_bits(kClkCon2, 0, kUsbClk);

  step("2 SYS_CON1 BIT29: RESET USB SIE");
  set_bits(kSysCon1, kSieRun, 0);
  settle();
  set_bits(kSysCon1, 0, kSieRun);

  step("3 SYS_CON1 BIT18: HOLD PHY IN RESET");
  set_bits(kSysCon1, kPhyRun, 0);
  settle();

  step("4 PHY CFG0 CFG1 CFG2");
  set_bits(kPhyCfg0, 0, 1u << 31);
  set_bits(kPhyCfg1, 0, 1u << 31);
  set_bits(kPhyCfg2, 0, 0x60000000);

  step("5 PHY CFG3: PC6/PC7 BECOME D+/D-");
  set_bits(kPhyCfg3, 0, 7);
  set_bits(kPhyCfg3, 8, 0);
  set_bits(kPhyCfg0, kBit14to16, 0x4000);

  step("6 SYS_CON1 BIT18: RELEASE PHY");
  set_bits(kSysCon1, 0, kPhyRun);
  settle();

  step("7 USB INTERRUPT ENABLES OFF");
  kUsb[kIntrUsbE] = 0;
  for (int i = kIntrTxE; i < kIntrTxE + 4; ++i)
    kUsb[i] = 0;

  step("8 POWER=40: D+ PULL-UP ON");
  kUsb[kPower] = kSoftConn;
  g_on = true;
  // CFG3 bit 3 set means the pads are still GPIO, and nothing below would mean
  // anything.
  if (reg32(kPhyCfg3) & 8)
    line(1, 0xf800, "PADS STILL GPIO - TEST INVALID");
  else
    line(1, 0x07e0, "CONNECTED (FULL SPEED, NO USB STACK)");
}

void usb_off() {
  step("OFF 1: PULL-UP OFF");
  kUsb[kPower] = 0;
  g_on = false;

  step("OFF 2: PADS BACK TO GPIO, PHY RESTORE");
  set_bits(kSysCon1, kPhyRun, 0);
  settle();
  set_bits(kPhyCfg0, ~0u, g_saved.cfg0);
  set_bits(kPhyCfg1, ~0u, g_saved.cfg1);
  set_bits(kPhyCfg2, ~0u, g_saved.cfg2);
  set_bits(kPhyCfg3, ~0u, g_saved.cfg3);
  settle();
  set_bits(kSysCon1, kPhyRun, g_saved.con1 & kPhyRun);

  step("OFF 3: USB CLOCK RESTORE");
  set_bits(kClkCon2, kUsbClk, g_saved.clk2 & kUsbClk);
  line(1, 0xffff, "DISCONNECTED (PINS ARE BUTTONS)");
}

void poll() {
  // INTRUSB clears on read, so keep what was seen.
  const uint8_t intr = kUsb[kIntrUsb];
  g_seen.intr |= intr;
  g_seen.suspends += intr & 1;
  g_seen.resumes += (intr >> 1) & 1;
  g_seen.resets += (intr >> 2) & 1;
  const uint16_t frame =
      static_cast<uint16_t>(kUsb[kFrame] | (kUsb[kFrame + 1] << 8));
  g_seen.frame_changes += frame != g_seen.frame;
  g_seen.frame = frame;
  kUsb[kIndex] = 0;
  g_seen.csr0 = kUsb[kCsr0];
  if (g_seen.csr0 & 1) {  // a packet from the host is waiting on endpoint 0
    const int n = kUsb[kCount0] & 0x7f;
    for (int i = 0; i < 8; ++i)
      g_seen.setup[i] = i < n ? kUsb[kFifo0] : 0;
    ++g_seen.setups;
    kUsb[kCsr0] = 0x48;  // ServicedRxPktRdy | DataEnd: never answered
  }
}

void show() {
  const uint32_t in = reg32(kPortCIn);
  line(2, 0x07ff,
       Text()
           .str("PC6 D+ (LEFT)=")
           .dec((in >> 6) & 1)
           .str("  PC7 D- (UP)=")
           .dec((in >> 7) & 1)
           .s);
  line(3, 0x8410, Text().str("PORTC PULL ").hex(reg32(kPortCPull), 8).s);
  line(4, 0xc618,
       Text()
           .str("CLK2 ")
           .hex(reg32(kClkCon2), 8)
           .str("  CON1 ")
           .hex(reg32(kSysCon1), 8)
           .s);
  line(5, 0xc618,
       Text()
           .str("CFG0 ")
           .hex(reg32(kPhyCfg0), 8)
           .str("  CFG1 ")
           .hex(reg32(kPhyCfg1), 8)
           .s);
  line(6, 0xc618,
       Text()
           .str("CFG2 ")
           .hex(reg32(kPhyCfg2), 8)
           .str("  CFG3 ")
           .hex(reg32(kPhyCfg3), 8)
           .s);
  const uint32_t dbg0 = reg32(kPhyDbg0);
  line(7, 0xc618,
       Text()
           .str("DBG0 ")
           .hex(dbg0, 8)
           .str("  DBG1 ")
           .hex(reg32(kPhyDbg1), 8)
           .s);
  line(8, 0xffff,
       Text().str("HOST ONLINE BIT DBG0.19=").dec((dbg0 >> 19) & 1).s);
  if (!g_on) {
    for (int row = 9; row <= 16; ++row)
      line(row, 0, "");
    return;
  }
  const uint8_t power = kUsb[kPower];
  line(9, 0xffff,
       Text()
           .str("POWER ")
           .hex(power, 2)
           .str("  DEVCTL ")
           .hex(kUsb[kDevCtl], 2)
           .str("  FADDR ")
           .hex(kUsb[kFAddr], 2)
           .s);
  line(10, power & 8 ? 0xf800 : 0x8410,
       power & 8 ? "BUS RESET (SE0) NOW" : "NO RESET NOW");
  line(11, 0xffff,
       Text()
           .str("INTRUSB SEEN ")
           .hex(g_seen.intr, 2)
           .str("  RESETS ")
           .dec(g_seen.resets)
           .s);
  line(12, 0xffff,
       Text()
           .str("SUSPENDS ")
           .dec(g_seen.suspends)
           .str("  RESUMES ")
           .dec(g_seen.resumes)
           .s);
  line(13, g_seen.frame_changes > 2 ? 0x07e0 : 0xffff,
       Text()
           .str("FRAME ")
           .hex(g_seen.frame, 4)
           .str("  CHANGES ")
           .dec(g_seen.frame_changes)
           .s);
  line(14, g_seen.setups ? 0x07e0 : 0xffff,
       Text()
           .str("CSR0 ")
           .hex(g_seen.csr0, 2)
           .str("  EP0 PACKETS ")
           .dec(g_seen.setups)
           .s);
  Text bytes;
  bytes.str("EP0 DATA ");
  for (int i = 0; i < 8; ++i)
    bytes.hex(g_seen.setup[i], 2).str(" ");
  line(15, 0xffff, bytes.s);
  const bool host = g_seen.setups || g_seen.frame_changes > 2;
  line(16, host ? 0x07e0 : 0xf800, host ? "HOST IS THERE" : "NO HOST SEEN YET");
}

}  // namespace

extern "C" void v99_main() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
  line(0, 0xffff, "V99 USB TEST    A: CONNECT ON/OFF");
  line(1, 0xffff, "DISCONNECTED (PINS ARE BUTTONS)");
  line(17, 0x8410, "SELF TEST: ON, HOLD LEFT+UP = RESET");
  wio_input_init();
  bool was_held = true;
  for (uint32_t tick = 0;; ++tick) {
    const bool held = wio_input_scan() & (1ull << WIO_INPUT_C);
    if (held && !was_held) {
      if (g_on)
        usb_off();
      else
        usb_on();
    }
    was_held = held;
    if (g_on)
      poll();
    if (tick % 20 == 0) {
      show();
      v99_lcd_present();
    }
    v99_delay(5);
  }
}
