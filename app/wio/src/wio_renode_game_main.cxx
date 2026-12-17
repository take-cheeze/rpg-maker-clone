// Renode-only Wio firmware that plays real game data: env:wio's game loop
// (wio_game.cxx), with the game read from the microSD card's game folder when
// the card has one, else from the image game_rom.repl maps at game_rom_base()
// (wio_game_rom.cxx), scripted keys, and a heap census line per phase in the
// diagnostic log.
// scripts/wio/renode_game.bash builds the image, boots this and checks how far
// it got. The run's config below always comes from the image.
//
// The image's config (scripts/wio/game_rom.rb --config) sets the run:
//   frames=N        main_loop frames before stopping (default 600)
//   keys=F:KEY,...  RGSS::Input taps, pressed at frame F, released at F+1
//   new_game=0|1    auto-select New Game on the title (default 1)
//   preview_map=ID  start New Game on that map instead
//   battle_troop=ID, battle_play=0|1  the headless battle (see trace_host.cxx)
//   census=0|1      count live objects at each phase (a full GC each time)
//   every=N         also a census line every N frames (0: none)
//   eager_db=0|1    read RPG_RT.ldb whole (LCF_EAGER_DATABASE, LAZY_CHUNKS off)
//   release_map_view=0|1  RELEASE_MAP_VIEW (wio_game.cxx; default 1)
//   view_test=NAME  --rpg2k_view_test (src/main.cxx) with battle_troop
//   eager_ce=0|1    common events as before LAZY_COMMON_EVENTS
//                   (RPG2K_EAGER_COMMON_EVENTS)
//   gc_step=N       mrb->gc.step_ratio (default WIO_GC_STEP_RATIO, as env:wio)
//   gc_interval=N   mrb->gc.interval_ratio (default WIO_GC_INTERVAL_RATIO, as
//                   env:wio)
//   cache_ldb=0|1   a card game's RPG_RT.ldb through the QSPI file cache
//                   (default WIO_FILE_CACHE_LDB) or the card (FILE_CACHE)
//   hog=N           hold N bytes of heap from the start (STACK_RESERVE: a
//                   low-memory run)
//   rom_graph=1     write the class graph the boot leaves as C
//   (mrb_rom_graph_dump) and stop: renode_game.bash
//                   --rom-graph FILE saves it (scripts/wio/rom_graph.bash links
//                   it back in)
//   guard_test=1    store into the guard above the heap (STACK_GUARD,
//                   wio_sbrk.cxx): the run ends in "=== FAULT
//                   HardFault_Handler"
//   framehash=1     an "FH <frame> <hash>" line per frame (FRAMEHASH below):
//                   renode_game.bash --framehash FILE saves them
//
// Each phase writes "P <phase> f=<frame> sbrk=<bytes> inuse=<bytes> ...":
// sbrk is the heap's extent (its high-water mark, newlib never trims below
// it), inuse the bytes malloc has handed out, sp_gap the room left between
// the heap top and the stack, stack_max the deepest the stack has been.
// With census=1, gc_inuse is inuse after the full GC the census runs. A
// "[Wio] heap:" line follows a probe whose phase saw a growth refused, and
// "[Wio] stack:" ends the run with how deep the stack went below the lowest
// stack pointer the heap was grown from (STACK_RESERVE, wio_sbrk.cxx).

#include <Arduino.h>
#include <malloc.h>

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/gc.h>
#include <mruby/presym.h>
#include <mruby/rom_graph.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "rom_graph_ram_classes.h"
#include "wio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_image_cache.h"
#include "wio_qspi_xip.h"
#include "wio_sbrk.h"
#include "wio_sd.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);
extern "C" char __end__;
#ifdef MRBBC_CSLOT_PROFILE  // mrbrt.c's constant slot read counts
extern "C" unsigned mrbbc_cslot_hit_count(int);
extern "C" int mrbbc_cslot_count(void);
#endif
extern "C" char __StackTop;
extern "C" void* _sbrk(ptrdiff_t);
// HEAPWALK (wio_heapwalk.cxx), linked by env:wio_renode_game_heapwalk only.
extern "C" void wio_heapwalk_begin(mrb_state*) __attribute__((weak));
extern "C" void wio_heapwalk_probe(const char*, long) __attribute__((weak));
extern "C" void wio_heapwalk_frame(long) __attribute__((weak));

