// /v99/engine.bin: the closed-world RPG2000/2003 engine on the V99, playing the
// game in the card's /rpg2k folder, or the folder the loader's game list picked
// (/v99/game.txt). Returns to the loader when the game ends. Each boot step is
// on screen before it runs, so a hang names itself; errors also go to
// /v99/engine.log.
#include "v99_games.hxx"
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/error.h>
#include <mruby/presym.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include "lcf_file_map.h"

#include <fcntl.h>
#include <malloc.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <new>

extern "C" {
void rpg_maker_init_shared_gems(mrb_state* mrb);
void rpg_maker_init_rpg2k_gem(mrb_state* mrb);
bool rgss_oom_gc(void);
void* mrbbc_pool_native_alloc(size_t n);
int mrbbc_pool_native_free(void* p);
void mrbbc_entry_RPG2k_initialize(mrb_value*, mrb_value*, mrb_value*);
void mrbbc_entry_RPG2k_main_loop(mrb_value*, mrb_value*, mrb_value*);
void __register_frame_info(const void*, void*);
void __deregister_frame_info(const void*);
extern char __eh_frame_start[], __end__[], __heap_end[], __stack_top[];
extern void (*__init_array_start[])(), (*__init_array_end[])();
void v99_engine_fault();
void v99_engine_crashed();
uint32_t v99_engine_fault_regs[4];
extern int __real_write(int, const void*, size_t);
uint32_t __real__Z10v99_millisv();
void __real__Z9v99_delaym(uint32_t);
void* __dso_handle = nullptr;
size_t v99_engine_heap_used();
size_t v99_engine_heap_free();
}

namespace {

constexpr uint16_t kWhite = 0xffff, kRed = 0xf800, kYellow = 0xffe0,
                   kGrey = 0x8410, kGreen = 0x07e0;
// The game folder: /rpg2k itself, or the folder the loader's game list picked
// (/v99/game.txt, see read_handoff).
char g_root[kGameName + 8] = "/rpg2k";

// -- log: the last stderr/stdout lines, kept for the stop screen and the card
// --

char g_log[4096];
size_t g_log_len = 0;
bool g_log_file = false;
}  // namespace

// set by v99_engine_fault
extern "C" {
volatile uint32_t v99_engine_unaligned_pc;
}

namespace {
bool g_log_dirty = false;

void log_put(const char* p, size_t n) {
  if (n >= sizeof(g_log) / 2) {
    p += n - sizeof(g_log) / 2;
    n = sizeof(g_log) / 2;
  }
  if (g_log_len + n > sizeof(g_log)) {
    const size_t drop = sizeof(g_log) / 2;
    std::memmove(g_log, g_log + drop, g_log_len - drop);
    g_log_len -= drop;
  }
  std::memcpy(g_log + g_log_len, p, n);
  g_log_len += n;
  g_log_dirty = true;
}

// Rewritten whole each time: no handle stays open (the firmware allows few).
void log_save() {
  if (!g_log_file)
    return;
  g_log_dirty = false;
  const int fd = open("/v99/engine.log", O_WRONLY | O_CREAT | O_TRUNC, 0666);
  if (fd < 0)
    return;
  write(fd, g_log, g_log_len);
  close(fd);
}

void logf(const char* fmt, ...) {
  char buf[200];
  va_list ap;
  va_start(ap, fmt);
  const int n = std::vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  if (n > 0) {
    log_put(buf, static_cast<size_t>(n) < sizeof(buf) ? static_cast<size_t>(n)
                                                      : sizeof(buf) - 1);
    log_put("\n", 1);
  }
}

}  // namespace

namespace {

// -- screen --

int g_row = 0;

void clear_screen() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
  g_row = 0;
}

void say(uint16_t color, const char* text) {
  if (g_row > 220)
    clear_screen();
  wio_display_text(160, 8 + g_row, color, 0, text);
  g_row += 12;
  v99_lcd_present();
}

