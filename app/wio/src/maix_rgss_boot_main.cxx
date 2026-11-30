// Maix Amigo firmware: display HAL + input + mruby smoke in one boot.
//
// setup() brings up, in order: Serial, the display
// (maix_display_create over the real panel driver), the touch controller,
// then the cross-built interpreter (mrb_open over the full RPG2k+LCF+RGSS
// gem set, one string eval). It then paints the frame solid red and pushes
// it through the flush a drawn frame takes -- the
// Renode LCD-capture rig (CI's maix-smoke job) asserts those red pixels,
// which proves the HAL pushes real frames through the real driver path, not
// just that it links. loop() polls input into RGSS::Input every frame and
// echoes the bitmask over Serial on change (idle under Renode), plus the
// usual heartbeat.
//
// No game scene yet -- display/input/SD are proven here so the scene tree
// can land on working HAL in the next slice (see app/maix/README.md).
//
// Lives under app/wio/src/ only because platformio.ini sets a single,
// project-wide `src_dir` (see maix_amigo_main.cxx's own comment for why).

#include <Arduino.h>

#include <mruby.h>
#include <mruby/compile.h>
#include <mruby/string.h>

#include "maix.hxx"

// Evaluated inside the opened interpreter; the smoke test asserts this
// exact line on Serial. Side-effect free: no game code runs here, only
// proof the parser, the VM and string handling all work on this chip.
constexpr char kProbe[] = "\"maix-ruby-alive\"";

namespace {

mrb_state* g_mrb = nullptr;
uint32_t g_last_keys = 0;

void report_string(mrb_state* mrb, mrb_value value) {
  if (mrb->exc) {
    Serial.println("maix-rgss-boot: EXCEPTION during eval");
    mrb->exc = nullptr;
    return;
  }
  value = mrb_str_to_str(mrb, value);
  Serial.print("maix-rgss-boot: eval -> ");
  Serial.println(RSTRING_PTR(value));
}

void show_keys(uint32_t mask) {
  if (mask == g_last_keys)
    return;
  g_last_keys = mask;
  Serial.print("maix-rgss-boot: keys ");
  Serial.println(mask, HEX);
}

}  // namespace

extern "C" void rgss_maix_poll(mrb_state* M);

void setup(void) {
  Serial.begin(115200);

  RgssOwnDisplay* disp = maix_display_create(320, 240);
  if (!disp) {
    Serial.println("maix-rgss-boot: display failed");
    return;
  }
  Serial.println("maix-rgss-boot: display ok");
  maix_input_init();

  g_mrb = mrb_open();
  if (g_mrb == nullptr) {
    Serial.println("maix-rgss-boot: mrb_open failed");
    return;
  }
  // A gem whose init raised leaves mrb->exc set and every later gem missing.
  if (g_mrb->exc) {
    mrb_value exc = mrb_obj_value(g_mrb->exc);
    g_mrb->exc = nullptr;
    mrb_value text = mrb_inspect(g_mrb, exc);
    Serial.print("maix-rgss-boot: gem init failed: ");
    Serial.println(g_mrb->exc ? "(inspect raised)" : RSTRING_PTR(text));
    return;
  }
  Serial.println("maix-rgss-boot: mrb_open ok");
  report_string(g_mrb, mrb_load_string(g_mrb, kProbe));

  // Solid red through the frame and the flush a drawn frame takes: the LCD
  // capture asserts these pixels (see app/maix/README.md "LCD capture").
  maix_display_fill(0xF800);
  Serial.print("maix-rgss-boot: fb[0]=");
  Serial.println(g_maix_framebuffer ? g_maix_framebuffer[0] : 0xFFFF, HEX);
  Serial.println("maix-rgss-boot: frame ok");
  show_keys(maix_input_scan());
  Serial.println("maix-rgss-boot: done");
}

void loop(void) {
  if (g_mrb) {
    // Each RGSS::Input call leaves its result in the GC arena.
    const int ai = mrb_gc_arena_save(g_mrb);
    rgss_maix_poll(g_mrb);
    mrb_gc_arena_restore(g_mrb, ai);
  }
  show_keys(maix_input_scan());
  static bool on = false;
  on = !on;
  digitalWrite(LED_GREEN, on ? HIGH : LOW);
  Serial.print("maix-rgss-boot heartbeat: ");
  Serial.println(millis());
  delay(1000);
}