// ROM_GRAPH: renode_game.bash --rom-graph hooks this to save [kRomGraphBase,
// +len).
extern "C" __attribute__((noinline, used)) void rom_graph_flush(size_t len) {
  __asm__ volatile("" : : "r"(len) : "memory");
}

namespace {

// Read by scripts/wio/renode_game.bash.
volatile uint32_t g_result = 0;
constexpr uint32_t kRunning = 0x6A6E0001;
constexpr uint32_t kDone = 0x6A6E00D0;
constexpr uint32_t kFailBoot = 0x6A6EBAD1;
constexpr uint32_t kFailNew = 0x6A6EBAD2;
constexpr uint32_t kFailFrame = 0x6A6EBAD3;
constexpr uint32_t kNoRom = 0x6A6EBAD4;

constexpr uint32_t kFailOom = 0x6A6EBAD5;
constexpr uint32_t kFailExit = 0x6A6EBAD6;

// Halts the core for good once the run is over, so the rest of Renode's time
// budget passes without emulating a spin.
// ROM_GRAPH (rom_graph=1): the dump's text goes to a Renode-only window
// (app/wio/renode/rom_graph.repl), which renode_game.bash --rom-graph saves
// when rom_graph_flush runs.
constexpr uintptr_t kRomGraphBase = 0x0C000000;
constexpr size_t kRomGraphSize = 0x00400000;
size_t g_rom_graph_len = 0;
bool g_rom_graph_full = false;
void rom_graph_line(void*, const char* line) {
  const size_t n = std::strlen(line);
  if (g_rom_graph_len + n + 1 > kRomGraphSize) {
    g_rom_graph_full = true;
    return;
  }
  char* const out = reinterpret_cast<char*>(kRomGraphBase) + g_rom_graph_len;
  std::memcpy(out, line, n);
  out[n] = '\n';
  g_rom_graph_len += n + 1;
}

[[noreturn]] void halt() {
  __disable_irq();
  SysTick->CTRL = 0;
  for (;;)
    __WFI();
}

// Live bytes of C++ allocations of kWioGameBigNew bytes or more: the bitmaps'
// pixel buffers (std::vector) are all of them.
size_t g_big_new = 0;
unsigned g_big_new_n = 0;

mrb_state* g_mrb = nullptr;
long g_frame = 0;
long g_frames = 600;
long g_every = 0;
bool g_census = true;
char g_keys[512];
char g_scene[64];

long config_long(const char* key, long dflt) {
  char buf[32];
  return wio_game_rom_config(key, buf, sizeof(buf)) ? strtol(buf, nullptr, 10)
                                                    : dflt;
}

// FRAMEHASH (framehash=1): the panel's picture is kept in a Renode-only window
// (app/wio/renode/framehash.repl), and after each frame its FNV-1a hash goes to
// a text log there, which renode_game.bash --framehash saves. The display then
// draws on every Graphics.update, so a frame's hash does not depend on where
// the refresh timer stood (scripts/compare/framehash.rb compares two runs).
constexpr uintptr_t kFhPanel = 0x0E000000;
constexpr int32_t kFhWidth = 320;
// u32 bytes written, then the text.
constexpr uintptr_t kFhLog = 0x0E040000;
constexpr size_t kFhLogSize = 0xC0000;
bool g_fh = false;
bool g_fh_drawn = true;
uint32_t g_fh_hi = 0, g_fh_lo = 0;

void fh_copy(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  for (int32_t r = 0; r < h; ++r, px += w)
    std::memcpy(reinterpret_cast<uint16_t*>(kFhPanel) +
                    static_cast<size_t>(y + r) * kFhWidth + x,
                px, static_cast<size_t>(w) * 2);
  g_fh_drawn = true;
}

void fh_frame(long frame) {
  if (g_fh_drawn) {
    // Only a frame that drew changes the picture.
    const uint8_t* p = reinterpret_cast<const uint8_t*>(kFhPanel);
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < static_cast<size_t>(kFhWidth) * 240 * 2; ++i) {
      h ^= p[i];
      h *= 1099511628211ULL;
    }
    g_fh_hi = static_cast<uint32_t>(h >> 32);
    g_fh_lo = static_cast<uint32_t>(h);
    g_fh_drawn = false;
  }
  // newlib-nano's printf has no %ll.
  char line[48];
  const int n = std::snprintf(line, sizeof(line), "FH %ld %08lx%08lx\n", frame,
                              static_cast<unsigned long>(g_fh_hi),
                              static_cast<unsigned long>(g_fh_lo));
  uint32_t* const len = reinterpret_cast<uint32_t*>(kFhLog);
  if (n <= 0 || *len + n > kFhLogSize - 16) {
    wio_diag_printf("[Wio] framehash: the log is full at frame %ld\n", frame);
    g_fh = false;
    return;
  }
  std::memcpy(reinterpret_cast<char*>(kFhLog + 16) + *len, line, n);
  *len += n;
}

