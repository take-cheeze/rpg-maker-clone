// Real SDL window + real keyboard bridge + real window-title bridge, driven by xdotool from the outside.
//   window_title.cxx   -> window_title_install / window_title_set  (RGSS.window_title's backend)
//   sdl_input.cxx      -> rgss_sdl_input_init (SDL event watch: SDL_KEYDOWN -> RGSS key id)
//   input_bridge.cxx   -> rgss_sdl_poll (drains key transitions into RGSS::Input.press / .release)
#include <stdio.h>
#include <stdlib.h>
#include <vector>
#include <SDL2/SDL.h>
#include "mruby.h"
#include "window_title.hxx"
extern "C" void mrbbc_user_call(int id, MV *ret, MV *argv, MV *blk, long argc) { mrbbc_native_user_call(id, ret, argv, blk, argc); }
extern "C" void mrbbc_user_yield(MV *, const MV *, MV *, long) { abort(); }
extern "C" void rgss_sdl_input_init(void);
extern "C" void rgss_sdl_input_zoom(int zoom);
extern "C" int rgss_vkey(int vk, bool take);
extern "C" int rgss_mouse_x(void);
extern "C" int rgss_mouse_y(void);
extern "C" void rgss_sdl_poll(mrb_state *M);
static mrb_state M;
static std::vector<int> g_press, g_release;
static mrb_value input_press(mrb_state *M, mrb_value self) { mrb_int k = 0; mrb_get_args(M, "i", &k); g_press.push_back((int)k); return mrb_nil_value(); }
static mrb_value input_release(mrb_state *M, mrb_value self) { mrb_int k = 0; mrb_get_args(M, "i", &k); g_release.push_back((int)k); return mrb_nil_value(); }
static mrb_value input_ignore(mrb_state *, mrb_value) { return mrb_nil_value(); }
static int failures = 0;
static void check(bool ok, const char *what) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); fflush(stdout); if (!ok) failures++; }
static bool has(const std::vector<int> &v, int k) { for (int x : v) if (x == k) return true; return false; }
static void entry(MV *ret) {
  nfcx_state_init(&M);
  RClass *rgss = mrb_define_module(&M, "RGSS");
  RClass *input = mrb_define_module_under(&M, rgss, "Input");
  mrb_define_module_function(&M, input, "press", input_press, MRB_ARGS_REQ(1));
  mrb_define_module_function(&M, input, "release", input_release, MRB_ARGS_REQ(1));
  mrb_define_module_function(&M, input, "_text_host", input_ignore, MRB_ARGS_REQ(1));
  mrb_define_module_function(&M, input, "_text_push", input_ignore, MRB_ARGS_REQ(1));
  if (SDL_Init(SDL_INIT_VIDEO) < 0) { printf("FAIL SDL_Init: %s\n", SDL_GetError()); failures++; return; }
  SDL_Window *win = SDL_CreateWindow("boot", 0, 0, 320, 240, SDL_WINDOW_SHOWN);
  check(win != nullptr, "SDL window created under Xvfb");
  window_title_install(win);
  window_title_set("xdotool probe");
  rgss_sdl_input_init();
  rgss_sdl_input_zoom(2);
  check(rgss_vkey('Z', false) == -1, "no virtual key is known before a keyboard sends one");
  printf("READY\n"); fflush(stdout);
  // Pump events for a while so xdotool can focus the window, retitle, and send keys.
  for (int i = 0; i < 600; i++) { SDL_PumpEvents(); rgss_sdl_poll(&M); SDL_Delay(10); }
  check(std::string(SDL_GetWindowTitle(win)) == "xdotool probe", "SDL window title set through RGSS title bridge");
  check(has(g_press, 6), "z key arrives as RGSS KEY_C (6) press");
  check(has(g_release, 6), "z key release arrives as KEY_C (6) release");
  check(has(g_press, 3), "Right arrow arrives as RGSS KEY_RIGHT (3) press");
  check(has(g_press, 5), "x key arrives as RGSS KEY_B (5) press");
  check(rgss_vkey('Z', true) == (2 | 4) && rgss_vkey('Z', false) == 4, "z was hit once and is up (VK 0x5A)");
  check((rgss_vkey(0xA0, false) & 2) && (rgss_vkey(0x10, false) & 2), "left Shift is VK_LSHIFT and VK_SHIFT");
  check(rgss_vkey('G', false) & 2, "g, which no RGSS key is, is VK 0x47");
  check(rgss_vkey(2, false) & 2, "the right mouse button is VK_RBUTTON");
  check(rgss_mouse_x() == 50 && rgss_mouse_y() == 30, "the pointer is in game pixels of a 2x window");
  // A gamepad, by the events its driver would send.
  g_press.clear();
  g_release.clear();
  SDL_Event pad = {};
  pad.type = SDL_JOYAXISMOTION;
  pad.jaxis.value = 30000;
  SDL_PushEvent(&pad);
  check(rgss_vkey(257, false) == 1 && rgss_vkey(256, false) == 0, "the stick to the right is input 1");
  pad = {};
  pad.type = SDL_JOYHATMOTION;
  pad.jhat.value = SDL_HAT_RIGHT | SDL_HAT_UP;
  SDL_PushEvent(&pad);
  pad = {};
  pad.type = SDL_JOYAXISMOTION;
  SDL_PushEvent(&pad);
  check(rgss_vkey(257, false) == 1 && rgss_vkey(258, false) == 1, "the hat holds right when the stick lets go");
  pad = {};
  pad.type = SDL_JOYBUTTONDOWN;
  SDL_PushEvent(&pad);
  pad.jbutton.button = 11;
  SDL_PushEvent(&pad);
  check(rgss_vkey(260, false) == 1 && rgss_vkey(271, false) == 1, "buttons 1 and 12");
  pad.type = SDL_JOYBUTTONUP;
  pad.jbutton.button = 0;
  SDL_PushEvent(&pad);
  rgss_sdl_poll(&M);
  check(g_press == std::vector<int>({3, 0, 6}) && g_release == std::vector<int>({6}), "and they press RGSS's keys");
  SDL_DestroyWindow(win);
  SDL_Quit();
  *ret = mrb_nil_value();
}
int main(int argc, char **argv) { (void)argc; (void)argv; MV ret = {0}; mrbbc_progname = argv[0]; mrbbc_run(entry, &ret); printf(failures ? "window/input FAILED\n" : "window/input OK\n"); return failures; }
