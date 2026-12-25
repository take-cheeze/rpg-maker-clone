// SDL keyboard -> RGSS::Input bridge (mruby side).
//
// The SDL window backend lives in the executable, which is the only place with
// SDL headers on its include path (the mruby-rgss gem is also built for the
// terminal-only and emscripten variants and must not depend on SDL directly).
// That executable installs an SDL event watch which translates SDL keysyms into
// the integer RGSS::Input key ids (see mruby-rgss/mrblib/lib.rb) and hands them
// here via rgss_sdl_input_push, without touching the mruby VM.
//
// rgss_sdl_poll then drains the buffered transitions into RGSS::Input once per
// frame from Graphics.update, on the same thread that runs the interpreter.
// This mirrors rgss_terminal_poll: SDL delivers real key-up events, so presses
// and releases map straight onto RGSS::Input.press / RGSS::Input.release with
// no hold-timer emulation.

#include <mruby.h>
#include <mruby/class.h>
#include <mruby/value.h>

#include <string>
#include <vector>

namespace {

struct PendingKey {
  int key;
  bool press;
};

// Filled by rgss_sdl_input_push (SDL event-watch context), drained by
// rgss_sdl_poll (interpreter frame). Both run on the main thread, so no locking
// is needed. Empty unless the SDL backend is active, which keeps this a cheap
// no-op under the terminal backends.
std::vector<PendingKey> g_pending;

}  // namespace

// Called from the executable's SDL event watch with an already-translated RGSS
// key id (>= 0) and whether it was pressed or released.
extern "C" void rgss_sdl_input_push(int key, bool press) {
  g_pending.push_back({key, press});
}

// --- mouse ------------------------------------------------------------------
// The latest pointer position (in game pixels) and left-button state. Written
// by the SDL event watch, read on the interpreter thread. Only current state is
// kept — consumers (e.g. MV's TouchInput) derive their own trigger/press timing
// — so no queue is needed.
namespace {
int g_mouse_x = 0;
int g_mouse_y = 0;
bool g_mouse_pressed = false;
}  // namespace

// Called from the executable's SDL event watch for mouse motion/button events.
extern "C" void rgss_sdl_mouse_push(int x, int y, bool pressed) {
  g_mouse_x = x;
  g_mouse_y = y;
  g_mouse_pressed = pressed;
}

extern "C" int rgss_mouse_x(void) {
  return g_mouse_x;
}
extern "C" int rgss_mouse_y(void) {
  return g_mouse_y;
}
extern "C" int rgss_mouse_pressed(void) {
  return g_mouse_pressed ? 1 : 0;
}

// --- Windows virtual keys ---------------------------------------------------
// Every key and mouse button by its Windows virtual-key code, for the games
// whose scripts ask Windows for keys RGSS::Input does not name
// (mruby-rpgxp/mrblib/user32.rb).
namespace {
constexpr int kVkeyHeld = 1;
constexpr int kVkeyHit = 2;  // pressed since it was last taken
constexpr int kVkeyToggled = 4;
constexpr int kVkShift = 0x10;
constexpr int kVkLeftShift = 0xA0;  // left/right pairs of Shift, Ctrl and Alt
constexpr int kVkRightAlt = 0xA5;
constexpr int kVkLastButton = 6;
unsigned char g_vkeys[256] = {};
bool g_vkeys_seen = false;
// A gamepad's 16 inputs (left, right, up, down, buttons 1 to 12), numbered on
// from the virtual keys.
constexpr int kPadFirst = 256;
constexpr int kPadInputs = 16;
unsigned g_pad = 0;
bool g_cursor_shown = true;

void vkey_set(int vk, bool down) {
  unsigned char& key = g_vkeys[vk];
  if (!down)
    key &= ~kVkeyHeld;
  else if (!(key & kVkeyHeld))
    key = (key ^ kVkeyToggled) | kVkeyHeld | kVkeyHit;
}
}  // namespace

// Called from the executable's SDL event watch, auto-repeat excluded.
extern "C" void rgss_sdl_vkey_push(int vk, bool down) {
  if (vk <= 0 || vk > 255)
    return;
  if (vk > kVkLastButton)
    g_vkeys_seen = true;
  vkey_set(vk, down);
  if (vk >= kVkLeftShift && vk <= kVkRightAlt) {
    const int pair = (vk - kVkLeftShift) & ~1;
    vkey_set(kVkShift + pair / 2,
             (g_vkeys[kVkLeftShift + pair] | g_vkeys[kVkLeftShift + pair + 1]) &
                 kVkeyHeld);
  }
}

// Called from the executable's SDL event watch.
extern "C" void rgss_sdl_pad_push(int input, bool down) {
  if (input < 0 || input >= kPadInputs)
    return;
  g_pad = down ? g_pad | (1u << input) : g_pad & ~(1u << input);
}