// Nothing reads the panel here: every drawn area stops at this hook.
void flush_hook(int32_t x,
                int32_t y,
                int32_t w,
                int32_t h,
                const uint16_t* px) {
  if (g_fh)
    fh_copy(x, y, w, h, px);
}

// The mrbbc build's mruby_compat (NFCX_MRUBY_COMPAT_H) has no VM heap to walk:
// no census there.
#ifndef NFCX_MRUBY_COMPAT_H
struct IvTbl {
  int size, alloc;
  mrb_value* ptr;
};
struct Census {
  uint32_t tt[MRB_TT_MAXDEFINE];
  uint32_t ivc, ivo, str_heap, ary_heap, mt_bytes;
};
int census_each(mrb_state*, RBasic* o, void* ud) {
  Census* c = static_cast<Census*>(ud);
  if (o->tt < MRB_TT_MAXDEFINE)
    c->tt[o->tt]++;
  const size_t ivslot = sizeof(mrb_value) + sizeof(mrb_sym);
  switch (o->tt) {
    case MRB_TT_CLASS:
    case MRB_TT_MODULE:
    case MRB_TT_SCLASS: {
      RClass* k = reinterpret_cast<RClass*>(o);
      for (mrb_mt_tbl* t = k->mt; t; t = t->next)
        if (!(t->alloc & MRB_MT_READONLY_BIT))
          c->mt_bytes +=
              (t->alloc & 0xffffff) * sizeof(mrb_mt_entry) + sizeof(mrb_mt_tbl);
      if (IvTbl* iv = reinterpret_cast<IvTbl*>(k->iv))
        c->ivc += iv->alloc * ivslot + sizeof(IvTbl);
      break;
    }
    case MRB_TT_OBJECT:
      if (IvTbl* iv =
              reinterpret_cast<IvTbl*>(reinterpret_cast<RObject*>(o)->iv))
        c->ivo += iv->alloc * ivslot + sizeof(IvTbl);
      break;
    case MRB_TT_STRING: {
      RString* s = reinterpret_cast<RString*>(o);
      if (!RSTR_EMBED_P(s) && !RSTR_SHARED_P(s) && !RSTR_FSHARED_P(s) &&
          !RSTR_NOFREE_P(s))
        c->str_heap += s->as.heap.aux.capa + 1;
      break;
    }
    case MRB_TT_ARRAY: {
      RArray* a = reinterpret_cast<RArray*>(o);
      if (!ARY_EMBED_P(a) && !ARY_SHARED_P(a))
        c->ary_heap += a->as.heap.aux.capa * sizeof(mrb_value);
      break;
    }
    default:
      break;
  }
  return MRB_EACH_OBJ_OK;
}
#endif

// The stack's low-water mark since the last probe: the gap between the heap
// top and the stack is painted, and the lowest overwritten word is the deepest
// the stack went (the heap only grows into it through _sbrk, which moves top).
constexpr uint32_t kPaint = 0xA5A5A5A5u;
uint32_t* g_painted_from = nullptr;
char* g_stack_low = nullptr;