// MAPPED_LCF (include/lcf_file_map.h): the database and map tree are loaded
// once and parsed where they lie, as the Wio does from flash, so their strings
// are not copied again. Maps are not mapped: nothing would ever free them.
const void* map_lcf(const char* path, size_t* len) {
  static struct {
    char path[64];
    void* data;
    size_t len;
  } mapped[2];
  const size_t n = std::strlen(path);
  if (n < 4 || n >= sizeof(mapped[0].path) ||
      (strcasecmp(path + n - 4, ".ldb") && strcasecmp(path + n - 4, ".lmt")))
    return nullptr;
  auto* m = mapped;
  while (m != mapped + 2 && m->data && std::strcmp(m->path, path))
    ++m;
  if (m == mapped + 2)
    return nullptr;
  if (!m->data) {
    void* data = nullptr;
    size_t size = 0;
    if (!strcasecmp(path + n - 4, ".ldb")) {
      // EXTERNAL_CHUNKS: the troops and battle animations, most of a large
      // database, stay on the card until a row is used.
      static const int kTables[] = {15, 19};
      data = const_cast<void*>(lcf_map_without(path, kTables, 2, &size));
    } else {
      const int fd = open(path, O_RDONLY);
      struct stat st;
      if (fd < 0)
        return nullptr;
      size = !fstat(fd, &st) ? static_cast<size_t>(st.st_size) : 0;
      data = size ? std::malloc(size) : nullptr;
      const bool ok = data && read(fd, data, size) == st.st_size;
      close(fd);
      if (!ok) {
        std::free(data);
        data = nullptr;
      }
    }
    if (!data) {
      logf("[V99] %s not mapped, read instead", path);
      return nullptr;
    }
    std::strcpy(m->path, path);
    m->data = data;
    m->len = size;
    logf("[V99] %s mapped, %u bytes", path, static_cast<unsigned>(m->len));
  }
  *len = m->len;
  return m->data;
}

void step(const char* name) {
  logf("[V99] %s (heap %u)", name,
       static_cast<unsigned>(v99_engine_heap_used()));
  say(kWhite, name);
  log_save();
  __real__Z9v99_delaym(10);  // lets the firmware's other tasks run
}

// Lines of up to 38 characters (the text is 8 pixels a character).
void say_wrapped(uint16_t color, const char* text, size_t n) {
  while (n && g_row <= 220) {
    char line[39];
    size_t len = 0;
    while (n && len < sizeof(line) - 1 && *text != '\n') {
      line[len++] = *text++;
      --n;
    }
    if (n && *text == '\n') {
      ++text;
      --n;
    }
    line[len] = 0;
    say(color, line);
  }
}

[[noreturn]] void stop(const char* title, const char* detail) {
  static bool stopping = false;
  if (!stopping) {
    stopping = true;
    // saved before drawing: the screen may be what is broken
    logf("[V99] STOPPED: %s: %s", title, detail);
    clear_screen();
    say(kRed, title);
    say_wrapped(kWhite, detail, std::strlen(detail));
    char mem[64];
    std::snprintf(mem, sizeof(mem), "HEAP %u IN USE %u FREE",
                  static_cast<unsigned>(v99_engine_heap_used()),
                  static_cast<unsigned>(v99_engine_heap_free()));
    say(kYellow, mem);
    // the end of the log, from a line start
    size_t at = g_log_len > 38 * 8 ? g_log_len - 38 * 8 : 0;
    while (at && at < g_log_len && g_log[at - 1] != '\n')
      ++at;
    say_wrapped(kGrey, g_log + at, g_log_len - at);
    say(kYellow, "PRESS RESET");
    log_save();
  }
  for (;;)
    __real__Z9v99_delaym(1000);
}

// -- clock: the firmware's tick is checked at boot and scaled, or faked --

uint32_t g_ticks_per_500 = 500;  // 0: the tick does not move
uint32_t g_fake_ms = 0;

void check_clock() {
  const uint32_t t0 = __real__Z10v99_millisv();
  __real__Z9v99_delaym(500);
  g_ticks_per_500 = __real__Z10v99_millisv() - t0;
  char text[48];
  std::snprintf(text, sizeof(text), "CLOCK %u TICKS IN 500 MS",
                static_cast<unsigned>(g_ticks_per_500));
  logf("[V99] %s", text);
  say(g_ticks_per_500 > 400 && g_ticks_per_500 < 600 ? kGreen : kYellow, text);
}