// The key's bits above; `take` forgets that it was hit. -1 for a key while no
// keyboard has sent any: the caller then has RGSS::Input alone to go by.
extern "C" int rgss_vkey(int vk, bool take) {
  if (vk >= kPadFirst && vk < kPadFirst + kPadInputs)
    return (g_pad >> (vk - kPadFirst)) & 1;
  if (vk <= 0 || vk > 255)
    return 0;
  if (vk > kVkLastButton && !g_vkeys_seen)
    return -1;
  const int bits = g_vkeys[vk];
  if (take)
    g_vkeys[vk] &= ~kVkeyHit;
  return bits;
}

// The mouse pointer's visibility, which the SDL event watch applies.
extern "C" void rgss_cursor_show(bool shown) {
  g_cursor_shown = shown;
}

extern "C" bool rgss_cursor_shown(void) {
  return g_cursor_shown;
}

// The program's window, for the games that size it themselves; null where the
// program has none to size (a terminal, a browser tab, a phone, a console).
static bool (*g_window_hook)(int request, int* w, int* h) = nullptr;

extern "C" void rgss_window_set_hook(bool (*hook)(int, int*, int*)) {
  g_window_hook = hook;
}

// 0 sizes the window to w x h, 1 turns full screen on or off, 2 answers the
// screen's size. False where it cannot.
extern "C" bool rgss_window_request(int request, int* w, int* h) {
  return g_window_hook != nullptr && g_window_hook(request, w, h);
}

// Shows a message box and waits for its answer: the button's number as
// Windows' MessageBox gives it, or 0 if none could be shown.
static int (*g_message_box_hook)(const char*, const char*, int) = nullptr;

extern "C" void rgss_message_box_set_hook(int (*hook)(const char* text,
                                                      const char* title,
                                                      int type)) {
  g_message_box_hook = hook;
}

extern "C" int rgss_message_box(const char* text, const char* title, int type) {
  return g_message_box_hook ? g_message_box_hook(text, title, type) : 0;
}

// --- typed text and wheel ---------------------------------------------------
// Typed UTF-8 (SDL_TEXTINPUT, plus "\b" for Backspace and "\n" for Enter) and
// the wheel's summed vertical clicks since the last drain.
namespace {
std::string g_text;
int g_wheel_y = 0;
// Set by the SDL backend's init; RGSS::Input.text_host? stays false elsewhere,
// so Ren'Py never opens a text box no key could fill.
bool g_text_host = false;
bool g_text_host_told = false;
}  // namespace

extern "C" void rgss_sdl_text_host(void) {
  g_text_host = true;
}

extern "C" void rgss_sdl_text_push(const char* utf8) {
  g_text += utf8;
}

// dy > 0 is the wheel turned away from the player (up).
extern "C" void rgss_sdl_wheel_push(int dy) {
  g_wheel_y += dy;
}

// Drains buffered SDL input into RGSS::Input; called from RGSS::Input._poll.
extern "C" void rgss_sdl_poll(mrb_state* M) {
  bool tell_host = g_text_host && !g_text_host_told;
  if (g_pending.empty() && g_text.empty() && g_wheel_y == 0 && !tell_host)
    return;

  RClass* rgss = mrb_module_get_id(M, MRB_SYM(RGSS));
  if (!rgss) {
    g_pending.clear();
    g_text.clear();
    g_wheel_y = 0;
    return;
  }
  RClass* input = mrb_module_get_under_id(M, rgss, MRB_SYM(Input));
  if (!input) {
    g_pending.clear();
    g_text.clear();
    g_wheel_y = 0;
    return;
  }

  // Swap out the queue first so a re-entrant push (there is none today, but the
  // mruby calls below run arbitrary Ruby) cannot invalidate the iterator or be
  // dropped.
  std::vector<PendingKey> pending;
  pending.swap(g_pending);
  for (const PendingKey& e : pending)
    mrb_funcall_id(M, mrb_obj_value(input),
                   e.press ? MRB_SYM(press) : MRB_SYM(release), 1,
                   mrb_fixnum_value(e.key));

  if (tell_host) {
    g_text_host_told = true;
    mrb_funcall_id(M, mrb_obj_value(input), MRB_SYM(_text_host), 1,
                   mrb_true_value());
  }
  if (!g_text.empty()) {
    std::string text;
    text.swap(g_text);
    mrb_funcall_id(M, mrb_obj_value(input), MRB_SYM(_text_push), 1,
                   mrb_str_new(M, text.data(), text.size()));
  }
  if (g_wheel_y != 0) {
    int dy = g_wheel_y;
    g_wheel_y = 0;
    mrb_funcall_id(M, mrb_obj_value(input), MRB_SYM(_wheel_push), 1,
                   mrb_fixnum_value(dy));
  }
}