// The gap from the heap's top, past the guard above it (STACK_GUARD,
// wio_sbrk.cxx).
uint32_t* gap_start(char* top) {
  uintptr_t p = (reinterpret_cast<uintptr_t>(top) + 3) & ~3u;
  const uintptr_t guard_end = wio_sbrk_stats()->guard_end;
  if (guard_end > p)
    p = guard_end;
  return reinterpret_cast<uint32_t*>(p);
}

void paint_gap(char* top, char* sp) {
  uint32_t* p = gap_start(top);
  uint32_t* e = reinterpret_cast<uint32_t*>(sp - 64);
  g_painted_from = p;
  while (p < e)
    *p++ = kPaint;
}

char* stack_low(char* top, char* sp) {
  uint32_t* p = g_painted_from;
  if (!p)
    return sp;
  uint32_t* lo = gap_start(top);
  if (p < lo)
    p = lo;
  while (reinterpret_cast<char*>(p) < sp && *p == kPaint)
    p++;
  return reinterpret_cast<char*>(p);
}

void report_refusals() {
  static uint32_t reported = 0;
  char line[160];
  if (wio_sbrk_stats()->refusals != reported &&
      wio_sbrk_describe(line, sizeof(line)) > 0) {
    reported = wio_sbrk_stats()->refusals;
    wio_diag_printf("%s\n", line);
  }
}

// After the last probe: the reserve has to cover this.
void report_stack() {
  const uintptr_t floor = wio_sbrk_stats()->floor;
  const uintptr_t low = reinterpret_cast<uintptr_t>(g_stack_low);
  wio_diag_printf(
      "[Wio] stack: deepest 0x%lx, %ld bytes below the lowest growth's stack "
      "pointer 0x%lx (reserve %u)\n",
      static_cast<unsigned long>(low),
      static_cast<long>(floor) - static_cast<long>(low),
      static_cast<unsigned long>(floor),
      static_cast<unsigned>(wio_sbrk_reserve()));
}

void probe(const char* phase) {
  struct mallinfo mi = mallinfo();
  char* sp;
  __asm__ volatile("mov %0, sp" : "=r"(sp));
  char* top = static_cast<char*>(_sbrk(0));
  char* low = stack_low(top, sp);
  if (!g_stack_low || low < g_stack_low)
    g_stack_low = low;
  wio_diag_printf(
      "P %s f=%ld sbrk=%u inuse=%u free=%u sp_gap=%u stack_max=%u "
      "stack_phase=%u big_new=%u/%u",
      phase, g_frame, static_cast<unsigned>(top - &__end__),
      static_cast<unsigned>(mi.uordblks), static_cast<unsigned>(mi.fordblks),
      static_cast<unsigned>(sp - top),
      static_cast<unsigned>(&__StackTop - g_stack_low),
      static_cast<unsigned>(&__StackTop - low),
      static_cast<unsigned>(g_big_new), g_big_new_n);
#ifndef NFCX_MRUBY_COMPAT_H
  if (g_mrb && g_census) {
    Census c{};
    mrb_objspace_each_objects(g_mrb, census_each, &c);
    mi = mallinfo();
    wio_diag_printf(" gc_inuse=%u ivc=%u ivo=%u str=%u ary=%u mt=%u tt",
                    static_cast<unsigned>(mi.uordblks), c.ivc, c.ivo,
                    c.str_heap, c.ary_heap, c.mt_bytes);
    for (int t = 0; t < MRB_TT_MAXDEFINE; ++t)
      if (c.tt[t])
        wio_diag_printf(" %d:%u", t, static_cast<unsigned>(c.tt[t]));
  }
#endif
#ifdef NFCX_MRUBY_COMPAT_H
  // The collector's live objects by mruby type (mrbbc_gc_type_counts): what the
  // heap's pooled chunks hold.
  {
    size_t live[13], allocs[13];
    mrbbc_gc_type_counts(live, allocs);
    wio_diag_printf(
        " gcl=int:%u str:%u ary:%u hash:%u obj:%u cls:%u proc:%u data:%u "
        "flt:%u",
        static_cast<unsigned>(live[3]), static_cast<unsigned>(live[4]),
        static_cast<unsigned>(live[5]), static_cast<unsigned>(live[6]),
        static_cast<unsigned>(live[7]), static_cast<unsigned>(live[8]),
        static_cast<unsigned>(live[10]), static_cast<unsigned>(live[11]),
        static_cast<unsigned>(live[12]));
  }
  // The pool's free cells by size (mrbbc_pool_stats): what malloc cannot use.
  {
    size_t ps[12];
    mrbbc_pool_stats(ps);
    wio_diag_printf(
        " pool=chunks:%u free:%u tail:%u big:%u cls:%u/%u/%u/%u/%u/%u",
        static_cast<unsigned>(ps[0]), static_cast<unsigned>(ps[1]),
        static_cast<unsigned>(ps[2]), static_cast<unsigned>(ps[3]),
        static_cast<unsigned>(ps[4]), static_cast<unsigned>(ps[5]),
        static_cast<unsigned>(ps[6]), static_cast<unsigned>(ps[7]),
        static_cast<unsigned>(ps[8]), static_cast<unsigned>(ps[9]));
  }
#endif
  wio_diag_write("\n", 1);
  report_refusals();
  if (wio_heapwalk_probe)
    wio_heapwalk_probe(phase, g_frame);
  __asm__ volatile("mov %0, sp" : "=r"(sp));
  paint_gap(static_cast<char*>(_sbrk(0)), sp);
}

