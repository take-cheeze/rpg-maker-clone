// The RPG2000/2003 engine as an iPod nano 7G app for the nano7-untethered
// loader.
//
// The loader calls payload_entry on every launch and then the returned frame
// function on its ~60 Hz heartbeat. The game loop is the Wio Terminal's
// (app/wio/src/wio_game.cxx); this file is the board under it
// (include/wio.hxx).
//
// The 320x240 game is drawn turned a quarter turn when the panel is portrait
// (hold the iPod with the Home button on the left), beside two touch buttons.

#include <csetjmp>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include <mruby.h>

#include "nano7_engine.h"
#include "rgss_gfx_own.hxx"
#include "wio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"

extern "C" {
#include "hb_heap.h"
#include "hb_sdk.h"
#include "hb_shared.h"
#include "hb_surface_input.h"
}

namespace {

constexpr int kGameW = 320, kGameH = 240;
constexpr int kStripRows = 60;

// The loader zeroes .bss only on a fresh load; this lives in .data so a
// relaunch of the still-loaded image can tell it was here before.
__attribute__((section(".data"))) int g_booted = 0;

uint32_t* g_fb;
int g_fb_w, g_fb_h;
bool g_rotated;
int g_view_w, g_view_h;  // landscape view the layout is in
int g_game_x, g_game_y;  // game origin in the view

uint16_t g_strip[kGameW * kStripRows];
RgssOwnDisplay* g_display;
mrb_state* g_mrb;
enum class Step { kOpen, kNew, kFrame, kStopped };
Step g_step = Step::kOpen;
uint32_t g_frame;
hb_spoint_t g_touch;

// The engine recurses further than the OS's UI task, whose stack size is not
// documented, so every frame runs on this one.
constexpr size_t kStackSize = 64 * 1024;
}  // namespace
// Named for sim/sim.c, which measures how much of it a run uses.
extern "C" {
alignas(8) uint8_t nano7_stack[kStackSize];
}
namespace {

extern "C" __attribute__((naked, noinline)) void nano7_call_on_stack(void (*)(),
                                                                     void*) {
  __asm__(
      "push {r4, lr}\n"
      "mov r4, sp\n"
      "mov sp, r1\n"
      "blx r0\n"
      "mov sp, r4\n"
      "pop {r4, pc}\n");
}

jmp_buf g_jmp;
bool g_jmp_armed;
char g_error[4][56];

inline void put_view(int vx, int vy, uint32_t c) {
  if (vx < 0 || vy < 0 || vx >= g_view_w || vy >= g_view_h)
    return;
  if (g_rotated)
    g_fb[(g_fb_h - 1 - vx) * g_fb_w + vy] = c;
  else
    g_fb[vy * g_fb_w + vx] = c;
}

void fb_to_view(int fx, int fy, int* vx, int* vy) {
  if (g_rotated) {
    *vx = g_fb_h - 1 - fy;
    *vy = fx;
  } else {
    *vx = fx;
    *vy = fy;
  }
}

void fill_view(int x, int y, int w, int h, uint32_t c) {
  for (int yy = y; yy < y + h; ++yy)
    for (int xx = x; xx < x + w; ++xx)
      put_view(xx, yy, c | 0xff000000u);
}

void text_view(int x, int y, const char* s, int scale, uint32_t c) {
  for (; *s; ++s, x += 8 * scale) {
    const uint8_t* g = hb_font8x8_glyph(*s);
    for (int r = 0; r < 8; ++r)
      for (int b = 0; b < 8; ++b)
        if (g[r] & (0x80 >> b))
          fill_view(x + b * scale, y + r * scale, scale, scale, c);
  }
}

void layout(void* fb, int w, int h) {
  g_fb = static_cast<uint32_t*>(fb);
  g_fb_w = w;
  g_fb_h = h;
  g_rotated = w < kGameW && h >= kGameW;
  g_view_w = g_rotated ? h : w;
  g_view_h = g_rotated ? w : h;
  g_game_x = g_view_w > kGameW ? g_view_w - kGameW : 0;
  g_game_y = g_view_h > kGameH ? (g_view_h - kGameH) / 2 : 0;
}

void draw_buttons() {
  const int bw = g_game_x;
  if (bw < 16)
    return;
  const int half = g_view_h / 2;
  fill_view(0, 0, bw, half - 1, 0x2e7d32);
  fill_view(0, half + 1, bw, g_view_h - half - 1, 0xb71c1c);
  text_view(bw / 2 - 16, half / 2 - 8, "OK", 2, 0xffffff);
  text_view(bw / 2 - 24, half + half / 2 - 8, "ESC", 2, 0xffffff);
}

void draw_stopped() {
  fill_view(0, 0, g_view_w, g_view_h, 0x000000);
  text_view(8, 8, "RPG2k stopped", 2, 0xffffff);
  for (int i = 0; i < 4; ++i)
    text_view(8, 40 + i * 12, g_error[i], 1, 0xffd54f);
}

void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  for (int32_t r = 0; r < h; ++r)
    for (int32_t c = 0; c < w; ++c) {
      const uint16_t v = px[r * w + c];
      const uint32_t rgb = ((v & 0xf800u) << 8) | ((v & 0xe000u) << 3) |
                           ((v & 0x07e0u) << 5) | ((v & 0x0600u) >> 1) |
                           ((v & 0x001fu) << 3) | ((v & 0x001cu) >> 2);
      put_view(g_game_x + x + c, g_game_y + y + r, 0xff000000u | rgb);
    }
}