// -- exceptions --

// Route the firmware vectors that go to its default handler (and so hang) to
// ours. Its table is the first words of the stock image.
void hook_faults() {
  volatile uint32_t* const vectors =
      reinterpret_cast<volatile uint32_t*>(0x38000000);
  constexpr uint32_t kDefault = 0x380009b8;
  for (int i = 1; i < 32; ++i)
    if (vectors[i] == kDefault)
      vectors[i] = reinterpret_cast<uint32_t>(&v99_engine_fault);
  // the CPU reads vectors from memory: clean and invalidate the whole cache
  // (CK803 CIR)
  *reinterpret_cast<volatile uint32_t*>(0xe000f004) = 0x5;
  __asm__ volatile("sync" ::: "memory");
}

bool psram_ok() {
  auto* const from = reinterpret_cast<volatile uint32_t*>(__end__);
  auto* const to = reinterpret_cast<volatile uint32_t*>(__heap_end);
  for (volatile uint32_t* p = from; p < to; ++p)
    *p = reinterpret_cast<uint32_t>(p) ^ 0x5a5a5a5au;
  for (volatile uint32_t* p = from; p < to; ++p)
    if (*p != (reinterpret_cast<uint32_t>(p) ^ 0x5a5a5a5au)) {
      logf("[V99] PSRAM bad at %08x",
           static_cast<unsigned>(reinterpret_cast<uint32_t>(p)));
      return false;
    }
  return true;
}

// -- engine --

mrb_value g_game = mrb_nil_value();
mrb_state* g_mrb = nullptr;

void describe_exc(mrb_state* M, char* buf, size_t cap) {
  const mrb_value e = mrb_obj_value(M->exc);
  M->exc = nullptr;
  // Naming the message cannot allocate: a NoMemoryError must still be shown.
  RBasic* mesg = mrb_exc_ptr(e)->mesg;
  int len = 0;
  const char* text = "";
  if (mesg && mesg->tt == MRB_TT_STRING) {
    const mrb_value m = mrb_obj_value(mesg);
    len = static_cast<int>(RSTRING_LEN(m));
    text = RSTRING_PTR(m);
  }
  std::snprintf(buf, cap, "%s: %.*s", mrb_obj_classname(M, e), len, text);
}

void check_exc(const char* title) {
  if (!g_mrb->exc)
    return;
  char text[240];
  describe_exc(g_mrb, text, sizeof(text));
  stop(title, text);
}

// mrbbc frees nothing outside mrbbc_run_status, which also marks where its
// scan of the C stack ends.
template <class Body>
void in_run(mrb_state* M, Body body) {
  static Body* pending;
  pending = &body;
  mrb_value ret = mrb_nil_value();
  MrbbcCallError error;
  if (mrbbc_run_status([](mrb_value*) { (*pending)(); }, &ret, &error) !=
      MRBBC_RUN_OK)
    M->exc = mrb_obj_ptr(nfcx_error_object(M, &error));
}

// A raise in a gem's init is a C++ throw: run_step catches it.
bool run_step(mrb_state* M, mrb_protect_error_func* body) {
  mrb_bool failed = FALSE;
  const mrb_value exc = mrb_protect_error(M, body, nullptr, &failed);
  if (failed)
    M->exc = mrb_obj_ptr(exc);
  return !failed;
}

mrb_value init_shared_gems(mrb_state* M, void*) {
  rpg_maker_init_shared_gems(M);
  return mrb_nil_value();
}
mrb_value init_rpg2k_gem(mrb_state* M, void*) {
  rpg_maker_init_rpg2k_gem(M);
  return mrb_nil_value();
}

void set_const(mrb_state* M, mrb_sym name, mrb_value v) {
  mrb_const_set(M, mrb_obj_value(M->object_class), name, v);
}

