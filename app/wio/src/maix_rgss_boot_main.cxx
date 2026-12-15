// Maix Amigo firmware: display HAL + input + mruby smoke in one boot.
//
// setup() brings up, in order: Serial, the display
// (maix_display_create over the real panel driver), the touch controller,
// then the cross-built interpreter (mrb_open over the full RPG2k+LCF+RGSS
// gem set, one probe: a string eval on the VM; on mrbbc, which has no
// compiler, a call into the compiled Ruby). It then paints the frame solid red
// and pushes it through the flush a drawn frame takes -- the Renode LCD-capture
// rig (CI's maix-smoke job) asserts those red pixels, which proves the HAL
// pushes real frames through the real driver path, not just that it links.
// loop() polls input into RGSS::Input every frame and echoes the bitmask over
// Serial on change (idle under Renode), plus the usual heartbeat.
//
// No game scene yet -- display/input/SD are proven here so the scene tree
// can land on working HAL in the next slice (see app/maix/README.md).
//
// Lives under app/wio/src/ only because platformio.ini sets a single,
// project-wide `src_dir` (see maix_amigo_main.cxx's own comment for why).

#include <Arduino.h>

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/compile.h>
#include <mruby/error.h>
#include <mruby/string.h>

#include "maix.hxx"
#include "maix_ruby.hxx"

// Evaluated inside the opened interpreter; the smoke test asserts this
// exact line on Serial. Side-effect free: no game code runs here, only
// proof the parser, the VM and string handling all work on this chip.
[[maybe_unused]] constexpr char kProbe[] = "\"maix-ruby-alive\"";

namespace {

mrb_state* g_mrb = nullptr;
uint32_t g_last_keys = 0;

void report_probe(mrb_state* mrb) {
  maix_ruby_run(mrb, [mrb] {
#ifdef NFCX_MRUBY_COMPAT_H
    // A method of the compiled world (mruby-rgss's Array#include?).
    mrb_value value = mrb_str_new_cstr(mrb, "maix-ruby-alive");
    mrb_value list = mrb_ary_new(mrb);
    mrb_ary_push(mrb, list, value);
    if (!mrb_test(mrb_funcall(mrb, list, "include?", 1, value)))
      value = mrb_str_new_cstr(mrb, "(include? is false)");
#else
    mrb_value value = mrb_load_string(mrb, kProbe);
    if (mrb->exc)
      return;
#endif
    Serial.print("maix-rgss-boot: eval -> ");
    Serial.println(RSTRING_PTR(value));
  });
  if (mrb->exc) {
    Serial.println("maix-rgss-boot: EXCEPTION during eval");
    mrb->exc = nullptr;
  }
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

  g_mrb = maix_ruby_open();
  if (g_mrb == nullptr) {
    Serial.println("maix-rgss-boot: mrb_open failed");
    return;
  }
  // A gem whose init raised leaves mrb->exc set and every later gem missing.
  if (g_mrb->exc) {
    mrb_value exc = mrb_obj_value(g_mrb->exc);
    g_mrb->exc = nullptr;
    Serial.print("maix-rgss-boot: gem init failed: ");
    Serial.print(mrb_obj_classname(g_mrb, exc));
    Serial.print(" ");
    // Naming the exception cannot allocate, so a NoMemoryError is still shown.
    RBasic* mesg = mrb_exc_ptr(exc)->mesg;
    if (mesg && mesg->tt == MRB_TT_STRING) {
      const mrb_value m = mrb_obj_value(mesg);
      Serial.write(RSTRING_PTR(m), RSTRING_LEN(m));
    }
    Serial.println();
    return;
  }
  Serial.println("maix-rgss-boot: mrb_open ok");
  report_probe(g_mrb);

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
    maix_ruby_run(g_mrb, [] { rgss_maix_poll(g_mrb); });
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