// HARNESS_SYM: the C++ Wio build has no names to intern a symbol by
// (MRB_NO_PRESYM_NAMES), so it names them with MRB_SYM; the mrbbc build's
// presym list does not have the harness's names, so it interns them.
#ifdef NFCX_MRUBY_COMPAT_H
#define HARNESS_SYM(name) mrb_intern_lit(g_mrb, #name)
#else
#define HARNESS_SYM(name) MRB_SYM(name)
#endif

void report_exc(const char* where) {
#ifdef NFCX_MRUBY_COMPAT_H  // no Exception#inspect to call from C there
  char why[160];
  wio_game_describe_exc(g_mrb, why, sizeof why);
  wio_diag_printf("EXC %s %s\n", where, why);
#else
  mrb_value exc = mrb_obj_value(g_mrb->exc);
  g_mrb->exc = nullptr;
  mrb_value s = mrb_inspect(g_mrb, exc);
  if (g_mrb->exc) {
    g_mrb->exc = nullptr;
    wio_diag_printf("EXC %s (uninspectable)\n", where);
    return;
  }
  wio_diag_printf("EXC %s %.*s\n", where, static_cast<int>(RSTRING_LEN(s)),
                  RSTRING_PTR(s));
#endif
}

// A keys= name's RGSS::Input constant, matched by its text: a Wio build has no
// symbol names to intern one by (MRB_NO_PRESYM_NAMES). 0 for any other name.
mrb_sym input_key(const char* k, size_t n) {
#define WIO_KEY(name)        \
  {                          \
    #name, HARNESS_SYM(name) \
  }
  static const struct {
    const char* name;
    mrb_sym sym;
  } keys[] = {
      WIO_KEY(UP),    WIO_KEY(DOWN),     WIO_KEY(LEFT),   WIO_KEY(RIGHT),
      WIO_KEY(A),     WIO_KEY(B),        WIO_KEY(C),      WIO_KEY(X),
      WIO_KEY(Y),     WIO_KEY(Z),        WIO_KEY(L),      WIO_KEY(R),
      WIO_KEY(SHIFT), WIO_KEY(CTRL),     WIO_KEY(ALT),    WIO_KEY(F5),
      WIO_KEY(F6),    WIO_KEY(F7),       WIO_KEY(F8),     WIO_KEY(F9),
      WIO_KEY(F12),   WIO_KEY(N0),       WIO_KEY(N1),     WIO_KEY(N2),
      WIO_KEY(N3),    WIO_KEY(N4),       WIO_KEY(N5),     WIO_KEY(N6),
      WIO_KEY(N7),    WIO_KEY(N8),       WIO_KEY(N9),     WIO_KEY(PLUS),
      WIO_KEY(MINUS), WIO_KEY(MULTIPLY), WIO_KEY(DIVIDE), WIO_KEY(PERIOD),
  };
#undef WIO_KEY
  for (const auto& key : keys) {
    if (std::strlen(key.name) == n && std::strncmp(key.name, k, n) == 0)
      return key.sym;
  }
  return 0;
}