void new_game() {
  mrb_state* M = g_mrb;
  wio_display_attach(M);
  const int boot_ai = mrb_gc_arena_save(M);
  set_const(M, MRB_SYM(GAME_DIR), mrb_str_new_cstr(M, g_root));
  set_const(M, MRB_SYM(RTP_DIR), mrb_str_new_cstr(M, ""));
  set_const(M, MRB_SYM(TEST_PLAY), mrb_false_value());
  set_const(M, MRB_SYM(NO_RENDER_WAIT), mrb_false_value());
  set_const(M, MRB_SYM(RPG2K_NEW_GAME), mrb_false_value());
  set_const(M, MRB_SYM(RPG2K_CONTINUE), mrb_false_value());
  set_const(M, MRB_SYM(RPG2K_PREVIEW_MAP), mrb_fixnum_value(0));
  set_const(M, MRB_SYM(RPG2K_BATTLE_TROOP), mrb_fixnum_value(0));
  set_const(M, MRB_SYM(RPG2K_BATTLE_PLAY), mrb_false_value());
  set_const(M, mrb_intern_lit(M, "RPG2K_VIEW_TEST"), mrb_str_new_cstr(M, ""));
  set_const(M, mrb_intern_lit(M, "RPG2K_RELEASE_MAP_VIEW"), mrb_true_value());
  set_const(M, mrb_intern_lit(M, "RPG2K_SMALL_IMAGE_CACHE"), mrb_true_value());

  mrb_value args = mrb_ary_new(M);
  RObject* object = mrb_obj_alloc(M, MRB_TT_OBJECT, mrb_class_get(M, "RPG2k"));
  mrb_value init_args[] = {object->v, args};
  mrb_value ignored = mrb_nil_value();
  mrb_value block = mrb_nil_value();
  mrbbc_entry_RPG2k_initialize(&ignored, init_args, &block);
  g_game = object->v;
  if (M->exc)
    return;
  mrb_gc_register(M, g_game);
  mrb_gc_arena_restore(M, boot_ai);
}

// MRBBC_RUN_OK, _ERROR (M->exc is set) or _EXIT (the game quit).
int frame() {
  mrb_state* M = g_mrb;
  const int ai = mrb_gc_arena_save(M);
  mrb_value result = mrb_nil_value();
  MrbbcCallError error;
  const int status = mrbbc_run_status(
      [](mrb_value* ret) {
        mrb_value self = g_game;
        mrb_value block = mrb_nil_value();
        mrbbc_entry_RPG2k_main_loop(ret, &self, &block);
      },
      &result, &error);
  if (status == MRBBC_RUN_ERROR)
    M->exc = mrb_obj_ptr(nfcx_error_object(M, &error));
  mrb_gc_arena_restore(M, ai);
  return status;
}

// The button that picked engine.bin in the loader must not reach the title.
void wait_release() {
  for (int i = 0; i < 300 && wio_input_scan(); ++i)
    __real__Z9v99_delaym(10);
}

// The loader's game list writes the folder it picked to /v99/game.txt. Without
// that file (the program menu started the engine), or with an empty one, the
// card's root is played.
void read_handoff() {
  const int fd = open("/v99/game.txt", O_RDONLY);
  if (fd < 0)
    return;
  char text[kGameName + 8];
  const ssize_t n = read(fd, text, sizeof(text));
  close(fd);
  if (n < 0) {
    logf("[V99] /v99/game.txt unreadable, playing %s", g_root);
    return;
  }
  GameName picked[kMaxGames];
  if (parse_games(text, static_cast<size_t>(n), picked) == 0)
    return;
  std::snprintf(g_root, sizeof(g_root), "/rpg2k/%s", picked[0].text);
  logf("[V99] game folder %s", g_root);
}

