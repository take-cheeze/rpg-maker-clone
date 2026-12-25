// SDL keyboard capture for the desktop / browser (SDL) window backend.
//
// The window (src/sdl_display.cxx) drains the whole SDL event queue itself
// once a frame, so a second SDL_PollEvent loop here would race it and steal
// events. Instead we register an SDL event *watch*, which observes every event
// as it is pumped without removing it from the queue.
//
// The watch only translates keysyms to RGSS::Input key ids and buffers them via
// rgss_sdl_input_push (defined in the mruby-rgss gem); the buffered transitions
// are applied to RGSS::Input from rgss_sdl_poll during Graphics.update. Keeping
// the SDL specifics here means the gem never needs SDL on its include path.

#include <SDL2/SDL.h>
#include <ng-log/logging.h>

// Buffer sinks implemented in mruby-rgss/src/input_bridge.cxx.
extern "C" void rgss_sdl_input_push(int key, bool press);
extern "C" void rgss_sdl_mouse_push(int x, int y, bool pressed);
extern "C" void rgss_sdl_vkey_push(int vk, bool down);
extern "C" void rgss_sdl_pad_push(int input, bool down);
extern "C" bool rgss_cursor_shown(void);
extern "C" void rgss_sdl_text_host(void);
extern "C" void rgss_sdl_text_push(const char* utf8);
extern "C" void rgss_sdl_wheel_push(int dy);

#ifdef __EMSCRIPTEN__
// src/main.cxx: shows/hides the frame-rate label (sdl_display_show_perf).
// F3 is not bound to any RgssKey (see the enum below),
// so this is handled entirely here rather than through RGSS::Input -- a game
// script never sees the key either way.
extern "C" void rgss_wasm_toggle_perf_monitor(void);
#endif