// The key taps of the config's keys=.
void tap_keys() {
  // It runs every frame: no lookup at all without keys, and by symbol, not by
  // name, with them.
  if (!*g_keys)
    return;
  RClass* input = mrb_module_get_under_id(
      g_mrb, mrb_module_get_id(g_mrb, HARNESS_SYM(RGSS)), HARNESS_SYM(Input));
  for (const char* p = g_keys; *p;) {
    long f = strtol(p, const_cast<char**>(&p), 10);
    if (*p != ':')
      break;
    const char* k = ++p;
    while (*p && *p != ',')
      ++p;
    const mrb_sym name = input_key(k, static_cast<size_t>(p - k));
    if (name && (f == g_frame || f == g_frame - 1)) {
      mrb_value key = mrb_const_get(g_mrb, mrb_obj_value(input), name);
      mrb_funcall_id(g_mrb, mrb_obj_value(input),
                     f == g_frame ? HARNESS_SYM(press) : HARNESS_SYM(release),
                     1, key);
    }
    if (*p == ',')
      ++p;
  }
}

// A phase line whenever the scene changes.
void track_scene() {
  char scene[64];
  if (wio_game_scene(g_mrb, scene, sizeof(scene))) {
    char phase[96];
    std::snprintf(phase, sizeof(phase), "scene:%s", scene);
    probe(phase);
  }
}

}  // namespace

void wio_game_big_new(long bytes) {
  g_big_new += bytes;
  g_big_new_n += bytes > 0 ? 1 : -1;
}

void wio_game_out_of_memory(size_t bytes) {
  wio_diag_printf("OOM operator new %u bytes\n", static_cast<unsigned>(bytes));
  probe("oom");
  report_stack();
  g_result = kFailOom;
  halt();
}