void v99_prof_report_call(uint32_t);
// Returns when the game has ended, so the loader can show its list again.
void run() {
  clear_screen();
  say(kWhite, "RPG2K ON V99");
  char text[64];
  std::snprintf(text, sizeof(text), "PSRAM HEAP %u KB",
                static_cast<unsigned>((__heap_end - __end__) / 1024));
  logf("[V99] %s", text);
  say(kGrey, text);
  if (!psram_ok())
    stop("PSRAM TEST FAILED", "The memory above the program is not usable.");
  check_clock();

  say(kWhite, "C++ CONSTRUCTORS");
  static uintptr_t eh_object[16];
  __register_frame_info(__eh_frame_start, eh_object);
  for (auto* f = __init_array_start; f < __init_array_end; ++f)
    (*f)();
  std::setvbuf(stderr, nullptr, _IONBF, 0);
  std::setvbuf(stdout, nullptr, _IOLBF, 256);
  g_log_file = true;
  {
    uint32_t psr, vbr;
    __asm__ volatile("mfcr %0, cr<0, 0>\n\tmfcr %1, cr<1, 0>"
                     : "=r"(psr), "=r"(vbr));
    logf("[V99] PSR %08x VBR %08x", static_cast<unsigned>(psr),
         static_cast<unsigned>(vbr));
  }

  read_handoff();
  char ldb[kGameName + 32], card[kGameName + 40];
  std::snprintf(ldb, sizeof(ldb), "%s/RPG_RT.ldb", g_root);
  std::snprintf(card, sizeof(card), "CARD: %s", ldb);
  step(card);
  const int fd = open(ldb, O_RDONLY);
  if (fd < 0)
    stop("NO GAME",
         "Put the game folder's contents in the game folder on the card "
         "(RPG_RT.ldb, RPG_RT.lmt, Title, ...).");
  close(fd);

  step("DISPLAY");
  if (!wio_display_begin(320, 240))
    stop("CANNOT START", "no display");
  wio_input_init();

  lcf_set_file_map(map_lcf);

  step("ENGINE: mrb_open");
  g_mrb = mrb_open_core();
  if (!g_mrb || g_mrb->exc)
    stop("CANNOT START", "mrb_open_core failed");
  step("ENGINE: gems");
  in_run(g_mrb, [] {
    if (run_step(g_mrb, init_shared_gems))
      run_step(g_mrb, init_rpg2k_gem);
  });
  check_exc("ENGINE START FAILED");

  step("RPG2k.new");
  in_run(g_mrb, [] { new_game(); });
  check_exc("RPG2k.new FAILED");

  step("FIRST FRAME");
  wait_release();
  logf("[V99] heap %u before the first frame",
       static_cast<unsigned>(v99_engine_heap_used()));
  log_save();
  uint32_t frames = 0, saved = v99_millis();
  for (;;) {
    const int status = frame();
    if (status == MRBBC_RUN_EXIT) {
      // The game chose Shutdown. Its frame registration goes too: the next
      // entry registers it again.
      logf("[V99] the game ended: back to the game list");
      log_save();
      __deregister_frame_info(__eh_frame_start);
      return;
    }
    check_exc("THE GAME STOPPED");
    ++frames;
    v99_prof_report_call(frames);
    if (frames == 1 || frames == 120) {
      logf("[V99] frame %u at %u ms, heap %u", static_cast<unsigned>(frames),
           static_cast<unsigned>(v99_millis()),
           static_cast<unsigned>(v99_engine_heap_used()));
    }
    if (v99_engine_unaligned_pc) {
      logf("[V99] unaligned access at %08x, allowed from here",
           static_cast<unsigned>(v99_engine_unaligned_pc));
      v99_engine_unaligned_pc = 0;
    }
    // the card is slow to write: what the game logged, at most every 2 s
    if (g_log_dirty && v99_millis() - saved >= 2000) {
      saved = v99_millis();
      log_save();
    }
  }
}

}  // namespace