uint32_t tick_ms() {
  return hb_time_uptime_ms();
}

// The heartbeat paces frames; a sleep here would stall the OS's UI task.
void delay_ms(uint32_t) {}

// The text, wrapped onto the three lines under `title`, on screen and in the
// log.
void stop(const char* title, const char* detail) {
  nano7_logf("[nano7] stopped: %s: %s\n", title, detail);
  nano7_log_flush();
  std::snprintf(g_error[0], sizeof g_error[0], "%s", title);
  const size_t len = std::strlen(detail), cols = sizeof g_error[0] - 1;
  for (size_t i = 1; i < 4; ++i)
    std::snprintf(g_error[i], sizeof g_error[i], "%s",
                  len > (i - 1) * cols ? detail + (i - 1) * cols : "");
  draw_stopped();
  g_step = Step::kStopped;
}

void stop_on_exc(const char* where) {
  char text[200];
  wio_game_describe_exc(g_mrb, text, sizeof text);
  stop(where, text);
}

WioGameOptions g_opt;

void step_open() {
  const uint32_t heap = nano7_heap_init();
  nano7_logf("[nano7] fb %dx%d%s, heap %u KB (OS free %u KB)\n", g_fb_w, g_fb_h,
             g_rotated ? " rotated" : "", static_cast<unsigned>(heap >> 10),
             static_cast<unsigned>(hb_os_heap_free() >> 10));
  nano7_log_flush();
  if (!heap)
    return stop("heap", "not enough free memory");
  if (!wio_display_begin(kGameW, kGameH))
    return stop("display", "could not create the display");
  g_opt.no_render_wait = true;  // the heartbeat paces the frames
  const char* step = "";
  g_mrb = wio_game_open(g_opt, &step);
  if (!g_mrb)
    return stop(step, "out of memory");
  if (g_mrb->exc)
    return stop_on_exc(step);
  nano7_logf("[nano7] gems up, heap used %u KB\n",
             static_cast<unsigned>(nano7_heap_used() >> 10));
  nano7_log_flush();
  g_step = Step::kNew;
}

void step_new() {
  if (!wio_game_new(g_mrb, g_opt, false))
    return stop_on_exc("RPG2k.new");
  fill_view(0, 0, g_view_w, g_view_h, 0x000000);
  draw_buttons();
  nano7_logf("[nano7] game started, heap used %u KB\n",
             static_cast<unsigned>(nano7_heap_used() >> 10));
  nano7_log_flush();
  g_step = Step::kFrame;
}

void step_frame() {
  if (!wio_game_frame(g_mrb))
    return wio_game_exited(g_mrb) ? stop("exit", "the game quit")
                                  : stop_on_exc("main_loop");
  char scene[64];
  if (wio_game_scene(g_mrb, scene, sizeof scene) || g_frame % 600 == 0) {
    nano7_logf("[nano7] frame %u scene %s heap %u KB\n",
               static_cast<unsigned>(g_frame), scene,
               static_cast<unsigned>(nano7_heap_used() >> 10));
    nano7_log_flush();
  }
  ++g_frame;
}

void run_frame() {
  hb_surface_touch_read(&g_touch);
  if (g_step == Step::kStopped)
    return;
  if (setjmp(g_jmp)) {
    g_jmp_armed = false;
    return stop("fatal", g_error[0]);
  }
  g_jmp_armed = true;
  switch (g_step) {
    case Step::kOpen:
      step_open();
      break;
    case Step::kNew:
      step_new();
      break;
    case Step::kFrame:
      step_frame();
      break;
    case Step::kStopped:
      break;
  }
  g_jmp_armed = false;
}

__attribute__((used, noinline)) void frame() {
  nano7_call_on_stack(run_frame, nano7_stack + kStackSize);
}

}  // namespace

extern "C" void nano7_fatal(const char* what, int code) {
  nano7_logf("[nano7] fatal: %s (%d)\n", what, code);
  nano7_log_flush();
  if (g_jmp_armed) {
    std::snprintf(g_error[0], sizeof g_error[0], "%s (%d)", what, code);
    longjmp(g_jmp, 1);
  }
  for (;;) {
  }
}

// ---- include/wio.hxx ----