void setup(void) {
  wio_qspi_xip_require();
  g_result = kRunning;
  if (!wio_game_rom_config("frames", g_keys, sizeof(g_keys))) {
    g_result = kNoRom;
    return;
  }
  g_frames = config_long("frames", 600);
  g_every = config_long("every", 0);
  g_census = config_long("census", 1) != 0;
  if (!wio_game_rom_config("keys", g_keys, sizeof(g_keys)))
    g_keys[0] = '\0';
  if (const long hog = config_long("hog", 0)) {
    // Held for the whole run; volatile, or the unused block is optimised out.
    static void* volatile held;
    held = malloc(static_cast<size_t>(hog));
    wio_diag_printf("[Wio] hog: %ld bytes %s\n", hog,
                    held ? "held" : "refused");
  }
  if (config_long("guard_test", 0)) {
    // STACK_GUARD (wio_sbrk.cxx): a store into the region above the heap's top
    // faults.
    *reinterpret_cast<volatile uint32_t*>(wio_sbrk_stats()->guard_end - 4) = 0;
    wio_diag_printf("[Wio] guard_test: the store did not fault\n");
  }
  probe("setup");
  // A fatal error ends in exit() (mrbbc's uncaught NoMemoryError), whose _exit
  // spins: the run is over, so renode_game.bash stops at once.
  atexit([] {
    if (g_result != kRunning)
      return;
    probe("exit");
    report_stack();
    wio_diag_printf("STOP frame=%ld reason=exit\n", g_frame);
    g_result = kFailExit;
  });
  wio_game_files_begin();
  const bool from_sd = wio_sd_state() == WIO_SD_GAME;
  probe("sd");

  wio_display_set_flush_hook(flush_hook);
  wio_display_begin(320, 240);
  if (config_long("framehash", 0) != 0) {
    g_fh = true;
    wio_display_draw_every_frame();
  }
  wio_input_init();

  if (rgss_wio_mrb_state_size() != sizeof(mrb_state)) {
    wio_diag_printf("[Wio] mrb_state is %u bytes in libmruby, %u here\n",
                    rgss_wio_mrb_state_size(),
                    static_cast<unsigned>(sizeof(mrb_state)));
    g_result = kFailBoot;
    return;
  }
  WioGameOptions opt;
  opt.new_game = config_long("new_game", 1) != 0;
  opt.preview_map = config_long("preview_map", 0);
  opt.battle_troop = config_long("battle_troop", 0);
  opt.battle_play = config_long("battle_play", 0) != 0;
  opt.eager_db = config_long("eager_db", 0) != 0;
  opt.eager_ce = config_long("eager_ce", 0) != 0;
  opt.release_map_view = config_long("release_map_view", 1) != 0;
  static char view_test[64];
  if (!wio_game_rom_config("view_test", view_test, sizeof(view_test)))
    view_test[0] = '\0';
  opt.view_test = view_test;
  opt.cache_ldb = config_long("cache_ldb", WIO_FILE_CACHE_LDB) != 0;
  opt.no_render_wait = true;
  opt.gc_step = static_cast<int>(config_long("gc_step", WIO_GC_STEP_RATIO));
  opt.gc_interval =
      static_cast<int>(config_long("gc_interval", WIO_GC_INTERVAL_RATIO));
  opt.opened = wio_heapwalk_begin;
  const char* step = "";
  g_mrb = wio_game_open(opt, &step);
  if (!g_mrb) {
    g_result = kFailBoot;
    return;
  }
  if (g_mrb->exc) {
    report_exc(step);
    probe("failed");
    report_stack();
    g_result = kFailBoot;
    return;
  }
  probe("init");
  // The ROM class graph is the VM's: under mrbbc there are no classes to dump.
#ifndef NFCX_MRUBY_COMPAT_H
  if (config_long("rom_graph", 0) != 0) {
    static const char* const ram_classes[] = {ROM_GRAPH_RAM_CLASSES, nullptr};
    mrb_rom_graph_dump(g_mrb, rom_graph_line, nullptr, ram_classes);
    wio_diag_printf(
        "ROM_GRAPH %u bytes (%s)%s\n", static_cast<unsigned>(g_rom_graph_len),
        mrb_rom_graph_active(g_mrb) ? "on the graph" : "heap classes",
        g_rom_graph_full ? " TRUNCATED" : "");
    rom_graph_flush(g_rom_graph_full ? 0 : g_rom_graph_len);
    g_result = g_rom_graph_full ? kFailBoot : kDone;
    return;
  }
#endif

  if (!wio_game_new(g_mrb, opt, from_sd)) {
    report_exc("RPG2k.new");
    probe("failed");
    report_stack();
    g_result = kFailNew;
    return;
  }
  probe("new");
}

void loop(void) {
  if (g_result != kRunning)
    halt();
  if (g_frame >= g_frames) {
    probe("end");
#ifdef MRBBC_CSLOT_PROFILE
    for (int i = 0; i < mrbbc_cslot_count(); ++i)
      if (const unsigned n = mrbbc_cslot_hit_count(i))
        wio_diag_printf("CSLOT %d %u\n", i, n);
#endif
    mrb_full_gc(g_mrb);
    probe("end_gc");
    wio_image_cache_report();
    report_stack();
    wio_diag_printf("DONE frames=%ld\n", g_frame);
    g_result = kDone;
    return;
  }
  if (wio_heapwalk_frame)
    wio_heapwalk_frame(g_frame);
  track_scene();
  // tap_keys' results go to the GC arena, as main_loop's do.
  const int ai = mrb_gc_arena_save(g_mrb);
  tap_keys();
  mrb_gc_arena_restore(g_mrb, ai);
  if (!wio_game_frame(g_mrb)) {
    const bool clean = wio_game_exited(g_mrb);
    if (!clean)
      report_exc("main_loop");
    probe("stop");
    report_stack();
    wio_diag_printf("STOP frame=%ld reason=%s\n", g_frame,
                    clean ? "exit" : "error");
    g_result = clean ? kDone : kFailFrame;
    return;
  }
  if (g_fh)
    fh_frame(g_frame);
  ++g_frame;
  if (g_every > 0 && g_frame % g_every == 0) {
    char phase[32];
    std::snprintf(phase, sizeof(phase), "frame%ld", g_frame);
    probe(phase);
  }
}