// -- PROFILE BUILD ONLY --
extern "C" {
void v99_prof_tick();
uint32_t v99_prof_buckets[10240];
uint32_t __real__Z16v99_lcd_presentv();
void __real__Z16v99_lcd_presentv_();
static uint32_t prof_present_ms;
uint32_t prof_sleep_ms;
void v99_prof_sleep_add(uint32_t ms) {
  prof_sleep_ms += ms;
}
static uint32_t prof_read_ms, prof_reads, prof_read_bytes, prof_opens;
void __wrap__Z15v99_lcd_presentv();
void __real__Z15v99_lcd_presentv();
void __wrap__Z15v99_lcd_presentv() {
  const uint32_t t = __real__Z10v99_millisv();
  __real__Z15v99_lcd_presentv();
  prof_present_ms += __real__Z10v99_millisv() - t;
}
ssize_t __real_read(int fd, void* buf, size_t n);
ssize_t __wrap_read(int fd, void* buf, size_t n) {
  const uint32_t t = __real__Z10v99_millisv();
  const ssize_t got = __real_read(fd, buf, n);
  prof_read_ms += __real__Z10v99_millisv() - t;
  ++prof_reads;
  prof_read_bytes += got > 0 ? static_cast<uint32_t>(got) : 0;
  return got;
}
int __real_open(const char* path, int flags, ...);
int __wrap_open(const char* path, int flags, ...) {
  ++prof_opens;
  return __real_open(path, flags, 0666);
}
}

static void prof_start() {
  *reinterpret_cast<volatile uint32_t*>(0x38000000 + 57 * 4) =
      reinterpret_cast<uint32_t>(&v99_prof_tick);
  *reinterpret_cast<volatile uint32_t*>(0xe000f004) = 0x5;
  __asm__ volatile("sync" ::: "memory");
}

static void prof_report(uint32_t frames) {
  static uint32_t last_ms, last_frames;
  const uint32_t now = __real__Z10v99_millisv();
  if (now - last_ms < 10000)
    return;
  logf(
      "[V99] perf: %u frames in %u ms, sleep %u present %u read %u ms (%u "
      "reads, %u bytes, %u opens)",
      static_cast<unsigned>(frames - last_frames),
      static_cast<unsigned>(now - last_ms),
      static_cast<unsigned>(prof_sleep_ms),
      static_cast<unsigned>(prof_present_ms),
      static_cast<unsigned>(prof_read_ms), static_cast<unsigned>(prof_reads),
      static_cast<unsigned>(prof_read_bytes),
      static_cast<unsigned>(prof_opens));
  log_save();
  const int fd =
      __real_open("/v99/profile.bin", O_WRONLY | O_CREAT | O_TRUNC, 0666);
  if (fd >= 0) {
    write(fd, v99_prof_buckets, sizeof(v99_prof_buckets));
    close(fd);
  }
  prof_sleep_ms = prof_present_ms = prof_read_ms = prof_reads =
      prof_read_bytes = prof_opens = 0;
  last_frames = frames;
  last_ms = __real__Z10v99_millisv();
}

namespace {
void v99_prof_report_call(uint32_t f) {
  prof_report(f);
}
}  // namespace

extern "C" void v99_engine_main() {
  hook_faults();
  prof_start();
  run();
}

extern "C" void v99_engine_crashed() {
  static char text[160];
  std::snprintf(text, sizeof(text), "VECTOR %u AT PC %08x LR %08x SP %08x",
                static_cast<unsigned>((v99_engine_fault_regs[1] >> 16) & 0xff),
                static_cast<unsigned>(v99_engine_fault_regs[0]),
                static_cast<unsigned>(v99_engine_fault_regs[3]),
                static_cast<unsigned>(v99_engine_fault_regs[2]));
  stop("CPU FAULT", text);
}

// The clock the engine sees.
extern "C" uint32_t __wrap__Z10v99_millisv() {
  if (g_ticks_per_500 == 0)
    return ++g_fake_ms;
  const uint32_t t = __real__Z10v99_millisv();
  if (g_ticks_per_500 > 400 && g_ticks_per_500 < 600)
    return t;
  return static_cast<uint32_t>(static_cast<uint64_t>(t) * 500 /
                               g_ticks_per_500);
}
extern "C" void v99_prof_sleep_add(uint32_t ms);
extern "C" void __wrap__Z9v99_delaym(uint32_t ms) {
  g_fake_ms += ms;
  {
    const uint32_t t = __real__Z10v99_millisv();
    __real__Z9v99_delaym(ms);
    v99_prof_sleep_add(__real__Z10v99_millisv() - t);
  }
}