bool wio_display_begin(int32_t hor_res, int32_t ver_res) {
  RgssOwnConfig cfg{};
  cfg.width = hor_res;
  cfg.height = ver_res;
  cfg.strip = g_strip;
  cfg.strip_px = sizeof g_strip / sizeof g_strip[0];
  cfg.flush = flush;
  cfg.tick_ms = tick_ms;
  cfg.delay_ms = delay_ms;
  g_display = rgss_own_display_create(&cfg);
  return g_display != nullptr;
}

void wio_display_attach(mrb_state* M) {
  rgss_set_display(M, g_display);
}

void wio_input_init() {}

// The left strip is OK above ESC; the game area is a joystick around its
// centre, and the centre itself is OK.
uint64_t wio_input_scan() {
  if (!g_touch.down)
    return 0;
  int vx, vy;
  fb_to_view(g_touch.x, g_touch.y, &vx, &vy);
  if (vx < g_game_x)
    return 1ull << (vy < g_view_h / 2 ? WIO_INPUT_C : WIO_INPUT_B);
  const int dx = vx - (g_game_x + kGameW / 2),
            dy = vy - (g_game_y + kGameH / 2);
  const int ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy;
  if (ax < 32 && ay < 32)
    return 1ull << WIO_INPUT_C;
  if (ax > ay)
    return 1ull << (dx < 0 ? WIO_INPUT_LEFT : WIO_INPUT_RIGHT);
  return 1ull << (dy < 0 ? WIO_INPUT_UP : WIO_INPUT_DOWN);
}

// ---- what wio_game.cxx asks of its firmware ----

void wio_log_write(const char* text, size_t len) {
  nano7_log_write(text, len);
}

[[noreturn]] void wio_game_out_of_memory(size_t bytes) {
  nano7_fatal("out of memory allocating", static_cast<int>(bytes));
}

// The game's files are plain files (nano7_libc.c maps /rom to the data
// folder): no flash image and no caches. The database alone is kept whole and
// read in place (MAPPED_LCF): through a File it is in the heap twice, once in
// nano7_libc.c's buffer and once in the runtime's.
const void* wio_game_rom_file(const char*, size_t*) {
  return nullptr;
}
const void* wio_game_file_map(const char*, size_t*) {
  return nullptr;
}
const void* wio_game_lcf_map(const char* path, size_t* len) {
  static void* db;
  static size_t db_len;
  const char* ext = std::strrchr(path, '.');
  if (!ext || std::strcmp(ext, ".ldb") != 0)
    return nullptr;
  if (!db) {
    // Straight from the SDK: stdio would hold the second copy again.
    char real[192];
    if (std::strncmp(path, "/rom/", 5) != 0)
      return nullptr;
    std::snprintf(real, sizeof real, NANO7_DATA_DIR "%s", path + 4);
    const uint32_t size = hb_fs_size(real);
    if (size == 0 || !(db = std::malloc(size)))
      return nullptr;
    db_len = hb_fs_read(real, db, size);
    if (db_len != static_cast<size_t>(size)) {
      nano7_logf("[nano7] short read of %s\n", real);
      std::free(db);
      db = nullptr;
      return nullptr;
    }
  }
  *len = db_len;
  return db;
}
bool wio_image_cache_begin(const char*, mrb_state*) {
  return false;
}
void wio_file_cache_ldb(bool) {}

// ---- loader entry ----

extern "C" __attribute__((section(".text.entry"), used, noinline)) void*
payload_entry(int op, void* fb, int w, int h, hb_shared_t* sh) {
  extern uint32_t __bss_start__[], __bss_end__[];
  typedef void (*ctor_t)(void);
  extern ctor_t __preinit_array_start[], __preinit_array_end[];
  extern ctor_t __init_array_start[], __init_array_end[];
  if (op != 0 || !sh || sh->magic != HB_SHARED_MAGIC)
    return nullptr;
  if (!g_booted) {
    for (uint32_t* p = __bss_start__; p < __bss_end__; ++p)
      *p = 0;
    hb_shared = sh;
    for (ctor_t* c = __preinit_array_start; c < __preinit_array_end; ++c)
      (*c)();
    for (ctor_t* c = __init_array_start; c < __init_array_end; ++c)
      (*c)();
    g_booted = 1;
    layout(fb, w, h);
    fill_view(0, 0, g_view_w, g_view_h, 0x000000);
    text_view(8, 8, "RPG2k: loading " NANO7_DATA_DIR, 1, 0xffffff);
  } else {
    hb_shared = sh;
    layout(fb, w, h);
    if (g_step == Step::kStopped) {
      draw_stopped();
    } else if (g_display) {
      draw_buttons();
      rgss_own_set_size(g_display, kGameW, kGameH, g_strip,
                        sizeof g_strip / sizeof g_strip[0]);
    }
  }
  return reinterpret_cast<void*>(&frame);
}