namespace {

#ifdef __ANDROID__
// The Android visible-pad overlay (src/android_vpad_ui.cxx) mirrors every
// *pad-driven* key transition as a pressed look on its widgets. Keyboard
// presses deliberately skip this: the pad highlights what the thumbs do.
extern "C" void rgss_vpad_overlay_key(int key, bool press);
#endif

void vpad_notify(int key, bool press) {
#ifdef __ANDROID__
  rgss_vpad_overlay_key(key, press);
#else
  (void)key;
  (void)press;
#endif
}

// RGSS::Input key ids. Mirrors the constants in mruby-rgss/mrblib/lib.rb.
enum RgssKey {
  KEY_UP = 0,
  KEY_DOWN = 1,
  KEY_LEFT = 2,
  KEY_RIGHT = 3,
  KEY_A = 4,
  KEY_B = 5,
  KEY_C = 6,
  KEY_X = 7,
  KEY_Y = 8,
  KEY_Z = 9,
  KEY_L = 10,
  KEY_R = 11,
  KEY_SHIFT = 12,
  KEY_CTRL = 13,
  KEY_ALT = 14,
  KEY_F5 = 15,
  KEY_F6 = 16,
  KEY_F7 = 17,
  KEY_F8 = 18,
  KEY_F9 = 19,
  KEY_F12 = 20,
  // RPG2003 Key Input Processing's Numbers/Operators groups (mruby-rgss's
  // RGSS::Input::N0..PERIOD). Real key backing for these lives only in this
  // SDL backend today -- see the comment on those constants in
  // mruby-rgss/mrblib/lib.rb.
  KEY_N0 = 21,
  KEY_N1 = 22,
  KEY_N2 = 23,
  KEY_N3 = 24,
  KEY_N4 = 25,
  KEY_N5 = 26,
  KEY_N6 = 27,
  KEY_N7 = 28,
  KEY_N8 = 29,
  KEY_N9 = 30,
  KEY_PLUS = 31,
  KEY_MINUS = 32,
  KEY_MULTIPLY = 33,
  KEY_DIVIDE = 34,
  KEY_PERIOD = 35,
  // Text-entry caret keys (RGSS::Input::HOME/END_KEY/DELETE).
  KEY_HOME = 36,
  KEY_END = 37,
  KEY_DELETE = 38,
};

// Map an SDL keysym to an RGSS::Input key id, or -1 when the key is unbound.
//
// Confirm (C), cancel (B) and A follow the terminal backend's choices so both
// window and terminal play the same: Z/Enter/Space confirm, X/Esc cancel, C is
// the A button. The remaining letters, page keys, modifiers and function keys
// follow RPG Maker XP's default keyboard layout.
int map_key(SDL_Keycode k) {
  switch (k) {
    case SDLK_UP:
      return KEY_UP;
    case SDLK_DOWN:
      return KEY_DOWN;
    case SDLK_LEFT:
      return KEY_LEFT;
    case SDLK_RIGHT:
      return KEY_RIGHT;
    case SDLK_z:
    case SDLK_RETURN:
    case SDLK_KP_ENTER:
    case SDLK_SPACE:
      return KEY_C;
    case SDLK_x:
    case SDLK_ESCAPE:
      return KEY_B;
    case SDLK_c:
      return KEY_A;
    case SDLK_a:
      return KEY_X;
    case SDLK_s:
      return KEY_Y;
    case SDLK_d:
      return KEY_Z;
    case SDLK_q:
    case SDLK_PAGEUP:
      return KEY_L;
    case SDLK_w:
    case SDLK_PAGEDOWN:
      return KEY_R;
    case SDLK_LSHIFT:
    case SDLK_RSHIFT:
      return KEY_SHIFT;
    case SDLK_LCTRL:
    case SDLK_RCTRL:
      return KEY_CTRL;
    case SDLK_LALT:
    case SDLK_RALT:
      return KEY_ALT;
    case SDLK_F5:
      return KEY_F5;
    case SDLK_F6:
      return KEY_F6;
    case SDLK_F7:
      return KEY_F7;
    case SDLK_F8:
      return KEY_F8;
    case SDLK_F9:
      return KEY_F9;
    case SDLK_F12:
      return KEY_F12;
    // Numbers: both the main-row digit keys and the numeric keypad produce
    // the same digit (real RPG_RT accepts either), so both feed the
    // same RGSS::Input id.
    case SDLK_0:
    case SDLK_KP_0:
      return KEY_N0;
    case SDLK_1:
    case SDLK_KP_1:
      return KEY_N1;
    case SDLK_2:
    case SDLK_KP_2:
      return KEY_N2;
    case SDLK_3:
    case SDLK_KP_3:
      return KEY_N3;
    case SDLK_4:
    case SDLK_KP_4:
      return KEY_N4;
    case SDLK_5:
    case SDLK_KP_5:
      return KEY_N5;
    case SDLK_6:
    case SDLK_KP_6:
      return KEY_N6;
    case SDLK_7:
    case SDLK_KP_7:
      return KEY_N7;
    case SDLK_8:
    case SDLK_KP_8:
      return KEY_N8;
    case SDLK_9:
    case SDLK_KP_9:
      return KEY_N9;
    // Operators: the numpad has a dedicated key for all five; the main
    // keyboard row only has unshifted "-", "/" and "." (a bare SDL keycode
    // switch can't tell a shifted "+"/"*" chord from the unshifted digit
    // underneath it, so PLUS/MULTIPLY are numpad-only here).
    case SDLK_KP_PLUS:
      return KEY_PLUS;
    case SDLK_MINUS:
    case SDLK_KP_MINUS:
      return KEY_MINUS;
    case SDLK_KP_MULTIPLY:
      return KEY_MULTIPLY;
    case SDLK_SLASH:
    case SDLK_KP_DIVIDE:
      return KEY_DIVIDE;
    case SDLK_PERIOD:
    case SDLK_KP_PERIOD:
      return KEY_PERIOD;
    case SDLK_HOME:
      return KEY_HOME;
    case SDLK_END:
      return KEY_END;
    case SDLK_DELETE:
      return KEY_DELETE;
    default:
      return -1;
  }
}

// The Windows virtual-key code of an SDL keysym on a US keyboard, or 0.
int windows_vkey(SDL_Keycode k) {
  if (k >= SDLK_a && k <= SDLK_z)
    return 'A' + (k - SDLK_a);
  if (k >= SDLK_0 && k <= SDLK_9)
    return '0' + (k - SDLK_0);
  if (k >= SDLK_F1 && k <= SDLK_F12)
    return 0x70 + (k - SDLK_F1);
  if (k >= SDLK_KP_1 && k <= SDLK_KP_9)
    return 0x61 + (k - SDLK_KP_1);
  static const struct {
    SDL_Keycode key;
    int vk;
  } others[] = {
      {SDLK_BACKSPACE, 0x08},    {SDLK_TAB, 0x09},
      {SDLK_RETURN, 0x0D},       {SDLK_KP_ENTER, 0x0D},
      {SDLK_PAUSE, 0x13},        {SDLK_CAPSLOCK, 0x14},
      {SDLK_ESCAPE, 0x1B},       {SDLK_SPACE, 0x20},
      {SDLK_PAGEUP, 0x21},       {SDLK_PAGEDOWN, 0x22},
      {SDLK_END, 0x23},          {SDLK_HOME, 0x24},
      {SDLK_LEFT, 0x25},         {SDLK_UP, 0x26},
      {SDLK_RIGHT, 0x27},        {SDLK_DOWN, 0x28},
      {SDLK_PRINTSCREEN, 0x2C},  {SDLK_INSERT, 0x2D},
      {SDLK_DELETE, 0x2E},       {SDLK_LGUI, 0x5B},
      {SDLK_RGUI, 0x5C},         {SDLK_APPLICATION, 0x5D},
      {SDLK_KP_0, 0x60},         {SDLK_KP_MULTIPLY, 0x6A},
      {SDLK_KP_PLUS, 0x6B},      {SDLK_KP_MINUS, 0x6D},
      {SDLK_KP_PERIOD, 0x6E},    {SDLK_KP_DIVIDE, 0x6F},
      {SDLK_NUMLOCKCLEAR, 0x90}, {SDLK_SCROLLLOCK, 0x91},
      {SDLK_LSHIFT, 0xA0},       {SDLK_RSHIFT, 0xA1},
      {SDLK_LCTRL, 0xA2},        {SDLK_RCTRL, 0xA3},
      {SDLK_LALT, 0xA4},         {SDLK_RALT, 0xA5},
      {SDLK_SEMICOLON, 0xBA},    {SDLK_EQUALS, 0xBB},
      {SDLK_COMMA, 0xBC},        {SDLK_MINUS, 0xBD},
      {SDLK_PERIOD, 0xBE},       {SDLK_SLASH, 0xBF},
      {SDLK_BACKQUOTE, 0xC0},    {SDLK_LEFTBRACKET, 0xDB},
      {SDLK_BACKSLASH, 0xDC},    {SDLK_RIGHTBRACKET, 0xDD},
      {SDLK_QUOTE, 0xDE},
  };
  for (const auto& other : others)
    if (other.key == k)
      return other.vk;
  return 0;
}

int windows_mouse_vkey(Uint8 button) {
  switch (button) {
    case SDL_BUTTON_LEFT:
      return 0x01;
    case SDL_BUTTON_RIGHT:
      return 0x02;
    case SDL_BUTTON_MIDDLE:
      return 0x04;
    case SDL_BUTTON_X1:
      return 0x05;
    case SDL_BUTTON_X2:
      return 0x06;
    default:
      return 0;
  }
}

// Window pixels in a game pixel (src/sdl_display.cxx's zoom).
int mouse_zoom = 1;
// What turns a window's point into the game's where the window can be sized
// (src/sdl_display.cxx); null while the zoom above says it all.
void (*mouse_to_game)(int& x, int& y) = nullptr;

void push_mouse(int x, int y, bool pressed) {
  if (mouse_to_game) {
    mouse_to_game(x, y);
  } else {
    x /= mouse_zoom;
    y /= mouse_zoom;
  }
  rgss_sdl_mouse_push(x, y, pressed);
}

// Virtual gamepad: SDL touch events mapped to RGSS keys by window zone, so a
// phone or tablet plays without attached hardware. The left 40% of the window
// is a *floating* D-pad -- the direction set is read from each drag's offset
// against its own touch-down anchor, so no exact spot has to be hit; the right
// half splits into B (cancel, upper) and C (confirm/A, lower), and the middle
// band is dead so a resting thumb triggers nothing. Each finger keeps its own
// role and held-key set, so steering with one thumb while tapping menus with
// the other works.
constexpr float VPAD_DPAD_MAX_X = 0.4f;
constexpr float VPAD_BUTTON_MIN_X = 0.6f;
constexpr float VPAD_CONFIRM_MIN_Y = 0.5f;
constexpr float VPAD_DEAD_ZONE = 0.04f;

enum VpadRole { VPAD_NONE, VPAD_DPAD, VPAD_CANCEL, VPAD_CONFIRM };

struct VpadFinger {
  SDL_FingerID id;
  float anchor_x, anchor_y;
  VpadRole role;
  int held[2];
  int held_count;
};

VpadFinger vpad_fingers[8] = {};
int vpad_finger_total = 0;

VpadFinger* vpad_finger_find(SDL_FingerID id) {
  for (int i = 0; i < vpad_finger_total; ++i)
    if (vpad_fingers[i].id == id)
      return &vpad_fingers[i];
  return nullptr;
}

void vpad_keys_sync(VpadFinger& f, const int* want, int want_count) {
  for (int i = 0; i < f.held_count;) {
    bool still = false;
    for (int j = 0; j < want_count && !still; ++j)
      still = f.held[i] == want[j];
    if (!still) {
      rgss_sdl_input_push(f.held[i], false);
      vpad_notify(f.held[i], false);
      f.held[i--] = f.held[--f.held_count];
      continue;
    }
    ++i;
  }
  for (int i = 0; i < want_count; ++i) {
    bool already = false;
    for (int j = 0; j < f.held_count && !already; ++j)
      already = want[i] == f.held[j];
    if (!already)
      rgss_sdl_input_push(want[i], true), vpad_notify(want[i], true),
          f.held[f.held_count++] = want[i];
  }
}

void vpad_down(const SDL_TouchFingerEvent& e) {
  VpadRole role = VPAD_NONE;
  if (e.x < VPAD_DPAD_MAX_X)
    role = VPAD_DPAD;
  else if (e.x > VPAD_BUTTON_MIN_X)
    role = e.y > VPAD_CONFIRM_MIN_Y ? VPAD_CONFIRM : VPAD_CANCEL;
  if (role == VPAD_NONE || vpad_finger_find(e.fingerId))
    return;
  if (vpad_finger_total >= 8)
    return;
  VpadFinger& f = vpad_fingers[vpad_finger_total++];
  f.id = e.fingerId;
  f.anchor_x = e.x;
  f.anchor_y = e.y;
  f.role = role;
  f.held_count = 0;
  if (role == VPAD_CONFIRM)
    vpad_keys_sync(f, (const int[]){KEY_C}, 1);
  else if (role == VPAD_CANCEL)
    vpad_keys_sync(f, (const int[]){KEY_B}, 1);
}

void vpad_move(const SDL_TouchFingerEvent& e) {
  VpadFinger* f = vpad_finger_find(e.fingerId);
  if (!f || f->role != VPAD_DPAD)
    return;
  const float dx = e.x - f->anchor_x;
  const float dy = e.y - f->anchor_y;
  int want[2], want_count = 0;
  if (dy < -VPAD_DEAD_ZONE)
    want[want_count++] = KEY_UP;
  else if (dy > VPAD_DEAD_ZONE)
    want[want_count++] = KEY_DOWN;
  if (dx < -VPAD_DEAD_ZONE)
    want[want_count++] = KEY_LEFT;
  else if (dx > VPAD_DEAD_ZONE)
    want[want_count++] = KEY_RIGHT;
  vpad_keys_sync(*f, want, want_count);
}

void vpad_up(const SDL_TouchFingerEvent& e) {
  for (int i = 0; i < vpad_finger_total; ++i) {
    if (vpad_fingers[i].id != e.fingerId)
      continue;
    VpadFinger& f = vpad_fingers[i];
    for (int k = 0; k < f.held_count; ++k) {
      rgss_sdl_input_push(f.held[k], false);
      vpad_notify(f.held[k], false);
    }
    vpad_fingers[i] = vpad_fingers[--vpad_finger_total];
    return;
  }
}

// --- gamepads ---------------------------------------------------------------
// Every connected pad acts as one, by its raw joystick: left, right, up and
// down from the first stick or the hat, then twelve buttons. The first three
// buttons are RPG_RT's: decide, cancel and Shift.
constexpr int kPadDirections = 4;
constexpr int kPadInputs = 16;
constexpr int kStickHalf = 16384;
constexpr int kPadKeys[] = {KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN,
                            KEY_C,    KEY_B,     KEY_A};
// The sources (stick, hat, button) that hold each input down.
unsigned char pad_held[kPadInputs] = {};

void pad_set(int input, int source, bool down) {
  const unsigned char before = pad_held[input];
  unsigned char& now = pad_held[input];
  now = down ? now | source : now & ~source;
  if ((before != 0) == (now != 0))
    return;
  rgss_sdl_pad_push(input, now != 0);
  if (input < static_cast<int>(sizeof(kPadKeys) / sizeof(kPadKeys[0])))
    rgss_sdl_input_push(kPadKeys[input], now != 0);
}

void pad_button(int button, bool down) {
#ifdef __EMSCRIPTEN__
  // The browser's standard pad has its cross as buttons 12 to 15.
  constexpr int kCross[] = {2, 3, 0, 1};
  if (button >= 12 && button < 16) {
    pad_set(kCross[button - 12], 4, down);
    return;
  }
#endif
  if (button >= 0 && button < kPadInputs - kPadDirections)
    pad_set(kPadDirections + button, 4, down);
}

void pad_release_all() {
  for (int i = 0; i < kPadInputs; ++i)
    pad_set(i, 7, false);
}

int SDLCALL event_watch(void* /*user*/, SDL_Event* event) {
  int key = -1;
  bool press = false;
  switch (event->type) {
    case SDL_KEYDOWN:
      // Text entry's editing keys, auto-repeat included; SDL_TEXTINPUT
      // carries no control characters.
      if (event->key.keysym.sym == SDLK_BACKSPACE)
        rgss_sdl_text_push("\b");
      else if (event->key.keysym.sym == SDLK_RETURN ||
               event->key.keysym.sym == SDLK_KP_ENTER)
        rgss_sdl_text_push("\n");
      // Ignore auto-repeat: RGSS::Input derives its own repeat timing from the
      // held state, so only the initial press should re-trigger.
      if (event->key.repeat)
        return 0;
#ifdef __EMSCRIPTEN__
      if (event->key.keysym.sym == SDLK_F3) {
        rgss_wasm_toggle_perf_monitor();
        return 0;
      }
#endif
      rgss_sdl_vkey_push(windows_vkey(event->key.keysym.sym), true);
      key = map_key(event->key.keysym.sym);
      press = true;
      break;
    case SDL_KEYUP:
      rgss_sdl_vkey_push(windows_vkey(event->key.keysym.sym), false);
      key = map_key(event->key.keysym.sym);
      press = false;
      break;
    case SDL_FINGERDOWN:
      vpad_down(event->tfinger);
      return 0;
    case SDL_FINGERMOTION:
      vpad_move(event->tfinger);
      return 0;
    case SDL_FINGERUP:
      vpad_up(event->tfinger);
      return 0;
    // Pointer -> RGSS mouse state, in game pixels.
    case SDL_MOUSEMOTION:
      SDL_ShowCursor(rgss_cursor_shown() ? SDL_ENABLE : SDL_DISABLE);
      push_mouse(event->motion.x, event->motion.y,
                 (event->motion.state & SDL_BUTTON_LMASK) != 0);
      return 0;
    case SDL_MOUSEBUTTONDOWN:
    case SDL_MOUSEBUTTONUP:
      rgss_sdl_vkey_push(windows_mouse_vkey(event->button.button),
                         event->type == SDL_MOUSEBUTTONDOWN);
      if (event->button.button == SDL_BUTTON_LEFT)
        push_mouse(event->button.x, event->button.y,
                   event->type == SDL_MOUSEBUTTONDOWN);
      return 0;
    case SDL_JOYDEVICEADDED:
      SDL_JoystickOpen(event->jdevice.which);
      return 0;
    case SDL_JOYDEVICEREMOVED:
      if (SDL_Joystick* pad = SDL_JoystickFromInstanceID(event->jdevice.which))
        SDL_JoystickClose(pad);
      pad_release_all();
      return 0;
    case SDL_JOYAXISMOTION:
      if (event->jaxis.axis < 2) {
        const int first = event->jaxis.axis * 2;
        pad_set(first, 1, event->jaxis.value < -kStickHalf);
        pad_set(first + 1, 1, event->jaxis.value > kStickHalf);
      }
      return 0;
    case SDL_JOYHATMOTION:
      pad_set(0, 2, (event->jhat.value & SDL_HAT_LEFT) != 0);
      pad_set(1, 2, (event->jhat.value & SDL_HAT_RIGHT) != 0);
      pad_set(2, 2, (event->jhat.value & SDL_HAT_UP) != 0);
      pad_set(3, 2, (event->jhat.value & SDL_HAT_DOWN) != 0);
      return 0;
    case SDL_JOYBUTTONDOWN:
    case SDL_JOYBUTTONUP:
      pad_button(event->jbutton.button, event->type == SDL_JOYBUTTONDOWN);
      return 0;
    case SDL_TEXTINPUT:
      rgss_sdl_text_push(event->text.text);
      return 0;
    case SDL_MOUSEWHEEL:
      rgss_sdl_wheel_push(event->wheel.direction == SDL_MOUSEWHEEL_FLIPPED
                              ? -event->wheel.y
                              : event->wheel.y);
      return 0;
    default:
      return 0;
  }
  if (key >= 0)
    rgss_sdl_input_push(key, press);
  return 0;  // ignored for watchers
}

}  // namespace

extern "C" void rgss_sdl_input_zoom(int zoom) {
  mouse_zoom = zoom > 0 ? zoom : 1;
}

extern "C" void rgss_sdl_input_map(void (*to_game)(int& x, int& y)) {
  mouse_to_game = to_game;
}

// Install the SDL keyboard watch. Call once, after the SDL window (and thus
// SDL) has been initialised.
extern "C" void rgss_sdl_input_init(void) {
  SDL_AddEventWatch(event_watch, nullptr);
  // Without one the keyboard is still there; the pads present are announced.
  if (SDL_InitSubSystem(SDL_INIT_JOYSTICK) != 0)
    LOG(WARNING) << "SDL: no gamepads: " << SDL_GetError();
  rgss_sdl_text_host();
}