// libstdc++'s default terminate handler, replaced: its own pulls in the C++
// name demangler (~40 KB).
namespace __gnu_cxx {
void __verbose_terminate_handler() {
  stop("TERMINATE", "uncaught C++ exception");
}
}  // namespace __gnu_cxx

// -- allocation: as the Wio's operator new (app/wio/src/wio_game.cxx) --

void* operator new(size_t n) {
  void* p = malloc(n);
  if (!p && rgss_oom_gc()) {
    p = malloc(n);
    if (!p)
      p = mrbbc_pool_native_alloc(n);
  }
  if (!p) {
    char text[64];
    std::snprintf(text, sizeof(text), "operator new: no room for %u bytes",
                  static_cast<unsigned>(n));
    stop("OUT OF MEMORY", text);
  }
  return p;
}
void* operator new[](size_t n) {
  return operator new(n);
}
void operator delete(void* p) noexcept {
  if (p && mrbbc_pool_native_free(p))
    return;
  free(p);
}
void operator delete[](void* p) noexcept {
  operator delete(p);
}
void operator delete(void* p, size_t) noexcept {
  operator delete(p);
}
void operator delete[](void* p, size_t) noexcept {
  operator delete(p);
}

// -- newlib's system calls, under the names this toolchain's libc uses; the
// file ones are v99_files.cxx's --

