// Wio Terminal buttons -> RGSS::Input bridge (mruby side).
//
// This is the mruby half of the Wio input path, mirroring input_bridge.cxx for
// SDL: the platform HAL (wio.cxx) scans the GPIOs into a bitmask, and here we
// diff it against the previous frame and drive RGSS::Input.press / .release on
// the edges. Unlike the terminal backend, the GPIOs give a real "released"
// level, so no hold-timer emulation is needed -- presses and releases map
// straight across, as in the SDL path.
//
// A tap shorter than a frame still arrives (WIO_INPUT_LATCH,
// include/wio_input_latch.hxx).
//
// rgss_wio_poll is called once per frame from Graphics.update (gfx_update in
// lib.cxx), next to rgss_sdl_poll / rgss_terminal_poll. Compiled only for the
// Wio firmware (WIO_TERMINAL); an empty file otherwise.

#ifdef WIO_TERMINAL

#include "wio.hxx"
#include "wio_input_latch.hxx"

#include <mruby.h>
#include <mruby/class.h>
#include <mruby/value.h>

namespace {

// Button state applied to RGSS::Input on the previous poll, so only transitions
// are forwarded.
uint64_t g_prev = 0;

void send_key(mrb_state* M, int key, bool press) {
  RClass* rgss = mrb_module_get_id(M, MRB_SYM(RGSS));
  if (!rgss)
    return;
  RClass* input = mrb_module_get_under_id(M, rgss, MRB_SYM(Input));
  if (!input)
    return;
  mrb_funcall_id(M, mrb_obj_value(input),
                 press ? MRB_SYM(press) : MRB_SYM(release), 1,
                 mrb_fixnum_value(key));
}

}  // namespace

// MRB_STATE_LAYOUT: sizeof(mrb_state) as libmruby was compiled, for the app to
// compare with its own (platformio.ini's copy of the defines that size it).
extern "C" unsigned rgss_wio_mrb_state_size(void) {
  return sizeof(mrb_state);
}

extern "C" void rgss_wio_poll(mrb_state* M) {
  uint64_t held = 0, pressed = 0;
  wio_input_take(&held, &pressed);
  g_prev = wio_input_apply(g_prev, held, pressed, [M](int key, bool press) {
    send_key(M, key, press);
  });
}

__attribute__((weak)) void wio_input_take(uint64_t* held, uint64_t* pressed) {
  *held = wio_input_scan();
  *pressed = 0;
}

#endif  // WIO_TERMINAL