extern "C" {

// BIG_BLOCKS: requests of kBig and more come from a first-fit region growing
// down from the top of the heap, so the small allocations below cannot split
// the space an image needs. Linked with --wrap=malloc,free,realloc,calloc;
// without it the region stays empty.
struct alignas(16) Big {
  size_t size, used;  // size includes the header
};
static constexpr size_t kBig = 16 * 1024;
static char* heap_top = __end__;
static char* big_low = __heap_end;

void* sbrk(ptrdiff_t incr) {
  if (incr > big_low - heap_top || incr < __end__ - heap_top) {
    errno = ENOMEM;
    return reinterpret_cast<void*>(-1);
  }
  char* const was = heap_top;
  heap_top += incr;
  return was;
}

extern void* __real_malloc(size_t n);
extern void __real_free(void* p);
extern void* __real_realloc(void* p, size_t n);

static Big* big_of(void* p) {
  return static_cast<Big*>(p) - 1;
}
static bool is_big(const void* p) {
  return static_cast<const char*>(p) >= big_low &&
         static_cast<const char*>(p) < __heap_end;
}
static size_t big_need(size_t n) {
  return (n + sizeof(Big) + 15) & ~size_t(15);
}
// Cuts the used block down to `need`, leaving the rest free when it could hold
// another big block.
static void big_split(Big* b, size_t need) {
  if (b->size - need < kBig)
    return;
  Big* rest = reinterpret_cast<Big*>(reinterpret_cast<char*>(b) + need);
  rest->size = b->size - need;
  rest->used = 0;
  b->size = need;
}

static void* big_alloc(size_t n) {
  if (n > static_cast<size_t>(__heap_end - heap_top))
    return nullptr;
  const size_t need = big_need(n);
  for (char* at = big_low; at < __heap_end;) {
    Big* b = reinterpret_cast<Big*>(at);
    if (!b->used && b->size >= need) {
      big_split(b, need);
      b->used = 1;
      return b + 1;
    }
    at += b->size;
  }
  if (need > static_cast<size_t>(big_low - heap_top))
    return nullptr;  // the caller reports it: pixel_alloc, operator new
  big_low -= need;
  Big* b = reinterpret_cast<Big*>(big_low);
  b->size = need;
  b->used = 1;
  return b + 1;
}

// Joins free neighbours and hands a free lowest block back to the gap.
static void big_coalesce() {
  for (char* at = big_low; at < __heap_end;) {
    Big* b = reinterpret_cast<Big*>(at);
    char* const next = at + b->size;
    if (!b->used && next < __heap_end && !reinterpret_cast<Big*>(next)->used) {
      b->size += reinterpret_cast<Big*>(next)->size;
      continue;
    }
    at = next;
  }
  if (big_low < __heap_end && !reinterpret_cast<Big*>(big_low)->used)
    big_low += reinterpret_cast<Big*>(big_low)->size;
}

static size_t big_used() {
  size_t used = 0;
  for (char* at = big_low; at < __heap_end;
       at += reinterpret_cast<Big*>(at)->size)
    if (reinterpret_cast<Big*>(at)->used)
      used += reinterpret_cast<Big*>(at)->size;
  return used;
}

size_t v99_engine_heap_used() {
  return mallinfo().uordblks + big_used();
}
size_t v99_engine_heap_free() {
  return mallinfo().fordblks + (big_low - heap_top) +
         (__heap_end - big_low - big_used());
}

void* __wrap_malloc(size_t n) {
  return n < kBig ? __real_malloc(n) : big_alloc(n);
}

void __wrap_free(void* p) {
  if (!p || !is_big(p)) {
    __real_free(p);
    return;
  }
  big_of(p)->used = 0;
  big_coalesce();
}

// A big block grows in place where it can (into a free block above, or the gap
// below), so a growing inflate buffer does not need the old and the new one at
// once.
void* __wrap_realloc(void* p, size_t n) {
  if (!p)
    return __wrap_malloc(n);
  const bool big = is_big(p);
  if (!big && n < kBig)
    return __real_realloc(p, n);
  const size_t old =
      big ? big_of(p)->size - sizeof(Big) : malloc_usable_size(p);
  if (big && n >= kBig && n <= static_cast<size_t>(__heap_end - __end__)) {
    Big* b = big_of(p);
    const size_t need = big_need(n);
    char* const next = reinterpret_cast<char*>(b) + b->size;
    if (need > b->size && next < __heap_end) {
      Big* after = reinterpret_cast<Big*>(next);
      if (!after->used && b->size + after->size >= need)
        b->size += after->size;
    }
    if (need <= b->size) {
      big_split(b, need);
      big_coalesce();
      return p;
    }
    const size_t more = need - b->size;
    if (reinterpret_cast<char*>(b) == big_low &&
        more <= static_cast<size_t>(big_low - heap_top)) {
      big_low -= more;
      std::memmove(big_low, b, sizeof(Big) + old);
      reinterpret_cast<Big*>(big_low)->size = need;
      return big_low + sizeof(Big);
    }
  }
  void* q = __wrap_malloc(n);
  if (q) {
    std::memcpy(q, p, n < old ? n : old);
    __wrap_free(p);
  }
  return q;
}

void* __wrap_calloc(size_t n, size_t each) {
  if (each && n > static_cast<size_t>(-1) / each)
    return nullptr;
  void* p = __wrap_malloc(n * each);
  if (p)
    std::memset(p, 0, n * each);
  return p;
}

// 0..2 are not files: stdout and stderr go to the log.
int __wrap_write(int fd, const void* buf, size_t n) {
  if (fd == 1 || fd == 2) {
    log_put(static_cast<const char*>(buf), n);
    return static_cast<int>(n);
  }
  return __real_write(fd, buf, n);
}

int stat(const char* path, struct stat* st) {
  const int fd = open(path, O_RDONLY);
  if (fd < 0)
    return -1;
  const int r = fstat(fd, st);
  close(fd);
  return r;
}
int link(const char*, const char*) {
  errno = ENOSYS;
  return -1;
}
int isatty(int fd) {
  return fd < 3;
}
int getpid() {
  return 1;
}
int kill(int, int sig) {
  char text[32];
  std::snprintf(text, sizeof(text), "signal %d", sig);
  stop("ABORT", text);
}
void _exit(int status) {
  char text[32];
  std::snprintf(text, sizeof(text), "status %d", status);
  stop("EXIT", text);
}
int gettimeofday(struct timeval* __restrict tv, void* __restrict) {
  const uint32_t ms = v99_millis();
  tv->tv_sec = ms / 1000;
  tv->tv_usec = ms % 1000 * 1000;
  return 0;
}
int getentropy(void*, size_t) {
  errno = ENOSYS;
  return -1;
}

}  // extern "C"
