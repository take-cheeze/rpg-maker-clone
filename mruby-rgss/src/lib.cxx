#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/data.h>
// debug.h/irep.h/proc.h: the log bridge reads the script location of the frame
// that logged out of the running proc's irep debug info (see
// script_location below).
#include <mruby/debug.h>
#include <mruby/hash.h>
#include <mruby/irep.h>
#include <mruby/proc.h>
#include <mruby/string.h>
#include <mruby/value.h>
#include <mruby/variable.h>

#include <uni_algo/norm.h>
#include <uni_algo/ranges.h>
#include <uni_algo/ranges_conv.h>

#include "default_font.hxx"
#include "gfx.hxx"
#include "mrb_array_access.hxx"
#include "plugin_host.hxx"
#include "profiler.hxx"
#include "rgss_construct.hxx"
#include "rgss_number.hxx"
#include "rgss_rom_bitmaps.h"
#include "shinonome.hxx"
#include "stretch_blt.hxx"
#if !defined(WIO_TERMINAL)
#include "trgssx_draw.hxx"
#endif

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <list>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

// The Wio Terminal's bare arm-none-eabi newlib -- and the Maix Amigo's bare
// riscv64-unknown-elf newlib just the same (a hard #error in <dirent.h> on
// both, unlike PSP's own pspsdk newlib) -- has no dirent implementation at
// all -- find_font_path below (its only caller here) degrades to "no custom
// Fonts/ folder on this board" rather than a build that cannot compile at
// all; a bundled default font (default_font.cxx, gated the same way) still
// resolves through its own fixed-path fallback.
#if defined(WIO_TERMINAL) || defined(MAIX_BUILD)
typedef void DIR;
static inline DIR* opendir(const char*) {
  return nullptr;
}
static inline void closedir(DIR*) {}
struct dirent {
  char d_name[1];
};
static inline dirent* readdir(DIR*) {
  return nullptr;
}
#else
#include <dirent.h>
#endif
#if defined(__linux__) || defined(__ANDROID__) || defined(__EMSCRIPTEN__)
#define RGSS_FOLD_FILE_CASE 1
#include <sys/stat.h>
#endif

#include <iostream>

namespace gfx = rgss::gfx;
using rgss::kPixelARGB8888;
using rgss::kPixelI8;
using rgss::kPixelRGB888;
using rgss::pixel_size;
using rgss::PixelFormat;

// The asset search this engine actually performs only ever tries .png,
// .jpg/.jpeg, .bmp (via stb, all three formats an RPG Maker XP/VX RTP mixes)
// and .xyz (the custom decoder below, not stb's). A TyranoScript page also has
// .gif images, which only the builds that run one decode. None of stb's other
// format decoders — PSD, TGA, HDR, PIC, PNM — are reachable from any loader in
// this codebase (confirmed by grep: no stbi__gif/psd/tga/hdr/pic/pnm-specific
// symbol is referenced anywhere). Compiling them in cost real bytes for
// nothing: on the PSP every PT_LOAD segment of the EBOOT is mapped into RAM at
// launch (same reasoning as the uni-algo trim), so this is live RAM there, not
// just file/flash size, and it shrinks the desktop/wasm/wio/android binaries
// for free the same way that trim did.
#if defined(PSP_BUILD) || defined(WIO_TERMINAL) || defined(MAIX_BUILD)
#define STBI_NO_GIF
#endif
#define STBI_NO_PSD
#define STBI_NO_TGA
#define STBI_NO_HDR
#define STBI_NO_PIC
#define STBI_NO_PNM

// JPEG is real, reachable code on every *other* target: RGSS::Bitmap::
// EXTENSIONS (this gem's own mrblib/lib.rb) tries :jpg/:jpeg because the RPG
// Maker XP RTP genuinely ships .jpg title screens (see the comment on that
// constant). wio, though, is a single-format build --
// it compiles mruby-rpg2k alone, never mruby-rpgxp/mruby-rpgvx/mruby-wolf, so
// no Ruby path on this target can ever select the XP/VX maker that .jpg
// candidate exists for. RPG2k::Game#initialize (mruby-rpg2k/mrblib/main.rb)
// installs RGSS::Bitmap::RPG2K_EXTENSIONS instead -- `[:bmp, :png, :xyz]`,
// measured directly against a real RPG_RT.exe under wine to have "no
// `.jpg`/`.jpeg` candidate ... at all" -- before any asset load this engine's
// own boot sequence performs. So on wio specifically, every stbi__jpeg_*
// function stb_image.h compiles in is dead weight the same way GIF/PSD/TGA/
// HDR/PIC/PNM already are above: linked and flashed, never reachable at
// runtime. Scoped to WIO_TERMINAL only (not a blanket single_format_only
// check) so desktop/wasm/android/psp, none of which this measurement
// touched, keep their current behaviour unchanged.
#ifdef WIO_TERMINAL
#define STBI_NO_JPEG
#endif

#define STB_IMAGE_IMPLEMENTATION
#include <stb_image.h>

// This is the single translation unit that compiles the stb_truetype
// implementation for the whole build. mruby-mvjs depends on this gem and only
// includes the header, so its glyph rasteriser (mvcanvas.cxx) resolves against
// the symbols emitted here — keep exactly one STB_TRUETYPE_IMPLEMENTATION.
// Not on wio: nothing there can load a TrueType face.
#if !defined(WIO_TERMINAL)
#define STB_TRUETYPE_IMPLEMENTATION
#include <stb_truetype.h>
#endif

// Defined in terminal.cxx (same gem).  A no-op unless the game was started with
// a terminal backend (--sixel / --iterm); forwards terminal keyboard input to
// RGSS::Input.
extern "C" void rgss_terminal_poll(mrb_state* M);

// Defined in input_bridge.cxx (same gem).  A no-op unless the SDL window
// backend is active and has captured key events; drains them into RGSS::Input.
extern "C" void rgss_sdl_poll(mrb_state* M);

// Defined in input_bridge.cxx (same gem).  Buffers one already-translated key
// transition, the way the executable's SDL event watch does; exposed to Ruby as
// RGSS::Input._push so a headless test can drive an input frame.
extern "C" void rgss_sdl_input_push(int key, bool press);

// Defined in input_bridge.cxx (same gem).  The latest pointer state captured by
// the SDL backend (0 / not-pressed under the other backends); exposed to Ruby
// as RGSS.mouse_x / mouse_y / mouse_pressed? so MV's TouchInput bridge can read
// it.
extern "C" int rgss_mouse_x(void);
extern "C" int rgss_mouse_y(void);
extern "C" int rgss_mouse_pressed(void);

// Defined in input_bridge.cxx (same gem). Windows virtual keys and the mouse
// pointer, for the games that call user32.dll.
extern "C" int rgss_vkey(int vk, bool take);
extern "C" void rgss_cursor_show(bool shown);
extern "C" bool rgss_window_request(int request, int* w, int* h);
extern "C" int rgss_message_box(const char* text, const char* title, int type);

#if !defined(PSP_BUILD) && !defined(WIO_TERMINAL) && !defined(MAIX_BUILD)
// Defined in iterm.cxx (same gem), which has the PNG and JPEG encoders.
std::string rgss_encode_image(int w,
                              int h,
                              int channels,
                              const uint8_t* px,
                              bool jpeg);
std::string rgss_deflate(const char* bytes, size_t size, int level);
#endif

// Defined in audio.cxx (same gem).  Registers the native RGSS::Audio methods
// and drives the audio backend's per-frame work (a no-op when no backend is
// installed).
void rgss_audio_define(mrb_state* M, RClass* rgss);
extern "C" void rgss_audio_frame(void);

// Defined in tts.cxx (same gem). Registers the native RGSS::Tts methods (a
// no-op backend when --zundamon_tts was not passed).
void rgss_tts_define(mrb_state* M, RClass* rgss);

// Defined in log_bridge.cxx (same gem). Forwards one already-buffered
// $stderr line to the executable's ng-log hook (a no-op on mrbtest, PSP and
// Wio Terminal, which never install one -- see include/terminal.hxx's
// "Stderr log bridge" section).
void log_bridge_write(const char* msg,
                      size_t len,
                      const char* file = nullptr,
                      int line = 0);
// Also defined in log_bridge.cxx: writes to the real stderr (unconditionally)
// and forwards through log_bridge_write. Used by the native (non-Ruby)
// diagnostics below that used to be a bare fprintf(stderr, ...).
void log_bridge_write_stderr(const char* msg);

// Defined in window_title.cxx (same gem). Hands the running game's own title
// to the executable's hook -- the SDL window's caption, or the browser tab
// under Emscripten -- and remembers it. Beyond that record it is a no-op where
// no hook is installed (the terminal backends, mrbtest, PSP, Wio Terminal);
// see include/terminal.hxx's "Window title bridge" section.
void window_title_set(const char* title);
const std::string& window_title_get();

#include "rgss_shader.hxx"
#include "rgss_video.hxx"

#if defined(WIO_TERMINAL)
// Defined in wio_input_bridge.cxx; scans the board's buttons/5-way switch and
// forwards press/release edges to RGSS::Input.  Guarded so the desktop/wasm
// builds, which do not compile the Wio backend, need no such symbol.
extern "C" void rgss_wio_poll(mrb_state* M);
#endif

#if defined(PSP_BUILD)
// Defined in psp_input_bridge.cxx; scans the PSP pad and forwards press/release
// edges to RGSS::Input.  Guarded so the desktop/wasm builds, which do not
// compile the PSP backend, need no such symbol.
extern "C" void rgss_psp_poll(mrb_state* M);
#endif

#if defined(MAIX_BUILD)
// Defined platform-side (app/wio/src/maix_input.cxx); scans the Amigo touch
// panel and forwards press/release edges to RGSS::Input. Guarded so the
// desktop/wasm builds, which do not compile the Maix backend, need no such
// symbol. Unlike the Wio bridge above, this lives outside libmruby.a
// entirely (nothing Arduino-touching is compiled at rake time), so there is
// no mruby-side counterpart file -- just this declaration.
extern "C" void rgss_maix_poll(mrb_state* M);
#endif

namespace rgss {
namespace gfx {
struct Frame565;
}  // namespace gfx
}  // namespace rgss

namespace {
// RGSS.default_font_path -> the bundled default UI font, or nil when none is
// installed (it is downloaded, not committed -- see assets/fonts/README.md).
// The makers whose text expects a TrueType face point RGSS::Font.default_path
// at this on boot; see font_default_path below for why that is opt-in.
mrb_value default_font_path_m(mrb_state* M, mrb_value self) {
  const std::string& path = rgss::default_font_path();
  return path.empty() ? mrb_nil_value()
                      : mrb_str_new(M, path.data(), path.size());
}

mrb_value to_nfd(mrb_state* M, mrb_value self) {
  const char* ptr;
  mrb_int len;
  mrb_get_args(M, "s", &ptr, &len);
#ifdef WIO_TERMINAL
  // uni-algo's NFD decomposition/combining-class tables are ~94 KB on their
  // own -- a meaningful slice of this
  // board's 496 KB flash budget for a feature that exists to paper over a
  // real but narrow bug class (a macOS-authored zip/archive storing
  // filenames in NFD while the game data references them in NFC, or vice
  // versa). mrblib/lib.rb's exist_with_ext calls this as a *second-chance*
  // fallback only when the exact filename already failed to resolve, so
  // returning the input unchanged here just means that second chance never
  // fires on this target -- an asset whose filename's normalization form
  // already matches (by far the common case: this project's own export
  // pipeline writes one consistent form) still loads exactly as before.
  return mrb_str_new(M, ptr, len);
#else
  std::string nfd = una::norm::to_nfd_utf8(std::string_view(ptr, len));
  return mrb_str_new(M, nfd.data(), nfd.size());
#endif
}

// Inflate a zlib stream and return the decompressed bytes as a String. RGSS
// stores each Data/Scripts.rxdata section (and .xyz graphics) as a standard
// zlib stream (header byte 0x78); the RGSS script host (mruby-rpgxp) needs to
// decompress those sections before it can eval them. Reuses stb_image's zlib
// decoder -- already linked for PNG/XYZ loading -- so no extra dependency is
// pulled in. Falls back to a raw (headerless) DEFLATE decode the way load_xyz
// does, and raises RGSS::RGSSError when the stream cannot be inflated.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value zlib_inflate_native_body(mrb_state* M,
                                   mrb_value self,
                                   const char* ptr,
                                   mrb_int len) {
  int outlen = 0;
  char* raw = stbi_zlib_decode_malloc(ptr, (int)len, &outlen);
  if (!raw)
    raw = stbi_zlib_decode_noheader_malloc(ptr, (int)len, &outlen);
  if (!raw)
    mrb_raisef(M,
               mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                                      MRB_SYM(RGSSError)),
               "zlib inflate failed: %s", stbi_failure_reason());
  mrb_value out = mrb_str_new(M, raw, outlen < 0 ? 0 : outlen);
  stbi_image_free(raw);
  return out;
}

mrb_value zlib_inflate(mrb_state* M, mrb_value self) {
  const char* ptr;
  mrb_int len;
  mrb_get_args(M, "s", &ptr, &len);
  return zlib_inflate_native_body(M, self, ptr, len);
}
#endif  // !defined(WIO_TERMINAL)

using V = ::mrb_value;

rgss::Real clamp255(rgss::Real v) {
  return v < 0 ? 0 : (v > 255 ? 255 : v);
}

rgss::Real clamp_signed255(rgss::Real v) {
  return v < -255 ? -255 : (v > 255 ? 255 : v);
}

struct Rect {
  // DataType<T>::data_type's own struct_name: a plain,
  // manually-supplied label instead of typeid(T).name(), so this file
  // doesn't need RTTI just to name its own mrb_data_type entries.
  static constexpr const char* kTypeName = "Rect";
  mrb_int x{0}, y{0}, width{0}, height{0};
};

// RGSS Color: floating point RGBA components in the range 0..255.
struct Color {
  static constexpr const char* kTypeName = "Color";
  rgss::Real red{0}, green{0}, blue{0}, alpha{255};
};

// RGSS Tone: red/green/blue in -255..255 and gray in 0..255.
struct Tone {
  static constexpr const char* kTypeName = "Tone";
  rgss::Real red{0}, green{0}, blue{0}, gray{0};
};

// RGSS Table: 1..3 dimensional array of 16bit integers used for map data.
struct Table {
  static constexpr const char* kTypeName = "Table";
  int32_t dim{1};
  int32_t xsize{0}, ysize{1}, zsize{1};
  std::vector<int16_t> data;
};

// Live decoded-Bitmap-buffer byte totals, split by how the buffer's contents
// came to be, since the two have very different growth shapes: `decoded` is
// real asset pixels (CharSet/Picture/Chipset/... -- what
// mruby-rpg2k/mrblib/scene/map.rb's LRUBitmapCache now bounds, and what
// the PSP memory budget calls "the third pool"),
// while `blank` is everything that never touched a decoder: render targets,
// snapshots, canvases (`Bitmap.new(w, h)`), and a `Bitmap#clone`'s own copy
// (RPG::Cache's hue-variant pattern -- copies an existing buffer, decodes
// nothing itself, so it is not double-counted against `decoded` even though
// the bitmap it was cloned from was). Exposed to app/psp/main.cxx's own
// heartbeat via rgss_bitmap_bytes_decoded/_blank below, the same
// extern-"C"-without-a-shared-header pattern rgss_set_display already uses
// across this boundary.
static size_t g_bitmap_bytes_decoded = 0;
static size_t g_bitmap_bytes_blank = 0;

// PIXEL_GC: pixels are plain heap blocks, invisible to a GC that counts
// objects, so dropped bitmaps hold theirs until enough other objects pile up.
// pixel_alloc runs a full GC first once the live pixel bytes have grown past
// what survived the last one by that much again (kPixelGcGrowth at least),
// and once more when malloc cannot give it the bytes; failing again, it raises
// NoMemoryError. malloc is asked first because the Wio core's operator new
// answers nullptr instead of throwing. Never while the frame draws
// (PixelGcHold): collecting a sprite deletes its display node.
static mrb_state* g_pixel_mrb = nullptr;
static int g_pixel_gc_hold = 0;
static size_t g_pixel_gc_base = 0;
constexpr size_t kPixelGcGrowth = 256 * 1024;

struct PixelGcHold {
  PixelGcHold() { ++g_pixel_gc_hold; }
  ~PixelGcHold() { --g_pixel_gc_hold; }
  PixelGcHold(const PixelGcHold&) = delete;
};

static size_t pixel_bytes_live() {
  return g_bitmap_bytes_decoded + g_bitmap_bytes_blank;
}

static void pixel_gc(mrb_state* M) {
  mrb_full_gc(M);
  g_pixel_gc_base = pixel_bytes_live();
}

static bool pixel_fits(size_t n) {
  // volatile: a compiler may otherwise fold an unused malloc to success.
  void* volatile p = std::malloc(n);
  std::free(p);
  return p != nullptr;
}

// Runs `alloc`, which allocates `n` bytes of pixels (see PIXEL_GC).
// A sprite's rows are expanded at most this many bytes at a time (at least one
// row). A deferred bitmap's draw holds two such buffers, the rows and their
// composition; on the Wio they are what is left of the heap at the title.
#if defined(WIO_TERMINAL)
constexpr uint32_t kSpriteViewChunkBytes = 1024;
#else
constexpr uint32_t kSpriteViewChunkBytes = 4096;
#endif

// DRAW_HEADROOM: the frame's draw runs under PixelGcHold and takes its row
// buffers from operator new, which collects nothing, while the GC paces itself
// by objects: a dropped Rect holds about 64 bytes of malloc, so the title's
// garbage filled the 192 KB Wio's heap long before a GC was due. Before the
// draw, a full GC makes the room when it is not there, unless no object was
// allocated since the last one (it would free nothing).
constexpr size_t kDrawHeadroom = 4 * kSpriteViewChunkBytes;
static size_t g_headroom_gc_live = 0;

static void draw_headroom(mrb_state* M) {
  if (g_pixel_gc_hold || M->gc.live == g_headroom_gc_live ||
      pixel_fits(kDrawHeadroom))
    return;
  pixel_gc(M);
  g_headroom_gc_live = M->gc.live;
}

// The collection `n` more bytes of pixels are due, without allocating them.
static void pixel_gc_pace(mrb_state* M, size_t n) {
  const size_t live = pixel_bytes_live();
  // Something freed pixels since: what is left is the new base.
  if (live < g_pixel_gc_base)
    g_pixel_gc_base = live;
  if (live + n > g_pixel_gc_base + std::max(kPixelGcGrowth, g_pixel_gc_base))
    pixel_gc(M);
}

template <class F>
void pixel_alloc(size_t n, F&& alloc) {
  mrb_state* const M = g_pixel_gc_hold ? nullptr : g_pixel_mrb;
  if (M && n > 0) {
    pixel_gc_pace(M, n);
    if (!pixel_fits(n)) {
      pixel_gc(M);
      if (!pixel_fits(n)) {
        std::fprintf(stderr,
                     "[RGSS] no memory for %u bytes of bitmap pixels after a "
                     "full GC\n",
                     static_cast<unsigned>(n));
        // M->nomem_err is mruby's preallocated instance but a class in the
        // mrbbc compat layer, so raise by name.
        mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NoMemoryError)),
                  "failed to allocate memory for bitmap pixels");
      }
    }
  }
  alloc();
}

// OOM_GC: a full GC for an allocation that failed outside mruby's allocator,
// which retries its own (mrb_realloc_simple): the Wio's operator new. Answers
// whether it collected. Not while the frame draws (PixelGcHold), before the gem
// is up or after its final (mrb_close), during a sweep, nor inside itself.
extern "C" bool rgss_oom_gc(void) {
  static bool running = false;
  mrb_state* const M = g_pixel_gc_hold ? nullptr : g_pixel_mrb;
  if (!M || running || M->gc.state == MRB_GC_STATE_SWEEP || M->gc.disabled ||
      M->gc.iterating)
    return false;
  running = true;
  pixel_gc(M);
  running = false;
  return true;
}

struct DeferredList;
struct Bitmap;

// TONE_VIEW: what Bitmap#tone_blt of a decoded indexed image leaves in a
// canvas: the image's own indices, read through `base` (nothing draws into a
// loaded asset, as for a deferred draw's sources), under a toned palette.
// Never changed while shared, so a deferred draw holds it rather than a copy
// of the rect it draws.
struct ToneView {
  std::shared_ptr<Bitmap> base;
  std::vector<uint8_t> pal;
};

// LAZY_PIXELS: a `Bitmap.new(w, h)` holds no pixels until something reads or
// draws them; until then every pixel is transparent black. ensure_pixels
// allocates them, and DataType::get, promote_to_direct, bmp_require_shared and
// spr_bind_display call it, so only bmp_raw users see the empty buffer.
struct LazyPixels {};

// Bitmap::dirty. Setting it also stamps the pixels with a number no other
// content has, so a draw recorded from a bitmap can tell its source by the
// stamp (see BAND_SIG).
struct DirtyStamp {
  bool on = true;
  uint32_t gen = next();
  DirtyStamp& operator=(bool v) {
    on = v;
    if (v)
      gen = next();
    return *this;
  }
  operator bool() const { return on; }
  static uint32_t next() {
    static uint32_t n = 0;
    return ++n;
  }
};

struct Bitmap {
  static constexpr const char* kTypeName = "Bitmap";
  int32_t width, height;
  // kPixelI8 while the bitmap keeps the palette form it was decoded
  // from: `buffer` then holds one palette index per pixel and `palette` 256
  // B, G, R, A entries. See promote_to_direct for what may touch it then.
  PixelFormat format;
  // The format promote_to_direct expands an indexed bitmap to -- the one the
  // decoder would have produced -- and `format` itself otherwise.
  PixelFormat direct_format;
  std::vector<uint8_t> buffer;
  std::vector<uint8_t> palette;
  // ROM_BITMAP: indices and palette read in place from the game ROM, standing
  // in for an empty `buffer` / `palette`. Readers go through px() and pal().
  const uint8_t* rom_px = nullptr;
  const uint8_t* rom_pal = nullptr;
  // ROM_BITMAP_SOURCE: the source whose entry `rom_index` this bitmap pins
  // while rom_px points into it; release_rom drops the pin.
  const rgss_rom_bitmap_source* rom_src = nullptr;
  uint32_t rom_index = 0;
  // TONE_VIEW: the indices are view->base's, and rom_pal is view->pal until a
  // writer takes its own copy (own_palette). release_rom drops it.
  std::shared_ptr<ToneView> view;
  // The draws recorded since Bitmap#_defer, which stand in for `buffer` (then
  // empty); null for an ordinary bitmap. See DEFERRED_BITMAP.
  std::shared_ptr<DeferredList> deferred;
  // Set by Bitmap#_defer: a materialized bitmap goes back to recording once a
  // clear or a whole-bitmap fill makes its pixels irrelevant.
  bool wants_defer = false;
  // See LAZY_PIXELS: `buffer` is empty and stands for width x height
  // transparent pixels.
  bool lazy = false;
  // Set whenever `buffer` is mutated so Graphics.update can invalidate the
  // sprites showing this bitmap and have them redrawn. Starts true so the
  // initial contents are painted on the first frame after assignment.
  DirtyStamp dirty;
  // BAND_SIG: what each band of a deferred bitmap held when Graphics.update
  // last looked, and the rows [chg_y0, chg_y1) that differed then.
  std::vector<uint64_t> band_sig;
  int32_t chg_y0 = 0, chg_y1 = 0;
  bool chg_known = false;
  // How near what _mesh_blt drew at each pixel is, for _depth_cut; null unless
  // it was asked to keep it.
  std::unique_ptr<std::vector<float>> depth;
  // Which of g_bitmap_bytes_decoded/_blank this instance's buffer counts
  // against -- fixed at construction (see the constructor's own `decoded`
  // parameter) and never changed afterward, including across a
  // Bitmap#clone's own reassignment (see operator= below): the category
  // tracks how *this* object came to exist, not what its buffer currently
  // holds.
  bool decoded_from_source;

  Bitmap(mrb_int w, mrb_int h, PixelFormat f, bool decoded = false)
      : width(w),
        height(h),
        format(f),
        direct_format(f),
        decoded_from_source(decoded) {
    const size_t n = w * h * pixel_size(f);
    pixel_alloc(n, [&] { buffer.assign(n, 0); });
    counter() += bytes();
  }

  Bitmap(mrb_int w, mrb_int h, PixelFormat f, LazyPixels)
      : width(w),
        height(h),
        format(f),
        direct_format(f),
        lazy(w > 0 && h > 0),
        decoded_from_source(false) {}

  ~Bitmap() {
    counter() -= bytes();
    release_rom();
  }

  void release_rom() {
    if (rom_src)
      rom_src->release(rom_src->ctx, rom_index);
    rom_src = nullptr;
    view.reset();
  }

  // This bitmap's view while its pixels are still exactly the view's.
  const std::shared_ptr<ToneView>* tone_view() const {
    return view && rom_pal == view->pal.data() ? &view : nullptr;
  }

  bool indexed() const { return format == kPixelI8; }
  const uint8_t* px() const {
    return view ? view->base->px() : rom_px ? rom_px : buffer.data();
  }
  const uint8_t* pal() const { return rom_pal ? rom_pal : palette.data(); }
  // Heap bytes only: ROM pixels cost none.
  size_t bytes() const { return buffer.size() + palette.size(); }
  size_t& counter() const {
    return decoded_from_source ? g_bitmap_bytes_decoded : g_bitmap_bytes_blank;
  }

  // Only ever assigned through Bitmap#clone's `dst = src;` (this file's
  // bmp_init_copy): a deep copy of the pixel content, but deliberately
  // *not* of `decoded_from_source` -- `dst` keeps counting against whatever
  // category its own construction already added it to, so this can't leave
  // the two counters out of sync with what was actually added/removed at
  // construction/destruction time. Copy-constructing a Bitmap is never done
  // anywhere in this codebase (every use goes through DataType<Bitmap>'s
  // alloc_obj or this operator=) and is deleted below so a future one
  // can't silently bypass this bookkeeping.
  Bitmap& operator=(const Bitmap& other) {
    if (this == &other)
      return *this;
    std::vector<uint8_t> px;
    pixel_alloc(other.buffer.size(), [&] { px = other.buffer; });
    counter() -= bytes();
    width = other.width;
    height = other.height;
    format = other.format;
    direct_format = other.direct_format;
    buffer.swap(px);
    palette = other.palette;
    release_rom();
    rom_px = other.rom_px;
    rom_pal = other.rom_pal;
    retain_rom(other);
    view = other.view;
    deferred = other.deferred;
    lazy = other.lazy;
    dirty = other.dirty;
    counter() += bytes();
    return *this;
  }

  Bitmap(const Bitmap&) = delete;

 private:
  // A copy of a sourced bitmap pins the entry again. The entry is pinned by
  // `other`, so it is mapped; should the source refuse anyway, the copy takes
  // the pixels into the heap instead.
  void retain_rom(const Bitmap& other) {
    if (!other.rom_src)
      return;
    rgss_rom_bitmap_view v;
    if (other.rom_src->fetch(other.rom_src->ctx, other.rom_index, &v) ==
        RGSS_ROM_FETCH_OK) {
      rom_src = other.rom_src;
      rom_index = other.rom_index;
      return;
    }
    std::fprintf(stderr,
                 "[RGSS] ROM bitmaps: entry %u is pinned but not mapped; "
                 "copying it into the heap\n",
                 static_cast<unsigned>(other.rom_index));
    const size_t n = static_cast<size_t>(width) * height;
    pixel_alloc(n, [&] { buffer.assign(rom_px, rom_px + n); });
    if (rom_pal)
      palette.assign(rom_pal, rom_pal + 256 * 4);
    rom_px = rom_pal = nullptr;
  }
};

// The RPG2k/RPGXP/RPGVX asset loaders below (bmp_decode_into) are the only
// real "decoded from a source" construction path; every other Bitmap
// (blank buffers, canvases, snapshots, and a clone's own copy) is `blank`.
extern "C" size_t rgss_bitmap_bytes_decoded(void) {
  return g_bitmap_bytes_decoded;
}
extern "C" size_t rgss_bitmap_bytes_blank(void) {
  return g_bitmap_bytes_blank;
}

// Whether decoders keep palette images indexed (see promote_to_direct). On by
// default; RGSS_INDEXED_BITMAPS=0 at build time or in the environment turns it
// off, so every bitmap is decoded straight to direct colour as before.
#ifndef RGSS_INDEXED_BITMAPS
#define RGSS_INDEXED_BITMAPS 1
#endif
static bool indexed_bitmaps_enabled() {
#if RGSS_INDEXED_BITMAPS
  static const bool on = [] {
    const char* e = std::getenv("RGSS_INDEXED_BITMAPS");
    return !(e && std::strcmp(e, "0") == 0);
  }();
  return on;
#else
  return false;
#endif
}

void bmp_read(const Bitmap& b,
              mrb_int x,
              mrb_int y,
              int& r,
              int& g,
              int& bl,
              int& a);

// INDEXED_BITMAP: an indexed bitmap's buffer holds palette indices, so only
// bmp_read and the indexed row paths of the blits may read it, and nothing may
// write it or hand it to the compositor as pixels (an I8 image drawn whole
// would be expanded to a full ARGB copy anyway). Every writer, and anything
// that hands the buffer out, calls this first; bmp_put does too, as the
// backstop. Replacing `buffer` here is safe precisely because an indexed buffer
// was never handed out. `keep` false skips the expansion for a caller about to
// overwrite every pixel.
//
// ROM_BITMAP: so nothing writes or frees a ROM bitmap's pixels: the only way
// out of the indexed form is this copy into the heap, and the palette's only
// in-place writer (hue_change) takes its own copy first (own_palette).
void deferred_materialize(Bitmap& b);

// See LAZY_PIXELS.
void ensure_pixels(Bitmap& b) {
  if (!b.lazy)
    return;
  const size_t n =
      static_cast<size_t>(b.width) * b.height * pixel_size(b.format);
  pixel_alloc(n, [&] { b.buffer.assign(n, 0); });
  b.lazy = false;
  b.counter() += b.bytes();
}

void promote_to_direct(Bitmap& b, bool keep = true) {
  if (b.deferred) {
    deferred_materialize(b);
    return;
  }
  ensure_pixels(b);
  if (!b.indexed())
    return;
  const unsigned bpp = pixel_size(b.direct_format);
  std::vector<uint8_t> out;
  const size_t n = static_cast<size_t>(b.width) * b.height * bpp;
  pixel_alloc(n, [&] { out.assign(n, 0); });
  if (keep) {
    // Palette entries are B, G, R, A: their first `bpp` bytes are the pixel in
    // either direct format.
    const uint8_t* pal = b.pal();
    const uint8_t* s = b.px();
    uint8_t* d = out.data();
    for (size_t i = 0, n = static_cast<size_t>(b.width) * b.height; i < n;
         ++i) {
      std::memcpy(d, pal + s[i] * 4u, bpp);
      d += bpp;
    }
  }
  b.counter() -= b.bytes();
  b.buffer.swap(out);
  std::vector<uint8_t>().swap(b.palette);
  b.rom_px = b.rom_pal = nullptr;
  b.release_rom();
  b.format = b.direct_format;
  b.counter() += b.bytes();
}

// A heap copy of a ROM palette, for the writer that recolours it in place.
static void own_palette(Bitmap& b) {
  if (!b.rom_pal)
    return;
  b.counter() -= b.bytes();
  b.palette.assign(b.rom_pal, b.rom_pal + 256 * 4);
  b.rom_pal = nullptr;
  b.counter() += b.bytes();
}

// Every DataType<T>-wrapped Ruby object is backed by a std::shared_ptr<T>
// rather than a bare T* -- but every real call site in this codebase today
// (alloc_obj/make below, all of them) is, and stays, single-owner: exactly
// one RData ever holds the one shared_ptr for a given T instance, so its
// use-count drops to zero and the T is destroyed the moment that RData is
// GC'd, identical to the old bare-pointer-in-RData behavior. Checked before
// concluding that: grepped this whole file (and, project-wide, everywhere
// else DataType<T> is used -- nowhere else) for anything that would alias
// two RDatas to one T -- Bitmap#clone/Rect#set/Color#set/Tone#set/Table's
// own dup path all *copy* the pointee's *value* into an already-separately-
// owned T (operator=/field-by-field
// copy), never share the pointer itself; `_load`'s own Marshal path always
// builds a brand-new T via `make`, never re-wraps an existing one. So this
// is unique_ptr-with-extra-steps for now, not real multi-owner sharing --
// shared_ptr is the vehicle here only because it's the one smart pointer
// that can be built from an already-in-place-constructed T* with a custom
// (mrb_malloc/mrb_free-based) deleter *and* trivially handed to a second
// owner later without this struct's own API changing, if a genuinely
// sharing call site (e.g. a future non-escaping bc2cpp optimization, or
// some real aliasing use this project doesn't have yet) ever needs one.
//
// RData's own `data` field is a bare void*, so the shared_ptr itself has to
// live in a separate heap box: `data` points at a `new
// std::shared_ptr<T>(...)` (the box), and free_obj's `delete`s it -- that
// only ever drops *this* RData's own reference (immediately destroying the
// underlying T via make_owned's own custom deleter, below, exactly when
// this was the last reference, which today is always, per the above). The T
// object's own storage is still mrb_malloc'd/mrb_freed exactly as before
// (via a shared_ptr custom deleter, not shared_ptr's own make_shared, since
// several T's -- Bitmap in particular -- are neither copyable nor movable,
// so the T has to be placement-new'd directly into its final storage, never
// passed through shared_ptr's own by-value constructor API); only the
// small, fixed-size box and the shared_ptr's own control block use plain
// `new`/`delete` (this project's mruby-rgss always compiles as C++ with
// exceptions enabled -- so an OOM there throwing
// std::bad_alloc is no different from the std::vector allocations Bitmap's
// own pixel buffer already relies on).
template <class T>
inline void settle_for_access(T&) {}
inline void settle_for_access(Bitmap& b) {
  if (b.deferred)
    deferred_materialize(b);
  ensure_pixels(b);
}

template <class T>
struct DataType {
  static void free_obj(mrb_state* M, void* p) {
    (void)M;
    if (!p)
      return;

    delete static_cast<std::shared_ptr<T>*>(p);
  }

  static mrb_data_type data_type;

  // Construct a T in place (mrb_malloc'd storage, exactly like every
  // DataType<T> object always has been) and wrap it in a freshly-owning
  // shared_ptr, freed via mrb_free/destroy_at through a custom deleter --
  // never make_shared, which would require T to be copy/move-constructible
  // from a temporary (Bitmap is neither, see this struct's own top comment).
  template <class... Args>
  static std::shared_ptr<T> make_owned(mrb_state* M, Args... args) {
    void* mem_ptr = mrb_malloc(M, sizeof(T));
    T* ptr;
#if defined(__cpp_exceptions)
    try {
      ptr = new (mem_ptr) T{args...};
    } catch (...) {
      mrb_free(M, mem_ptr);
      throw;
    }
#else
    ptr = new (mem_ptr) T{args...};
#endif
    return std::shared_ptr<T>(ptr, [M](T* p) {
      std::destroy_at(p);
      mrb_free(M, p);
    });
  }

  // Wrap an already-constructed shared_ptr<T> into a brand new RData under
  // class `c`. The vehicle bc2cpp's own devirtualized `Owner.new(...)`
  // construction codegen calls into (tools/bc2cpp/bc2cpp.rb's compile_send,
  // the "MONO :new -> direct native construct" path, and this file's own
  // rgss_*_new_direct entry points below) -- going straight from a compiled
  // method's own already-known argument values to a constructed T and a
  // wrapped RData, instead of dispatching through Class#new/#allocate/
  // #initialize.
  static V make_direct(mrb_state* M, RClass* c, std::shared_ptr<T> ptr) {
    return mrb_obj_value(mrb_data_object_alloc(
        M, c, new std::shared_ptr<T>(std::move(ptr)), &data_type));
  }

  template <class... Args>
  static T& alloc_obj(mrb_state* M, V self, Args... args) {
    mrb_assert(!DATA_PTR(self));
    std::shared_ptr<T> owned = make_owned(M, args...);
    T& ref = *owned;
    mrb_data_init(self, new std::shared_ptr<T>(std::move(owned)), &data_type);
    return ref;
  }

  // Allocate a brand new instance of class `c` wrapping a freshly constructed
  // T. Used by the Marshal `_load` class methods which receive the class and
  // must return a populated object.
  template <class... Args>
  static V make(mrb_state* M, RClass* c, Args... args) {
    return make_direct(M, c, make_owned(M, args...));
  }

  // The object as stored: a deferred Bitmap stays deferred (see
  // DEFERRED_BITMAP). `get` is what everything else uses.
  static T& raw(mrb_state* M, V self) {
    return **reinterpret_cast<std::shared_ptr<T>*>(
        mrb_data_get_ptr(M, self, &data_type));
  }

  static T& get(mrb_state* M, V self) {
    T& t = raw(M, self);
    settle_for_access(t);
    return t;
  }
};

template <class T>
mrb_data_type DataType<T>::data_type{
    T::kTypeName,
    &DataType<T>::free_obj,
};

// Generic floating point component getter/setter usable by Color and Tone.
template <class T, rgss::Real T::* Field>
mrb_value component_get(mrb_state* M, V self) {
  return rgss::num_value(M, DataType<T>::get(M, self).*Field);
}

template <class T, rgss::Real T::* Field, int Lo, int Hi>
mrb_value component_set(mrb_state* M, V self) {
  mrb_value vv;
  mrb_get_args(M, "o", &vv);
  rgss::Real v = rgss::num_arg(M, vv);
  if (v < Lo)
    v = Lo;
  if (v > Hi)
    v = Hi;
  DataType<T>::get(M, self).*Field = v;
  return rgss::num_value(M, v);
}

std::string pack_doubles(std::initializer_list<double> vals) {
  std::string s;
  s.reserve(vals.size() * sizeof(double));
  for (double v : vals) {
    char buf[sizeof(double)];
    std::memcpy(buf, &v, sizeof(double));
    s.append(buf, sizeof(double));
  }
  return s;
}

void unpack_doubles(const char* p, mrb_int len, double* out, int n) {
  for (int i = 0; i < n; ++i) {
    if ((mrb_int)((i + 1) * sizeof(double)) <= len)
      std::memcpy(&out[i], p + i * sizeof(double), sizeof(double));
  }
}

// ---- Color ----------------------------------------------------------------

mrb_value color_init(mrb_state* M, V self) {
  mrb_value rv = mrb_fixnum_value(0), gv = mrb_fixnum_value(0),
            bv = mrb_fixnum_value(0), av = mrb_fixnum_value(255);
  mrb_get_args(M, "|oooo", &rv, &gv, &bv, &av);
  Color& c = DataType<Color>::alloc_obj(M, self);
  c.red = clamp255(rgss::num_arg(M, rv));
  c.green = clamp255(rgss::num_arg(M, gv));
  c.blue = clamp255(rgss::num_arg(M, bv));
  c.alpha = clamp255(rgss::num_arg(M, av));
  return self;
}

mrb_value color_set(mrb_state* M, V self) {
  Color& c = DataType<Color>::get(M, self);
  if (mrb_get_argc(M) == 1) {
    V o;
    mrb_get_args(M, "o", &o);
    c = DataType<Color>::get(M, o);
  } else {
    mrb_value rv, gv, bv, av = mrb_fixnum_value(255);
    mrb_get_args(M, "ooo|o", &rv, &gv, &bv, &av);
    c.red = clamp255(rgss::num_arg(M, rv));
    c.green = clamp255(rgss::num_arg(M, gv));
    c.blue = clamp255(rgss::num_arg(M, bv));
    c.alpha = clamp255(rgss::num_arg(M, av));
  }
  return self;
}

mrb_value color_eq_native_body(mrb_state* M, V self, mrb_value o) {
  if (!mrb_obj_is_kind_of(M, o, mrb_class(M, self)))
    return mrb_false_value();
  Color& a = DataType<Color>::get(M, self);
  Color& b = DataType<Color>::get(M, o);
  return mrb_bool_value(a.red == b.red && a.green == b.green &&
                        a.blue == b.blue && a.alpha == b.alpha);
}

mrb_value color_eq(mrb_state* M, V self) {
  V o;
  mrb_get_args(M, "o", &o);
  return color_eq_native_body(M, self, o);
}

// A no-Float build prints the components as its readers return them
// (num_value), so no float conversion reaches snprintf (NO_PRINTF_FLOAT,
// app/wio/src/wio_dtostrf.c).
void components_format(char (&buf)[128],
                       rgss::Real a,
                       rgss::Real b,
                       rgss::Real c,
                       rgss::Real d) {
#ifdef MRB_NO_FLOAT
  std::snprintf(buf, sizeof(buf), "(%ld, %ld, %ld, %ld)", std::lround(a),
                std::lround(b), std::lround(c), std::lround(d));
#else
  std::snprintf(buf, sizeof(buf), "(%g, %g, %g, %g)", a, b, c, d);
#endif
}

mrb_value color_to_s(mrb_state* M, V self) {
  Color& c = DataType<Color>::get(M, self);
  char buf[128];
  components_format(buf, c.red, c.green, c.blue, c.alpha);
  return mrb_str_new_cstr(M, buf);
}

mrb_value color_dump(mrb_state* M, V self) {
  Color& c = DataType<Color>::get(M, self);
  std::string s = pack_doubles({c.red, c.green, c.blue, c.alpha});
  return mrb_str_new(M, s.data(), s.size());
}

mrb_value color_load_native_body(mrb_state* M,
                                 V self,
                                 const char* p,
                                 mrb_int len) {
  double d[4] = {0, 0, 0, 255};
  unpack_doubles(p, len, d, 4);
  V obj = DataType<Color>::make(M, mrb_class_ptr(self));
  Color& c = DataType<Color>::get(M, obj);
  c.red = d[0];
  c.green = d[1];
  c.blue = d[2];
  c.alpha = d[3];
  return obj;
}

mrb_value color_load(mrb_state* M, V self) {
  const char* p;
  mrb_int len;
  mrb_get_args(M, "s", &p, &len);
  return color_load_native_body(M, self, p, len);
}

// ---- Tone -----------------------------------------------------------------

mrb_value tone_init(mrb_state* M, V self) {
  mrb_value rv = mrb_fixnum_value(0), gv = mrb_fixnum_value(0),
            bv = mrb_fixnum_value(0), grv = mrb_fixnum_value(0);
  mrb_get_args(M, "|oooo", &rv, &gv, &bv, &grv);
  Tone& t = DataType<Tone>::alloc_obj(M, self);
  t.red = clamp_signed255(rgss::num_arg(M, rv));
  t.green = clamp_signed255(rgss::num_arg(M, gv));
  t.blue = clamp_signed255(rgss::num_arg(M, bv));
  t.gray = clamp255(rgss::num_arg(M, grv));
  return self;
}

mrb_value tone_set(mrb_state* M, V self) {
  Tone& t = DataType<Tone>::get(M, self);
  if (mrb_get_argc(M) == 1) {
    V o;
    mrb_get_args(M, "o", &o);
    t = DataType<Tone>::get(M, o);
  } else {
    mrb_value rv, gv, bv, grv = mrb_fixnum_value(0);
    mrb_get_args(M, "ooo|o", &rv, &gv, &bv, &grv);
    t.red = clamp_signed255(rgss::num_arg(M, rv));
    t.green = clamp_signed255(rgss::num_arg(M, gv));
    t.blue = clamp_signed255(rgss::num_arg(M, bv));
    t.gray = clamp255(rgss::num_arg(M, grv));
  }
  return self;
}

mrb_value tone_eq_native_body(mrb_state* M, V self, mrb_value o) {
  if (!mrb_obj_is_kind_of(M, o, mrb_class(M, self)))
    return mrb_false_value();
  Tone& a = DataType<Tone>::get(M, self);
  Tone& b = DataType<Tone>::get(M, o);
  return mrb_bool_value(a.red == b.red && a.green == b.green &&
                        a.blue == b.blue && a.gray == b.gray);
}

mrb_value tone_eq(mrb_state* M, V self) {
  V o;
  mrb_get_args(M, "o", &o);
  return tone_eq_native_body(M, self, o);
}

mrb_value tone_to_s(mrb_state* M, V self) {
  Tone& t = DataType<Tone>::get(M, self);
  char buf[128];
  components_format(buf, t.red, t.green, t.blue, t.gray);
  return mrb_str_new_cstr(M, buf);
}

mrb_value tone_dump(mrb_state* M, V self) {
  Tone& t = DataType<Tone>::get(M, self);
  std::string s = pack_doubles({t.red, t.green, t.blue, t.gray});
  return mrb_str_new(M, s.data(), s.size());
}

mrb_value tone_load_native_body(mrb_state* M,
                                V self,
                                const char* p,
                                mrb_int len) {
  double d[4] = {0, 0, 0, 0};
  unpack_doubles(p, len, d, 4);
  V obj = DataType<Tone>::make(M, mrb_class_ptr(self));
  Tone& t = DataType<Tone>::get(M, obj);
  t.red = d[0];
  t.green = d[1];
  t.blue = d[2];
  t.gray = d[3];
  return obj;
}

mrb_value tone_load(mrb_state* M, V self) {
  const char* p;
  mrb_int len;
  mrb_get_args(M, "s", &p, &len);
  return tone_load_native_body(M, self, p, len);
}

// ---- bc2cpp devirtualized-construction entry points ------------------------

namespace {
// Captured once, at gem-init time (mrb_mruby_rgss_gem_init/define_rect
// below, right after each RClass* is actually created), for bc2cpp's own
// devirtualized `.new` construction guard (tools/bc2cpp/bc2cpp.rb's
// compile_send, NATIVE_CONSTRUCT_TARGETS). Deliberately NOT a second
// mrb_const_get/mrb_class_get_under lookup of "RGSS::Rect"/"Color"/"Tone"
// -- that would just observe whatever the constant currently names,
// exactly what a reassignment (`RGSS::Tone = SomeOtherClass`) would
// already have changed, so it could never actually detect one happened.
// This is the real RClass* this gem's own gem_init created, independent
// of whatever the constant table says right now.
//
// A plain global (not keyed per-mrb_state) is safe here: every real
// mrb_open() call site in this project (src/main.cxx, app/psp/main.cxx,
// app/wio's own SD-card smoke-test binary) opens and uses exactly one
// mrb_state at a time, never two concurrently -- confirmed by grepping
// every mrb_open() call site in this project. A fresh
// mrb_mruby_rgss_gem_init call (a fresh VM) simply overwrites these for
// that VM's own lifetime, same as this file's own g_bitmap_bytes_decoded/
// _blank pair already does for a different fact.
RClass* g_native_rect_class = nullptr;
RClass* g_native_color_class = nullptr;
RClass* g_native_tone_class = nullptr;
RClass* g_native_sprite_class = nullptr;
RClass* g_native_bitmap_class = nullptr;
RClass* g_native_table_class = nullptr;
RClass* g_native_window_class = nullptr;
RClass* g_native_viewport_class = nullptr;
RClass* g_native_plane_class = nullptr;
RClass* g_native_tilemap_class = nullptr;
}  // namespace

// The bc2cpp direct-construct entry points (rgss::rect/color/tone/sprite/
// bitmap_new_direct + rgss::native_*_class, declared in include/
// rgss_construct.hxx) live in namespace `rgss` at file scope, next to
// `bitmap_pixels` below -- plain C++ linkage reaches every translation
// unit that includes the header, so no `extern "C"` escape hatch is
// needed (that was only ever required because these used to sit inside
// this file's own top-level anonymous namespace). The RClass* globals
// above stay TU-local: only lib.cxx itself ever writes them. The
// definitions need file-scope helpers (DataType<T>, clamp255,
// spr_init/parent_object/wrap_node/register_zobj), all visible at file
// scope within this same translation unit.

// Called directly by bc2cpp's own generated code (compile_send's "MONO :new
// -> direct native construct" path) in place of Class#new's own
// allocate+initialize dispatch, when a compiled `.new` call site's receiver
// is provably (GETCONST-traced) exactly one of Rect/Color/Tone/Sprite/
// Bitmap -- see
// NATIVE_CONSTRUCT_TARGETS there for the whole-program side of this.
//
// Unwrapped (native C++ typed) parameters, not mrb_value -- the first step
// of a deliberately incremental move away from mrb_value at bc2cpp's own
// generated call sites (starting here, at construction, since these three
// functions already assumed a fixed, known native type per field long
// before this change; a broader per-argument type-directed calling
// convention for ordinary compiled methods is a separate, much larger
// follow-up, not attempted here). The generated call site itself now does
// exactly the same mrb_as_int/mrb_as_float unboxing mrb_get_args' own "i"/
// "f" format specifiers do internally (mruby's src/class.c) -- see
// compile_send's own comment -- so a devirtualized `Tone.new(x)` still
// observes identical coercion, and identical TypeError-raising for a bad
// `x`, to the ordinary #initialize dispatch it replaces; moving those same
// mrb_as_int/mrb_as_float calls from here to the call site changes nothing
// observable (mrb_state* M's own exception handling has no notion of a
// calling-frame boundary to cross), only which translation unit's own text
// spells them out. `klass` is `RClass*` for the identical reason: the
// caller already computed `mrb_class_ptr(recv)` for its own runtime
// class-identity guard (see compile_send's own comment on why that check
// exists), so passing that same pointer straight through avoids a second,
// redundant `mrb_class_ptr` call here for no behavioral difference.
//
// Rect has no clamping at all (plain ints, straight through). Color/Tone
// apply the exact same clamp255/clamp_signed255 calls their own
// #initialize (color_init/tone_init above) already does -- not a second
// copy of that logic that could drift, just the same two free functions
// called again in the same field order. (Bodies live in namespace `rgss`
// at file scope, below, declared in include/rgss_construct.hxx.)

// Sprite's own forward declaration lived here too (it delegated to
// `spr_init`, defined further below) -- moved down there with it, same
// reason, one home for all four.

// ---- Table ----------------------------------------------------------------

long table_index(const Table& t, mrb_int x, mrb_int y, mrb_int z) {
  if (x < 0 || x >= t.xsize || y < 0 || y >= t.ysize || z < 0 || z >= t.zsize)
    return -1;
  return x + y * (long)t.xsize + z * (long)t.xsize * t.ysize;
}

void table_initialize_fields(Table& t,
                             mrb_int argc,
                             mrb_int a,
                             mrb_int b,
                             mrb_int c) {
  t.dim = argc;
  t.xsize = a;
  t.ysize = argc >= 2 ? b : 1;
  t.zsize = argc >= 3 ? c : 1;
  t.data.assign((size_t)t.xsize * t.ysize * t.zsize, 0);
}

mrb_value table_init(mrb_state* M, V self) {
  mrb_int a, b = 1, c = 1;
  mrb_get_args(M, "i|ii", &a, &b, &c);
  mrb_int argc = mrb_get_argc(M);
  Table& t = DataType<Table>::alloc_obj(M, self);
  table_initialize_fields(t, argc, a, b, c);
  return self;
}

// RGSS's value types are copied with #clone / #dup throughout a game's own
// scripts — `@tone_target = tone.clone` in Game_Screen, `@flash_color =
// color.clone`, Game_Map's fog tone, Game_Picture's. mruby's clone/dup allocate
// a bare object of the same class and copy only its instance variables, so the
// copy came back with no native payload at all and the first read of it raised
// "uninitialized RGSS::Tone" — which is where Pray for You stopped once it
// reached its map and the screen tone started moving. Both clone and dup call
// initialize_copy on the new object, so this is where the payload is copied.
template <class T>
mrb_value data_init_copy(mrb_state* M, V self) {
  V other;
  mrb_get_args(M, "o", &other);
  if (mrb_obj_equal(M, self, other))
    return self;
  const T& src = DataType<T>::get(M, other);
  if (DATA_PTR(self))
    DataType<T>::get(M, self) = src;
  else
    DataType<T>::alloc_obj(M, self) = src;
  return self;
}

// Table#[] after the arguments are read; also rgss_table_aref_impl, the entry
// bc2cpp's closed index helper calls with its own arguments.
mrb_value table_get_impl(mrb_state* M,
                         V self,
                         mrb_int x,
                         mrb_int y,
                         mrb_int z) {
  Table& t = DataType<Table>::get(M, self);
  long i = table_index(t, x, y, z);
  if (i < 0)
    return mrb_nil_value();
  return mrb_fixnum_value(t.data[i]);
}

mrb_value table_get(mrb_state* M, V self) {
  mrb_int x, y = 0, z = 0;
  mrb_get_args(M, "i|ii", &x, &y, &z);
  return table_get_impl(M, self, x, y, z);
}

// A write outside the table is dropped, and the value is only converted once it
// is going to be stored. The order matters, because a game's own scripts lean
// on it: Pray for You's `map_light` walks `for x in 0..(self.width)` —
// inclusive, so one past the edge — and does `@passages_data[x, y] |= 0x0f`. At
// the edge the read answers nil, `nil | 0x0f` is `true`, and that `true` comes
// back here as the value of a write RGSS was always going to ignore. Converting
// the arguments up front (mrb_get_args "ii|ii") raised "TypeError: true cannot
// be converted to Integer" instead, which killed the game on New Game. An
// *in-range* write of a non-Integer still raises, as it should.
mrb_value table_set_impl(mrb_state* M,
                         V self,
                         mrb_int argc,
                         mrb_value a0,
                         mrb_value a1,
                         mrb_value a2,
                         mrb_value a3) {
  mrb_int x = mrb_as_int(M, a0), y = 0, z = 0;
  mrb_value v;
  if (argc == 2) {
    v = a1;
  } else if (argc == 3) {
    y = mrb_as_int(M, a1);
    v = a2;
  } else {
    y = mrb_as_int(M, a1);
    z = mrb_as_int(M, a2);
    v = a3;
  }
  Table& t = DataType<Table>::get(M, self);
  const long i = table_index(t, x, y, z);
  if (i < 0)
    return v;
  t.data[i] = (int16_t)mrb_as_int(M, v);
  return v;
}

mrb_value table_set(mrb_state* M, V self) {
  mrb_value a0, a1, a2 = mrb_nil_value(), a3 = mrb_nil_value();
  mrb_get_args(M, "oo|oo", &a0, &a1, &a2, &a3);
  return table_set_impl(M, self, mrb_get_argc(M), a0, a1, a2, a3);
}

mrb_value table_resize(mrb_state* M, V self) {
  mrb_int a, b = 1, c = 1;
  mrb_get_args(M, "i|ii", &a, &b, &c);
  mrb_int argc = mrb_get_argc(M);
  Table& t = DataType<Table>::get(M, self);
  int32_t nx = a, ny = argc >= 2 ? b : 1, nz = argc >= 3 ? c : 1;
  std::vector<int16_t> nd((size_t)nx * ny * nz, 0);
  for (int32_t z = 0; z < std::min(nz, t.zsize); ++z)
    for (int32_t y = 0; y < std::min(ny, t.ysize); ++y)
      for (int32_t x = 0; x < std::min(nx, t.xsize); ++x)
        nd[x + y * (long)nx + z * (long)nx * ny] =
            t.data[x + y * (long)t.xsize + z * (long)t.xsize * t.ysize];
  t.dim = argc;
  t.xsize = nx;
  t.ysize = ny;
  t.zsize = nz;
  t.data = std::move(nd);
  return self;
}

// Table#_shift(dx, dy): every layer's cell (x, y) takes the value of (x + dx,
// y + dy); a cell with no such neighbour keeps its own. For a grid that follows
// a scrolling view.
mrb_value table_shift(mrb_state* M, V self) {
  mrb_int dx, dy;
  mrb_get_args(M, "ii", &dx, &dy);
  Table& t = DataType<Table>::get(M, self);
  const mrb_int w = t.xsize, h = t.ysize;
  if (dx <= -w || dx >= w || dy <= -h || dy >= h)
    return self;
  const mrb_int x0 = std::max<mrb_int>(0, -dx), n = w - (dx < 0 ? -dx : dx);
  for (mrb_int z = 0; z < t.zsize; ++z) {
    int16_t* d = t.data.data() + static_cast<size_t>(z) * w * h;
    // rows in the order that reads each before it is written over
    for (mrb_int i = 0; i < h - (dy < 0 ? -dy : dy); ++i) {
      const mrb_int y = dy >= 0 ? i : h - 1 - i;
      std::memmove(d + y * w + x0, d + (y + dy) * w + x0 + dx,
                   static_cast<size_t>(n) * sizeof *d);
    }
  }
  return self;
}

mrb_value table_dump(mrb_state* M, V self) {
  Table& t = DataType<Table>::get(M, self);
  std::string s;
  auto put32 = [&s](uint32_t v) {
    char b[4];
    std::memcpy(b, &v, 4);
    s.append(b, 4);
  };
  put32(t.dim);
  put32(t.xsize);
  put32(t.ysize);
  put32(t.zsize);
  put32((uint32_t)t.data.size());
  for (int16_t v : t.data) {
    char b[2];
    std::memcpy(b, &v, 2);
    s.append(b, 2);
  }
  return mrb_str_new(M, s.data(), s.size());
}

mrb_value table_load_native_body(mrb_state* M,
                                 V self,
                                 const char* p,
                                 mrb_int len) {
  auto get32 = [p, len](mrb_int off) -> uint32_t {
    uint32_t v = 0;
    if (off + 4 <= len)
      std::memcpy(&v, p + off, 4);
    return v;
  };
  V obj = DataType<Table>::make(M, mrb_class_ptr(self));
  Table& t = DataType<Table>::get(M, obj);
  t.dim = get32(0);
  t.xsize = get32(4);
  t.ysize = get32(8);
  t.zsize = get32(12);
  uint32_t count = get32(16);
  t.data.assign(count, 0);
  for (uint32_t i = 0; i < count; ++i) {
    int16_t v = 0;
    mrb_int off = 20 + (mrb_int)i * 2;
    if (off + 2 <= len)
      std::memcpy(&v, p + off, 2);
    t.data[i] = v;
  }
  return obj;
}

mrb_value table_load(mrb_state* M, V self) {
  const char* p;
  mrb_int len;
  mrb_get_args(M, "s", &p, &len);
  return table_load_native_body(M, self, p, len);
}

// ---- Bitmap ---------------------------------------------------------------

// Human-readable diagnostic for the most recent Bitmap load that reached (and
// failed inside) a real decoder. Exposed to Ruby via `Bitmap._load_error` so a
// failed windowskin/graphic load can report exactly which decoder gave up and
// why -- e.g. stb's "bad dist" on a corrupt/non-standard XYZ zlib stream --
// instead of a bare "Failed to init bitmap". Left untouched by plain
// file-not-found probes so the informative message survives the loader's
// subsequent extension attempts.
static std::string g_bitmap_load_error;

// Whether any decoder was handed bytes at all since the current Bitmap load
// began. Both diagnostics above are *globals that survive a failed load*: stb
// keeps its failure reason until the next decode sets one, and
// g_bitmap_load_error until the next decoder fails. A name that matched no file
// anywhere -- the RTP asset a released game references but does not pack --
// runs no decoder, so reporting either of them attributes some earlier file's
// error to it. Worse, stb's reason after *any* successful PNG is "no SOI": both
// stbi__load_main and stbi__info_main try JPEG first, and its header check
// fails on a PNG's magic without clearing the reason on the PNG's later
// success. Every missing asset in a PNG game therefore came out as
// "(no SOI)" -- a JPEG complaint about a file that was never opened. This flag
// lets the Ruby loader say "not found" instead. Reset per load by
// `Bitmap._begin_load`, read back through `Bitmap._decoder_ran?`.
static bool g_bitmap_decoder_ran = false;

static void set_bitmap_load_error(const char* fmt, ...) {
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  std::vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  g_bitmap_load_error = buf;
}

// xyz_inflate, png_tol and the indexed decoders (INDEXED_BITMAP).
#include "rgss_indexed_decode.hxx"

// An XYZ image as a freshly stb-allocated buffer (free with stbi_image_free)
// of width*height*4 bytes in B, G, R, A byte order, setting *w/*h/*c.
// When `trans` is set the first palette entry is treated as the transparent
// colour, matching stb's transparent-palette handling for PNGs.
static uint8_t* load_xyz_mem(const uint8_t* data,
                             size_t sz,
                             const char* label,
                             int* w,
                             int* h,
                             int* c,
                             bool trans) {
  int width = 0, height = 0;
  char* raw = xyz_inflate(data, sz, label, &width, &height);
  if (!raw)
    return nullptr;
  const uint8_t* pal = reinterpret_cast<const uint8_t*>(raw);
  const uint8_t* idx = pal + 768;

  uint8_t* out = (uint8_t*)stbi__malloc((size_t)width * height * 4);
  if (!out) {
    stbi_image_free(raw);
    return nullptr;
  }
  for (int i = 0; i < width * height; ++i) {
    const uint8_t p = idx[i];
    out[i * 4 + 0] = pal[p * 3 + 2];               // B
    out[i * 4 + 1] = pal[p * 3 + 1];               // G
    out[i * 4 + 2] = pal[p * 3 + 0];               // R
    out[i * 4 + 3] = (trans && p == 0) ? 0 : 255;  // A
  }
  stbi_image_free(raw);
  *w = width;
  *h = height;
  *c = 4;
  return out;
}

// Decode `d` as a PNG using the tolerant inflater above. Returns a freshly
// stb-allocated (free with stbi_image_free) width*height*4 B, G, R, A buffer
// and sets *w/*h/*c, or nullptr when the bytes are not a PNG this fallback
// handles (non-interlaced; bit depth 8, or indexed 1/2/4). `trans` maps palette
// index 0 to transparent, matching the primary loader's colour-key handling.
//
// Takes the bytes rather than a path, like load_xyz_mem above, so an entry read
// out of an encrypted RGSSAD archive gets the same fallback a loose file does;
// `label` only names the source in the diagnostics.
static uint8_t* load_png_tolerant_mem(const uint8_t* d,
                                      size_t sz,
                                      const char* label,
                                      int* wout,
                                      int* hout,
                                      int* c,
                                      bool trans) {
  static const uint8_t sig[8] = {0x89, 0x50, 0x4e, 0x47,
                                 0x0d, 0x0a, 0x1a, 0x0a};
  if (sz < 8 || std::memcmp(d, sig, 8) != 0)
    return nullptr;

  int w = 0, h = 0, depth = 0, ct = 0, interlace = 0;
  std::vector<uint8_t> idat, plte, trns;
  size_t i = 8;
  while (i + 8 <= sz) {
    const uint32_t len = png_tol::be32(d + i);
    const uint8_t* typ = d + i + 4;
    const uint8_t* body = d + i + 8;
    if (i + 12 + len > sz)
      break;
    if (!std::memcmp(typ, "IHDR", 4) && len >= 13) {
      w = (int)png_tol::be32(body);
      h = (int)png_tol::be32(body + 4);
      depth = body[8];
      ct = body[9];
      interlace = body[12];
    } else if (!std::memcmp(typ, "IDAT", 4)) {
      idat.insert(idat.end(), body, body + len);
    } else if (!std::memcmp(typ, "PLTE", 4)) {
      plte.assign(body, body + len);
    } else if (!std::memcmp(typ, "tRNS", 4)) {
      trns.assign(body, body + len);
    } else if (!std::memcmp(typ, "IEND", 4)) {
      break;
    }
    i += 12 + len;
  }
  if (w <= 0 || h <= 0 || interlace != 0)
    return nullptr;
  if (depth != 8 && !(ct == 3 && (depth == 1 || depth == 2 || depth == 4)))
    return nullptr;
  int channels;
  switch (ct) {
    case 0:
      channels = 1;
      break;
    case 2:
      channels = 3;
      break;
    case 3:
      channels = 1;
      break;
    case 4:
      channels = 2;
      break;
    case 6:
      channels = 4;
      break;
    default:
      return nullptr;
  }
  if (ct == 3 && plte.size() < 3)
    return nullptr;

  const size_t rowbytes = ((size_t)w * channels * depth + 7) / 8;
  int bpp = (channels * depth + 7) / 8;
  if (bpp < 1)
    bpp = 1;
  std::vector<uint8_t> filt((rowbytes + 1) * (size_t)h, 0);
  const long need = (long)((rowbytes + 1) * (size_t)h);
  if (png_tol::inflate_tolerant(idat.data(), idat.size(), filt) < need) {
    set_bitmap_load_error(
        "PNG %dx%d depth %d colortype %d '%s': tolerant inflate produced too "
        "little data",
        w, h, depth, ct, label);
    return nullptr;
  }

  std::vector<uint8_t> raw;
  png_tol::unfilter(filt.data(), rowbytes, bpp, h, raw);

  uint8_t* out = (uint8_t*)stbi__malloc((size_t)w * h * 4);
  if (!out)
    return nullptr;
  auto set = [&](int px, int R, int G, int B, int A) {
    out[px * 4 + 0] = (uint8_t)B;
    out[px * 4 + 1] = (uint8_t)G;
    out[px * 4 + 2] = (uint8_t)R;
    out[px * 4 + 3] = (uint8_t)A;
  };
  const int palcount = (int)(plte.size() / 3);
  for (int y = 0; y < h; y++) {
    const uint8_t* row = &raw[(size_t)rowbytes * y];
    for (int x = 0; x < w; x++) {
      const int px = y * w + x;
      if (ct == 3) {
        int idx;
        if (depth == 8) {
          idx = row[x];
        } else {
          const int per = 8 / depth;
          const int shift = (per - 1 - (x % per)) * depth;
          idx = (row[x / per] >> shift) & ((1 << depth) - 1);
        }
        if (idx >= palcount)
          idx = palcount ? palcount - 1 : 0;
        int A = 255;
        if (trans && idx == 0)
          A = 0;
        if ((size_t)idx < trns.size())
          A = trns[idx];
        set(px, plte[idx * 3], plte[idx * 3 + 1], plte[idx * 3 + 2], A);
      } else if (ct == 2) {
        set(px, row[x * 3], row[x * 3 + 1], row[x * 3 + 2], 255);
      } else if (ct == 6) {
        set(px, row[x * 4], row[x * 4 + 1], row[x * 4 + 2], row[x * 4 + 3]);
      } else if (ct == 0) {
        const int g = row[x];
        set(px, g, g, g, 255);
      } else {  // ct == 4, grayscale + alpha
        const int g = row[x * 2];
        set(px, g, g, g, row[x * 2 + 1]);
      }
    }
  }
  *wout = w;
  *hout = h;
  *c = 4;
  return out;
}

// Ruby: Bitmap._load_error -> the detailed diagnostic set by the last decoder
// that opened a file and failed inside it (see g_bitmap_load_error).
mrb_value bmp_load_error(mrb_state* M, V self) {
  (void)self;
  return mrb_str_new_cstr(M, g_bitmap_load_error.c_str());
}

// Ruby: Bitmap._stbi_error -> stb_image's raw failure reason for the most
// recent decode attempt (e.g. "bad dist", "unknown image type"). Only
// meaningful when `_decoder_ran?` says this load reached a decoder; stb never
// clears it, so otherwise it is whatever some earlier image left behind.
mrb_value bmp_stbi_error(mrb_state* M, V self) {
  (void)self;
  const char* r = stbi_failure_reason();
  return mrb_str_new_cstr(M, r ? r : "");
}

// Ruby: Bitmap._begin_load -> nil. Drops the diagnostics left by whatever
// loaded last, so a failure reports this load's reason or none at all. Called
// once per Bitmap#initialize, before the candidate search -- not per candidate,
// which would throw away the very message a failed decode is trying to report
// while the loader goes on to try the remaining extensions.
mrb_value bmp_begin_load(mrb_state* M, V self) {
  (void)M;
  (void)self;
  g_bitmap_load_error.clear();
  g_bitmap_decoder_ran = false;
  return mrb_nil_value();
}

// Ruby: Bitmap._decoder_ran? -> whether any bytes reached a decoder since
// `_begin_load` (see g_bitmap_decoder_ran).
mrb_value bmp_decoder_ran(mrb_state* M, V self) {
  (void)M;
  (void)self;
  return mrb_bool_value(g_bitmap_decoder_ran);
}

mrb_value bmp_init_size_native_body(mrb_state* M,
                                    mrb_value self,
                                    mrb_int w,
                                    mrb_int h) {
  DataType<Bitmap>::alloc_obj(M, self, w, h, kPixelARGB8888, LazyPixels{});
  return self;
}

mrb_value bmp_init_size(mrb_state* M, mrb_value self) {
  mrb_int w, h;
  mrb_get_args(M, "ii", &w, &h);
  return bmp_init_size_native_body(M, self, w, h);
}

// RGSS's own RPG::Cache clones a cached bitmap before recolouring it:
//
//     @cache[key] = @cache[path].clone
//     @cache[key].hue_change(hue)
//
// so the plain and hue-rotated variants of a charset share one decode of the
// file. mruby's clone/dup copy the instance variables and then call
// initialize_copy, which for a data object is the only place the native payload
// can be copied -- without this the copy carried no pixels at all and the first
// use of it raised "uninitialized RGSS::Bitmap", which is why RPG::Cache here
// used to load the file a second time instead.
//
// The pixels are *copied*, not shared, and that is the whole point: hue_change
// rewrites the buffer in place, so a shallow copy would have recoloured the
// cache's original along with the variant. The copy starts dirty so anything
// already showing it repaints, and gets its own Font, so setting a size or
// colour on the clone cannot reach back into the bitmap it came from.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value bmp_init_copy_native_body(mrb_state* M, V self, mrb_value other) {
  if (mrb_obj_equal(M, self, other))
    return self;
  const Bitmap& src = DataType<Bitmap>::get(M, other);
  Bitmap& dst = DATA_PTR(self)
                    ? DataType<Bitmap>::get(M, self)
                    : DataType<Bitmap>::alloc_obj(M, self, src.width,
                                                  src.height, src.format);
  dst = src;
  dst.dirty = true;

  const mrb_sym font_iv = MRB_IVSYM(font);
  const V font = mrb_iv_get(M, self, font_iv);
  if (!mrb_nil_p(font)) {
    // Font defines no dup: while Kernel#dup (kernel.c's mrb_obj_dup) answers
    // it, call that function; a script's own Font#dup is still called.
    struct RClass* fc = mrb_class(M, font);
    const mrb_method_t dup = mrb_method_search_vm(M, &fc, MRB_SYM(dup));
    const bool kernel_dup = !MRB_METHOD_UNDEF_P(dup) &&
                            MRB_METHOD_FUNC_P(dup) &&
                            MRB_METHOD_FUNC(dup) == mrb_obj_dup;
    mrb_iv_set(M, self, font_iv,
               kernel_dup ? mrb_obj_dup(M, font)
                          : mrb_funcall_id(M, font, MRB_SYM(dup), 0));
  }
  return self;
}

mrb_value bmp_init_copy(mrb_state* M, V self) {
  V other;
  mrb_get_args(M, "o", &other);
  return bmp_init_copy_native_body(M, self, other);
}
#endif  // !defined(WIO_TERMINAL)

// One frame of RGSS's Graphics.transition(duration, filename, vague) with a
// transition *graphic*: a greyscale image whose brightness at each pixel says
// when that pixel gives way to the new screen. Dark areas go first, light ones
// last, and `vague` is how soft the boundary between the two is -- which is how
// a game gets a spiral wipe, a shatter, or the pentagram RMXP ships as its
// default battle transition, instead of a flat fade.
//
// `self` is the frozen frame (Graphics.freeze's snapshot, which the transition
// draws over the new screen); this rewrites its **alpha** so it dissolves in
// the shape of the map, and the caller shows it through an ordinary Sprite. Per
// pixel, with t the map's brightness and prog the frame's progress, both 0..1:
//
//     keep = clamp((t - prog) / vague, 0, 1)
//
// which is the same expression the shader-based players evaluate on the GPU;
// there is no shader here, so it runs over the buffer once per frame. `keep`
// only ever falls as prog advances, so the snapshot can be rewritten in place.
// A `vague` of 0 is the hard-edged wipe RGSS gives that argument.
//
// The map is sampled nearest-neighbour, so a transition graphic that is not the
// screen's size still covers it (RGSS's own are 640x480, but community ones are
// not always). Greyscale means any one channel will do; red, as the shader
// players read.
mrb_value bmp_transition_alpha_native_body(mrb_state* M,
                                           V self,
                                           mrb_value map_v,
                                           rgss::Real prog,
                                           rgss::Real vague) {
  Bitmap& dst = DataType<Bitmap>::get(M, self);
  const Bitmap& map = DataType<Bitmap>::get(M, map_v);
  promote_to_direct(dst);
  const unsigned bpp = pixel_size(dst.format);
  const unsigned map_bpp = pixel_size(map.direct_format);
  // Without an alpha channel on the still there is nothing to dissolve, and
  // without colour channels on the map there is no brightness to read. Either
  // way the caller's plain fade is a better answer than a no-op.
  if (bpp < 4 || map_bpp < 3 || dst.width <= 0 || dst.height <= 0 ||
      map.width <= 0 || map.height <= 0)
    return mrb_false_value();
  for (int32_t y = 0; y < dst.height; ++y) {
    const int32_t my =
        static_cast<int32_t>(static_cast<int64_t>(y) * map.height / dst.height);
    uint8_t* row = dst.buffer.data() + static_cast<size_t>(y) * dst.width * bpp;
    for (int32_t x = 0; x < dst.width; ++x) {
      const int32_t mx =
          static_cast<int32_t>(static_cast<int64_t>(x) * map.width / dst.width);
      int mr, mg, mb, ma;
      bmp_read(map, mx, my, mr, mg, mb, ma);
      const rgss::Real t =
          static_cast<rgss::Real>(mr) / static_cast<rgss::Real>(255);
      rgss::Real keep = vague <= static_cast<rgss::Real>(0)
                            ? (t > prog ? static_cast<rgss::Real>(1)
                                        : static_cast<rgss::Real>(0))
                            : (t - prog) / vague;
      if (keep < static_cast<rgss::Real>(0))
        keep = static_cast<rgss::Real>(0);
      else if (keep > static_cast<rgss::Real>(1))
        keep = static_cast<rgss::Real>(1);
      row[static_cast<size_t>(x) * bpp + 3] = static_cast<uint8_t>(
          keep * static_cast<rgss::Real>(255) + static_cast<rgss::Real>(0.5));
    }
  }
  dst.dirty = true;
  return mrb_true_value();
}

mrb_value bmp_transition_alpha(mrb_state* M, V self) {
  V map_v;
  mrb_value prog_v, vague_v;
  mrb_get_args(M, "ooo", &map_v, &prog_v, &vague_v);
  return bmp_transition_alpha_native_body(M, self, map_v,
                                          rgss::fraction_arg(M, prog_v),
                                          rgss::fraction_arg(M, vague_v));
}

// Read a whole file. Answers false when it cannot be opened or read fully, so
// the caller can fall through to the next candidate path in silence.
static bool slurp_file(const char* f, std::vector<uint8_t>& out) {
  std::FILE* fp = std::fopen(f, "rb");
  if (!fp)
    return false;
  std::fseek(fp, 0, SEEK_END);
  const long sz = std::ftell(fp);
  std::fseek(fp, 0, SEEK_SET);
  if (sz <= 0) {
    std::fclose(fp);
    return false;
  }
  out.resize((size_t)sz);
  const size_t got = std::fread(out.data(), 1, (size_t)sz, fp);
  std::fclose(fp);
  return got == (size_t)sz;
}

#ifdef RGSS_FOLD_FILE_CASE
static std::string fold_case(std::string s) {
  for (char& c : s)
    if (c >= 'A' && c <= 'Z')
      c = static_cast<char>(c - 'A' + 'a');
  return s;
}

// The spelling on disk of a path whose case differs from it, or "" when there
// is none: games are made on Windows, where "Graphics/ACB/ai.png" opens
// "Graphics/ACB/AI.PNG". A folder is listed again only when it has changed.
static std::string path_ignoring_case(const std::string& path) {
  struct Folder {
    timespec changed;
    std::unordered_map<std::string, std::string> names;
  };
  static std::unordered_map<std::string, Folder> folders;
  const size_t slash = path.find_last_of('/');
  if (slash == path.size() - 1)
    return "";
  std::string folder = slash == std::string::npos ? "." : path.substr(0, slash);
  if (folder.empty())
    folder = "/";
  struct stat st;
  if (stat(folder.c_str(), &st) != 0) {
    if (folder == "." || folder == "/")
      return "";
    folder = path_ignoring_case(folder);
    if (folder.empty() || stat(folder.c_str(), &st) != 0)
      return "";
  }
  auto known = folders.find(folder);
  if (known == folders.end() ||
      known->second.changed.tv_sec != st.st_mtim.tv_sec ||
      known->second.changed.tv_nsec != st.st_mtim.tv_nsec) {
    Folder listed;
    listed.changed = st.st_mtim;
    if (DIR* d = opendir(folder.c_str())) {
      while (const dirent* e = readdir(d))
        listed.names.emplace(fold_case(e->d_name), e->d_name);
      closedir(d);
    }
    known = folders.insert_or_assign(folder, std::move(listed)).first;
  }
  const auto& names = known->second.names;
  const auto name = names.find(
      fold_case(slash == std::string::npos ? path : path.substr(slash + 1)));
  return name == names.end() ? "" : folder + "/" + name->second;
}
#endif

// MAPPED_FILE (include/rgss_rom_bitmaps.h): the platform's in-place files.
static rgss_file_map_fn g_file_map = nullptr;

extern "C" void rgss_set_file_map(rgss_file_map_fn map) {
  g_file_map = map;
}

// The bytes of file `f`: in place when the platform maps it, else read into
// `buf`. False as slurp_file answers it.
static bool file_bytes(const char* f,
                       std::vector<uint8_t>& buf,
                       const uint8_t*& data,
                       size_t& size) {
  if (const void* p = g_file_map ? g_file_map(f, &size) : nullptr) {
    data = static_cast<const uint8_t*>(p);
    return size > 0;
  }
  if (!slurp_file(f, buf))
    return false;
  data = buf.data();
  size = buf.size();
  return true;
}

// Decode image bytes into `self` (a Bitmap). Shared by Bitmap#_init_file and
// #_init_memory: everything below is format work with no notion of where the
// bytes came from, which is what lets an entry pulled out of an encrypted
// RGSSAD archive go through the exact same decoders — stb, then the XYZ and
// tolerant-PNG fallbacks — as a loose file. `label` only names the source in
// the diagnostics. Answers false when nothing could decode it.
static bool bmp_decode_into(mrb_state* M,
                            mrb_value self,
                            const uint8_t* data,
                            size_t size,
                            const char* label,
                            bool trans) {
  int w, h, c;
  // Bytes in hand: from here on a failure is a decoder's, and worth reporting.
  g_bitmap_decoder_ran = true;
  if (indexed_bitmaps_enabled()) {
    IndexedImage ix;
    // XYZ goes straight to its own decoder below too: stb knows no format
    // that starts "XYZ1", so this is the decoder that would have run.
    if (load_png_indexed(data, size, trans, ix) ||
        load_xyz_indexed(data, size, label, trans, ix)) {
      // 0x0, then the decoded buffer: a sized one would be a second copy.
      if (!g_pixel_gc_hold)
        pixel_gc_pace(M, ix.idx.size());
      Bitmap& bmp = DataType<Bitmap>::alloc_obj(M, self, 0, 0, kPixelI8,
                                                /* decoded = */ true);
      bmp.width = ix.w;
      bmp.height = ix.h;
      bmp.buffer.swap(ix.idx);
      bmp.palette.swap(ix.pal);
      bmp.direct_format = ix.direct_bpp == 4 ? kPixelARGB8888 : kPixelRGB888;
      bmp.counter() += bmp.bytes();
      return true;
    }
  }
  stbi__png_transparent_palette = trans;
  // Every loader here hands back B, G, R(, A) byte order (see
  // load_xyz_mem and load_png_tolerant_mem, which build it themselves). stb
  // decodes to R, G, B(, A), so its output is swapped below instead of relying
  // on the vendored palette-only BGR hack: that covered indexed PNGs (all an
  // RPG2000 project has) and left every truecolour PNG and every JPEG with red
  // and blue exchanged -- which is what an RPG Maker XP RTP is full of. Caught
  // by diffing against the genuine RGSS runtime.
  stbi__png_to_bgr_palette = false;
  // The channel count has to be decided before decoding, because the bitmap's
  // pixel format must follow what we *ask* stb for. It used to follow the
  // file's own channel count instead, so an RGBA image loaded without `trans`
  // allocated a 4-byte-per-pixel bitmap and filled it from 3-channel data --
  // reading past the decoded buffer and drawing garbage. An XP windowskin
  // (truecolour + alpha, loaded opaque) hit exactly that.
  int probe_w = 0, probe_h = 0, probe_c = 0;
  const bool has_alpha =
      stbi_info_from_memory(data, (int)size, &probe_w, &probe_h, &probe_c) &&
      probe_c == 4;
  const int req = (trans || has_alpha) ? 4 : 3;
  // Whether the pixels came from stb (R, G, B order, so they need the swap) or
  // from one of the fallbacks above, which already emit that order.
  bool from_stb = true;
  std::shared_ptr<uint8_t> img(
      stbi_load_from_memory(data, (int)size, &w, &h, &c, req), stbi_image_free);
  if (!img) {
    from_stb = false;
    img.reset(load_xyz_mem(data, size, label, &w, &h, &c, trans),
              stbi_image_free);
  }
  // stb_image rejects some valid-enough PNGs (e.g. RPG Maker windowskins whose
  // deflate stream references a zero pre-history, giving "bad dist"); retry
  // with the tolerant PNG decoder before giving up.
  if (!img)
    img.reset(load_png_tolerant_mem(data, size, label, &w, &h, &c, trans),
              stbi_image_free);
  if (!img)
    return false;
  // The fallbacks always produce 4 channels; stb produced exactly what was
  // requested.
  const int channels = from_stb ? req : 4;
  Bitmap& bmp = DataType<Bitmap>::alloc_obj(
      M, self, w, h, channels == 4 ? kPixelARGB8888 : kPixelRGB888,
      /* decoded = */ true);
  std::memcpy(bmp.buffer.data(), img.get(), bmp.buffer.size());
  if (from_stb) {
    uint8_t* p = bmp.buffer.data();
    for (size_t i = 0; i + 3 <= bmp.buffer.size(); i += (size_t)channels)
      std::swap(p[i], p[i + 2]);
  }
  return true;
}

// ROM_BITMAP: palette images that scripts/wio/game_rom.rb decoded ahead of
// time (rgss_indexed_decode.hxx's own decoders, run on the host) into a
// section of the game ROM, read in place instead of into the heap. Layout,
// little-endian u32s from the section's start: "RGSSRB01", entry count, 0,
// then per entry, sorted by path: path offset (NUL-terminated, relative to
// the game directory), pixel offset (one index per pixel, width as stride),
// width, height, then for a load without and with the colour key the palette
// offset (256 B, G, R, A entries) and the direct decode's bytes per pixel.
// RGSS_ROM_BITMAPS=0 (environment or build define) copies an entry into the
// heap instead, as the decoder would have.
//
// ROM_BITMAP_SOURCE (include/rgss_rom_bitmaps.h): only the directory is
// mapped, and a source maps each entry's blobs on demand, pinned while a
// bitmap points into them (Bitmap::rom_src).
#ifndef RGSS_ROM_BITMAPS
#define RGSS_ROM_BITMAPS 1
#endif
static bool rom_bitmaps_enabled() {
#if RGSS_ROM_BITMAPS
  static const bool on = [] {
    const char* e = std::getenv("RGSS_ROM_BITMAPS");
    return !(e && std::strcmp(e, "0") == 0);
  }();
  return on;
#else
  return false;
#endif
}

struct RomBitmapEntry {
  uint32_t path_off, px_off, w, h;
  uint32_t pal_off[2], bpp[2];
};

struct RomBitmaps {
  const uint8_t* base = nullptr;
  uint32_t count = 0;
  std::string root;
  const rgss_rom_bitmap_source* src = nullptr;
  const RomBitmapEntry* entries() const {
    return reinterpret_cast<const RomBitmapEntry*>(base + 16);
  }
  const char* path(const RomBitmapEntry& e) const {
    return reinterpret_cast<const char*>(base + e.path_off);
  }
};
static RomBitmaps g_rom_bitmaps;
// Set by the first rgss_set_rom_bitmaps, after which the environment's
// section (rom_bitmaps_from_env) no longer applies.
static bool g_rom_bitmaps_set = false;

static uint32_t rom_u32(const uint8_t* p) {
  return p[0] | (p[1] << 8) | (p[2] << 16) | (uint32_t(p[3]) << 24);
}

// Checks every offset once here, so a lookup can trust the section: the
// table and paths within the `mapped` bytes at `base`, the blobs within the
// section's `size`.
static bool rom_bitmaps_valid(const uint8_t* base, size_t mapped, size_t size) {
  if (mapped < 16 || mapped > size || std::memcmp(base, "RGSSRB01", 8) != 0)
    return false;
  const uint32_t n = rom_u32(base + 8);
  if (reinterpret_cast<uintptr_t>(base) % alignof(RomBitmapEntry) != 0 ||
      n > (mapped - 16) / sizeof(RomBitmapEntry))
    return false;
  const RomBitmapEntry* e = reinterpret_cast<const RomBitmapEntry*>(base + 16);
  const char* prev = nullptr;
  for (uint32_t i = 0; i < n; ++i) {
    if (e[i].path_off >= mapped ||
        !std::memchr(base + e[i].path_off, 0, mapped - e[i].path_off) ||
        e[i].w == 0 || e[i].h == 0 || e[i].w > (1u << 15) ||
        e[i].h > (1u << 15) || e[i].px_off > size ||
        uint64_t(e[i].w) * e[i].h > size - e[i].px_off)
      return false;
    for (int t = 0; t < 2; ++t)
      if (e[i].pal_off[t] > size || size - e[i].pal_off[t] < 256 * 4 ||
          (e[i].bpp[t] != 3 && e[i].bpp[t] != 4))
        return false;
    const char* p = reinterpret_cast<const char*>(base + e[i].path_off);
    if (prev && std::strcmp(prev, p) >= 0)
      return false;
    prev = p;
  }
  return true;
}

static bool rom_bitmaps_install(const void* section,
                                size_t mapped,
                                size_t size,
                                const char* root,
                                const rgss_rom_bitmap_source* src) {
  g_rom_bitmaps = RomBitmaps{};
  g_rom_bitmaps_set = true;
  if (!section)
    return true;
  const uint8_t* base = static_cast<const uint8_t*>(section);
  if (!rom_bitmaps_valid(base, mapped, size)) {
    std::fprintf(stderr,
                 "[RGSS] ROM bitmaps: a malformed %lu-byte section; decoding "
                 "every image instead\n",
                 static_cast<unsigned long>(size));
    return false;
  }
  g_rom_bitmaps.base = base;
  g_rom_bitmaps.count = rom_u32(base + 8);
  g_rom_bitmaps.root = root ? root : "";
  g_rom_bitmaps.src = src;
  return true;
}

// See include/rgss_rom_bitmaps.h.
extern "C" bool rgss_set_rom_bitmaps(const void* section,
                                     size_t size,
                                     const char* root) {
  return rom_bitmaps_install(section, size, size, root, nullptr);
}

extern "C" bool rgss_set_rom_bitmap_source(const void* directory,
                                           size_t dir_size,
                                           size_t section_size,
                                           const char* root,
                                           const rgss_rom_bitmap_source* src) {
  return rom_bitmaps_install(directory, dir_size, section_size, root, src);
}

#if !defined(WIO_TERMINAL)
// RGSS_ROM_BITMAPS_IMAGE names a section file (game_rom.rb --bitmaps-out)
// and RGSS_ROM_BITMAPS_ROOT the game directory, so a host run takes the ROM
// path too.
static std::vector<uint8_t> g_rom_bitmaps_host;
static void rom_bitmaps_from_env() {
  if (g_rom_bitmaps_set)
    return;
  g_rom_bitmaps_set = true;
  const char* img = std::getenv("RGSS_ROM_BITMAPS_IMAGE");
  if (!img || !*img)
    return;
  if (!slurp_file(img, g_rom_bitmaps_host)) {
    std::fprintf(stderr, "[RGSS] ROM bitmaps: cannot read %s\n", img);
    return;
  }
  const char* root = std::getenv("RGSS_ROM_BITMAPS_ROOT");
  rgss_set_rom_bitmaps(g_rom_bitmaps_host.data(), g_rom_bitmaps_host.size(),
                       root ? root : "");
}
#endif

// The entry for the file `f`, or nullptr.
static const RomBitmapEntry* rom_bitmap_find(const char* f) {
#if !defined(WIO_TERMINAL)
  rom_bitmaps_from_env();
#endif
  const RomBitmaps& r = g_rom_bitmaps;
  if (!r.base)
    return nullptr;
  const size_t n = r.root.size();
  if (n) {
    if (std::strncmp(f, r.root.data(), n) != 0 || f[n] != '/')
      return nullptr;
    f += n + 1;
  }
  const RomBitmapEntry* e = r.entries();
  size_t lo = 0, hi = r.count;
  while (lo < hi) {
    const size_t mid = (lo + hi) / 2;
    const int c = std::strcmp(r.path(e[mid]), f);
    if (c == 0)
      return &e[mid];
    if (c < 0)
      lo = mid + 1;
    else
      hi = mid;
  }
  return nullptr;
}

// Loads `f` from the ROM bitmaps when it is there. The packer leaves an
// entry's file out of the image, so this answers for it even with
// RGSS_ROM_BITMAPS=0 or RGSS_INDEXED_BITMAPS=0.
static bool bmp_init_rom(mrb_state* M,
                         mrb_value self,
                         const char* f,
                         bool trans) {
  const RomBitmapEntry* e = rom_bitmap_find(f);
  if (!e)
    return false;
  const uint8_t* px;
  const uint8_t* pal;
  // Holds the source's pin until the bitmap takes it, so a raise in between
  // (alloc_obj's) does not leave the entry pinned for good.
  struct Pin {
    const rgss_rom_bitmap_source* src;
    uint32_t index;
    ~Pin() {
      if (src)
        src->release(src->ctx, index);
    }
  } pin{nullptr, static_cast<uint32_t>(e - g_rom_bitmaps.entries())};
  if (const rgss_rom_bitmap_source* src = g_rom_bitmaps.src) {
    rgss_rom_bitmap_view v;
    rgss_rom_fetch_result got = src->fetch(src->ctx, pin.index, &v);
    if (got == RGSS_ROM_FETCH_FULL) {
      // The pins of bitmaps nothing holds any more go with their collection.
      mrb_full_gc(M);
      got = src->fetch(src->ctx, pin.index, &v);
    }
    if (got != RGSS_ROM_FETCH_OK)
      return false;
    pin.src = src;
    px = v.px;
    pal = v.pal[trans];
  } else {
    px = g_rom_bitmaps.base + e->px_off;
    pal = g_rom_bitmaps.base + e->pal_off[trans];
  }
  // Built empty: an I8 buffer of the full size would be the very copy this
  // avoids.
  Bitmap& bmp = DataType<Bitmap>::alloc_obj(M, self, 0, 0, kPixelI8,
                                            /* decoded = */ true);
  bmp.width = static_cast<int32_t>(e->w);
  bmp.height = static_cast<int32_t>(e->h);
  bmp.direct_format = e->bpp[trans] == 4 ? kPixelARGB8888 : kPixelRGB888;
  if (rom_bitmaps_enabled()) {
    bmp.rom_px = px;
    bmp.rom_pal = pal;
    bmp.rom_src = pin.src;
    bmp.rom_index = pin.index;
    pin.src = nullptr;
  } else {
    bmp.counter() -= bmp.bytes();
    bmp.buffer.assign(px, px + size_t(e->w) * e->h);
    bmp.palette.assign(pal, pal + 256 * 4);
    bmp.counter() += bmp.bytes();
  }
  if (!indexed_bitmaps_enabled())
    promote_to_direct(bmp);
  return true;
}

#if !defined(WIO_TERMINAL)
// Ruby: Bitmap._pixel_bytes -> the heap bytes every live bitmap's pixels and
// palettes take (the tests' view of LAZY_PIXELS).
mrb_value bmp_s_pixel_bytes(mrb_state* M, V self) {
  (void)self;
  return mrb_int_value(
      M, static_cast<mrb_int>(g_bitmap_bytes_decoded + g_bitmap_bytes_blank));
}

// Ruby: Bitmap._rom_bitmaps(section or nil, root) -> whether it was taken.
// The tests' way in to the ROM path. Each section is copied and kept for good:
// bitmaps loaded from an earlier one still point into it.
static std::vector<std::unique_ptr<std::vector<uint8_t>>> g_rom_bitmaps_ruby;
mrb_value bmp_s_rom_bitmaps(mrb_state* M, V self) {
  (void)self;
  mrb_value sec;
  const char* root;
  mrb_get_args(M, "oz", &sec, &root);
  if (mrb_nil_p(sec))
    return mrb_bool_value(rgss_set_rom_bitmaps(nullptr, 0, nullptr));
  sec = mrb_ensure_string_type(M, sec);
  const uint8_t* p = reinterpret_cast<const uint8_t*>(RSTRING_PTR(sec));
  g_rom_bitmaps_ruby.push_back(
      std::make_unique<std::vector<uint8_t>>(p, p + RSTRING_LEN(sec)));
  const std::vector<uint8_t>& v = *g_rom_bitmaps_ruby.back();
  return mrb_bool_value(rgss_set_rom_bitmaps(v.data(), v.size(), root));
}

// The tests' ROM_BITMAP_SOURCE: maps entries out of a whole section in memory,
// counting pins, and answers FULL once `limit` entries are pinned (FAILED for
// every entry when `limit` is 0).
struct TestRomSource {
  rgss_rom_bitmap_source api;
  std::vector<uint8_t> section;
  std::vector<uint32_t> pins;
  uint32_t limit;
};
static std::vector<std::unique_ptr<TestRomSource>> g_rom_sources_ruby;

static rgss_rom_fetch_result test_rom_fetch(void* ctx,
                                            uint32_t index,
                                            rgss_rom_bitmap_view* out) {
  TestRomSource& t = *static_cast<TestRomSource*>(ctx);
  if (t.limit == 0 || index >= t.pins.size())
    return RGSS_ROM_FETCH_FAILED;
  if (!t.pins[index] && std::count_if(t.pins.begin(), t.pins.end(),
                                      [](uint32_t n) { return n != 0; }) >=
                            static_cast<long>(t.limit))
    return RGSS_ROM_FETCH_FULL;
  const RomBitmapEntry& e =
      reinterpret_cast<const RomBitmapEntry*>(t.section.data() + 16)[index];
  out->px = t.section.data() + e.px_off;
  out->pal[0] = t.section.data() + e.pal_off[0];
  out->pal[1] = t.section.data() + e.pal_off[1];
  ++t.pins[index];
  return RGSS_ROM_FETCH_OK;
}

static void test_rom_release(void* ctx, uint32_t index) {
  TestRomSource& t = *static_cast<TestRomSource*>(ctx);
  if (index >= t.pins.size() || t.pins[index] == 0) {
    std::fprintf(stderr, "[RGSS] ROM bitmaps: entry %u released unpinned\n",
                 static_cast<unsigned>(index));
    std::abort();
  }
  --t.pins[index];
}

// Ruby: Bitmap._rom_bitmap_source(section, root, limit) -> whether it was
// taken. The directory is the section's bytes before its first blob.
mrb_value bmp_s_rom_bitmap_source(mrb_state* M, V self) {
  (void)self;
  mrb_value sec;
  const char* root;
  mrb_int limit;
  mrb_get_args(M, "Szi", &sec, &root, &limit);
  auto t = std::make_unique<TestRomSource>();
  const uint8_t* p = reinterpret_cast<const uint8_t*>(RSTRING_PTR(sec));
  t->section.assign(p, p + RSTRING_LEN(sec));
  t->limit = static_cast<uint32_t>(limit);
  size_t dir = t->section.size();
  const uint32_t n = t->section.size() >= 16 ? rom_u32(p + 8) : 0;
  if (n <= (t->section.size() - std::min<size_t>(t->section.size(), 16)) /
               sizeof(RomBitmapEntry)) {
    const RomBitmapEntry* e = reinterpret_cast<const RomBitmapEntry*>(p + 16);
    for (uint32_t i = 0; i < n; ++i)
      dir = std::min<size_t>(
          dir, std::min({e[i].px_off, e[i].pal_off[0], e[i].pal_off[1]}));
  }
  t->pins.assign(n, 0);
  t->api = {test_rom_fetch, test_rom_release, t.get()};
  const bool ok = rgss_set_rom_bitmap_source(t->section.data(), dir,
                                             t->section.size(), root, &t->api);
  g_rom_sources_ruby.push_back(std::move(t));
  return mrb_bool_value(ok);
}

// Ruby: Bitmap._rom_bitmap_pins -> the pins every test source holds. A test
// hook: kept out of the direct-call table (binding_split.rb) by checking its
// arguments after the first statement, as the other hooks here do.
mrb_value bmp_s_rom_bitmap_pins(mrb_state* M, V self) {
  (void)self;
  mrb_get_args(M, "");
  mrb_int n = 0;
  for (const auto& t : g_rom_sources_ruby)
    for (uint32_t c : t->pins)
      n += c;
  return mrb_int_value(M, n);
}
#endif

mrb_value bmp_init_file(mrb_state* M, mrb_value self) {
  const char* f;
  mrb_bool trans = false;
  mrb_get_args(M, "z|b", &f, &trans);
  if (bmp_init_rom(M, self, f, trans))
    return self;
  std::vector<uint8_t> data;
  const uint8_t* bytes = nullptr;
  size_t size = 0;
  if (file_bytes(f, data, bytes, size) &&
      bmp_decode_into(M, self, bytes, size, f, trans))
    return self;
#ifdef RGSS_FOLD_FILE_CASE
  const std::string spelled = path_ignoring_case(f);
  if (!spelled.empty() && spelled != f && slurp_file(spelled.c_str(), data) &&
      bmp_decode_into(M, self, data.data(), data.size(), spelled.c_str(),
                      trans))
    return self;
#endif
#ifndef WIO_TERMINAL
  // Some archives store filenames in NFD form while the game data refers to
  // them in NFC (or vice versa); retry with the decomposed form before giving
  // up so accented paths still resolve. Skipped on wio: see to_nfd's own
  // comment above for why this ~94 KB uni-algo table set isn't worth it on a
  // 496 KB-flash target -- the exact same tradeoff applies here.
  const std::string nfd_f = una::norm::to_nfd_utf8(f);
  if (nfd_f != f && slurp_file(nfd_f.c_str(), data) &&
      bmp_decode_into(M, self, data.data(), data.size(), nfd_f.c_str(), trans))
    return self;
#endif
  return mrb_nil_value();
}

// Ruby: Bitmap#_init_memory(bytes, transparent = false) -> self or nil.
//
// The same decode as #_init_file over bytes already in hand. RGSS's Cache
// asks for every asset by name (`Bitmap.new("Graphics/Titles/...")`), and a
// released game packs those names into its encrypted Game.rgssad / .rgss2a /
// .rgss3a with nothing loose on disk — so the Ruby loader falls back to the
// archive and hands the decrypted bytes here.
mrb_value bmp_init_memory(mrb_state* M, mrb_value self) {
  const char* data;
  mrb_int size;
  mrb_bool trans = false;
  mrb_get_args(M, "s|b", &data, &size, &trans);
  if (size <= 0)
    return mrb_nil_value();
  if (!bmp_decode_into(M, self, reinterpret_cast<const uint8_t*>(data),
                       (size_t)size, "<archive entry>", trans))
    return mrb_nil_value();
  return self;
}

Bitmap& bmp_self(mrb_state* M, V self) {
  return DataType<Bitmap>::get(M, self);
}

// bmp_self without materializing a deferred bitmap: the recording draws and
// the size readers.
Bitmap& bmp_raw(mrb_state* M, V self) {
  return DataType<Bitmap>::raw(M, self);
}

// Bitmap#dispose nulls the data pointer but leaves the mruby wrapper object
// alive and non-nil (see obj_dispose), so mrb_get_args's "d" specifier -- which
// only raises on a type mismatch, not a null payload -- happily hands back a
// NULL RData-data-field value for an already-disposed source. Blt-style
// methods used to dereference that pointer directly and segfault the whole
// process; this turns it into a catchable RGSSError instead, matching real
// RGSS.
//
// `p` is whatever mrb_get_args' own "d" format specifier hands back --
// literally the RData's own `data` field (mrb_data_get_ptr's return value),
// which for a DataType<Bitmap>-backed object is now the shared_ptr<Bitmap>
// *box* (see DataType<T>'s own comment), not a Bitmap* directly. Every
// bmp_blt/bmp_blt_quads/bmp_copy_blt/bmp_stretch_blt call site below passes
// this straight through from its own "...d...", &DataType<Bitmap>::data_type
// mrb_get_args call -- fixed here in one place rather than at each of those
// four, so a future blt-style method reusing this same "d"-spec pattern
// inherits the right unwrapping for free.
Bitmap& bmp_require(mrb_state* M, void* p) {
  if (!p) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    mrb_raise(M, mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError)),
              "disposed Bitmap");
  }
  Bitmap& b = **reinterpret_cast<std::shared_ptr<Bitmap>*>(p);
  settle_for_access(b);
  return b;
}

// The shared owner behind a "d"-spec argument, for a draw recorded into a
// deferred bitmap (which keeps its sources alive).
const std::shared_ptr<Bitmap>& bmp_require_shared(mrb_state* M, void* p) {
  if (!p) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    mrb_raise(M, mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError)),
              "disposed Bitmap");
  }
  const std::shared_ptr<Bitmap>& s =
      *reinterpret_cast<std::shared_ptr<Bitmap>*>(p);
  ensure_pixels(*s);
  return s;
}

// Write an RGBA color into the bitmap at (x, y). ARGB8888 is stored as
// B, G, R, A bytes (and RGB888 as B, G, R), matching how images are loaded.
void bmp_put(Bitmap& b,
             mrb_int x,
             mrb_int y,
             rgss::Real r,
             rgss::Real g,
             rgss::Real bl,
             rgss::Real a) {
  if (x < 0 || y < 0 || x >= b.width || y >= b.height)
    return;
  promote_to_direct(b);
  const unsigned bpp = pixel_size(b.format);
  uint8_t* p = b.buffer.data() + ((size_t)y * b.width + x) * bpp;
  p[0] = (uint8_t)bl;
  p[1] = (uint8_t)g;
  p[2] = (uint8_t)r;
  if (bpp >= 4)
    p[3] = (uint8_t)a;
}

void bmp_read(const Bitmap& b,
              mrb_int x,
              mrb_int y,
              int& r,
              int& g,
              int& bl,
              int& a) {
  if (b.indexed()) {
    const uint8_t* p = b.pal() + b.px()[(size_t)y * b.width + x] * 4u;
    bl = p[0];
    g = p[1];
    r = p[2];
    a = p[3];
    return;
  }
  const unsigned bpp = pixel_size(b.format);
  const uint8_t* p = b.buffer.data() + ((size_t)y * b.width + x) * bpp;
  bl = p[0];
  g = p[1];
  r = p[2];
  a = bpp >= 4 ? p[3] : 255;
}

// Source-over composite of one pixel in *straight* (non-premultiplied) alpha.
//
// The obvious `src*a + dst*(255-a)` is only right when the destination is
// opaque. Onto a transparent pixel -- which is transparent *black* -- it drags
// the colour toward black while recording alpha `a`, so the composite that
// later draws the bitmap over the screen attenuates the same colour a second
// time. A window background blitted at RGSS's `back_opacity` 160 came out
// showing 8% of its skin instead of 63% (measured against the genuine RGSS
// runtime, which blends at exactly back_opacity/255).
//
// Straight alpha keeps the colour and lets the alpha carry the coverage:
//   out_a   = sa + da*(1 - sa)
//   out_rgb = (src*sa + dst*da*(1 - sa)) / out_a
// which reduces to the old formula when da is 255, so blits onto an opaque
// bitmap are unchanged.
void blend_over(Bitmap& dst,
                mrb_int x,
                mrb_int y,
                int r,
                int g,
                int b,
                int sa,
                int dr,
                int dg,
                int db,
                int da) {
  const int dw = da * (255 - sa) / 255;
  const int out_a = sa + dw;
  if (out_a <= 0)
    return;
  bmp_put(dst, x, y, (r * sa + dr * dw) / out_a, (g * sa + dg * dw) / out_a,
          (b * sa + db * dw) / out_a, out_a);
}

mrb_value bmp_width(mrb_state* M, V self) {
  return mrb_fixnum_value(bmp_raw(M, self).width);
}

mrb_value bmp_height(mrb_state* M, V self) {
  return mrb_fixnum_value(bmp_raw(M, self).height);
}

mrb_value bmp_rect(mrb_state* M, V self) {
  Bitmap& b = bmp_raw(M, self);
  const V args[] = {mrb_fixnum_value(0), mrb_fixnum_value(0),
                    mrb_fixnum_value(b.width), mrb_fixnum_value(b.height)};
  return mrb_obj_new(M,
                     mrb_class_get_under_id(
                         M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Rect)),
                     4, args);
}

void deferred_clear(Bitmap& b);
bool deferred_begin(Bitmap& b);

mrb_value bmp_clear(mrb_state* M, V self) {
  Bitmap& b = bmp_raw(M, self);
  if (b.deferred || deferred_begin(b)) {
    deferred_clear(b);
    b.dirty = true;
    return self;
  }
  if (b.indexed()) {
    // Blank again (LAZY_PIXELS) rather than a direct buffer of zeros.
    b.counter() -= b.bytes();
    std::vector<uint8_t>().swap(b.buffer);
    std::vector<uint8_t>().swap(b.palette);
    b.rom_px = b.rom_pal = nullptr;
    b.release_rom();
    b.format = b.direct_format;
    b.lazy = b.width > 0 && b.height > 0;
    b.counter() += b.bytes();
  } else if (!b.lazy) {
    promote_to_direct(b, /* keep = */ false);
    std::fill(b.buffer.begin(), b.buffer.end(), 0);
  }
  b.dirty = true;
  return self;
}

void fill_pixels(Bitmap& b,
                 mrb_int x,
                 mrb_int y,
                 mrb_int w,
                 mrb_int h,
                 const Color& c);

mrb_value bmp_fill_rect(mrb_state* M, V self) {
  Bitmap& b = bmp_raw(M, self);
  mrb_int x, y, w, h;
  V col;
  if (mrb_get_argc(M) <= 2) {
    V r;
    mrb_get_args(M, "oo", &r, &col);
    Rect& rc = DataType<Rect>::get(M, r);
    x = rc.x;
    y = rc.y;
    w = rc.width;
    h = rc.height;
  } else {
    mrb_get_args(M, "iiiio", &x, &y, &w, &h, &col);
    return rgss::bitmap_fill_rect_direct(
        M, self, mrb_int_value(M, x), mrb_int_value(M, y), mrb_int_value(M, w),
        mrb_int_value(M, h), col);
  }
  fill_pixels(b, x, y, w, h, DataType<Color>::get(M, col));
  b.dirty = true;
  return self;
}

int clamp_channel(int v) {
  return v < 0 ? 0 : (v > 255 ? 255 : v);
}

// RGSS Bitmap#tone_blt(src, tone): copy `src` into this bitmap, same size,
// applying an RGSS Tone.
//
// A tone is *not* a colour drawn on top -- it rescales what is already there,
// which is why it cannot be done the way the screen fade and flash are (a solid
// sprite composited at some opacity). Hence a real pixel pass.
//
// RGSS order, which RPG2000's Tint Screen reduces to: desaturate toward
// luminance by `gray` (0..255), then add the per-channel offsets (-255..255).
// Luminance uses the usual 299/587/114 weights. Alpha is copied untouched: a
// tone tints what is visible, it does not make anything more or less so.
//
// It writes into a separate destination rather than transforming in place
// because the caller redraws its layers only when they change; toning in place
// would re-tone an already-toned layer every frame and march it to black.
// The tone of one colour, as tone_blt's pass applies it.
static void
tone_color(int& r, int& g, int& b, int tr, int tg, int tb, int gray) {
  if (gray > 0) {
    const int lum = (r * 299 + g * 587 + b * 114) / 1000;
    r += (lum - r) * gray / 255;
    g += (lum - g) * gray / 255;
    b += (lum - b) * gray / 255;
  }
  r = clamp_channel(r + tr);
  g = clamp_channel(g + tg);
  b = clamp_channel(b + tb);
}

// Replace `dst`'s pixels with `indices` over `pal` (B, G, R, A entries): the
// palette form, for a dst whose every pixel the caller sets. The bytes are
// those of the direct pixels it stands for (see promote_to_direct).
static void become_indexed(Bitmap& dst,
                           std::vector<uint8_t>&& indices,
                           std::vector<uint8_t>&& pal) {
  dst.counter() -= dst.bytes();
  dst.buffer.swap(indices);
  dst.palette.swap(pal);
  dst.rom_px = dst.rom_pal = nullptr;
  dst.release_rom();
  dst.format = kPixelI8;
  dst.lazy = false;
  dst.counter() += dst.bytes();
}

static void tone_palette(uint8_t* pal, int tr, int tg, int tb, int gray) {
  for (size_t i = 0; i < 256; ++i) {
    uint8_t* p = pal + i * 4;
    int r = p[2], g = p[1], b = p[0];
    tone_color(r, g, b, tr, tg, tb, gray);
    p[0] = static_cast<uint8_t>(b);
    p[1] = static_cast<uint8_t>(g);
    p[2] = static_cast<uint8_t>(r);
  }
}

// TONED_INDEXED: a tone maps each colour on its own, so an indexed src's toned
// copy is its indices over the toned palette: an animation cell's 96x96 tone
// is 10 KB rather than 36 KB of direct pixels, and toning it in place
// (src == dst) allocates nothing. A decoded src (or a view of one) shares its
// indices outright (TONE_VIEW), so the copy is the 1 KB palette alone.
static bool tone_indexed(Bitmap& dst,
                         const std::shared_ptr<Bitmap>& src_owner,
                         int tr,
                         int tg,
                         int tb,
                         int gray) {
  const Bitmap& src = *src_owner;
  if (!src.indexed() || dst.deferred || pixel_size(dst.direct_format) != 4)
    return false;
  if (&src == &dst) {
    own_palette(dst);
    tone_palette(dst.palette.data(), tr, tg, tb, gray);
    return true;
  }
  const std::shared_ptr<ToneView>* src_view = src.tone_view();
  // A decoded bitmap never becomes a view, so a view's base is never one.
  if (!dst.decoded_from_source && (src_view || src.decoded_from_source)) {
    std::shared_ptr<Bitmap> base = src_view ? (*src_view)->base : src_owner;
    std::shared_ptr<ToneView> v;
    // A view nothing else holds is retoned where it is.
    if (dst.view && dst.view.use_count() == 1 && dst.view->base == base)
      v = dst.view;
    else
      pixel_alloc(256 * 4, [&] {
        v = std::make_shared<ToneView>();
        v->base = base;
        v->pal.resize(256 * 4);
      });
    std::memcpy(v->pal.data(), src.pal(), 256 * 4);
    tone_palette(v->pal.data(), tr, tg, tb, gray);
    dst.counter() -= dst.bytes();
    std::vector<uint8_t>().swap(dst.buffer);
    std::vector<uint8_t>().swap(dst.palette);
    dst.rom_px = nullptr;
    dst.release_rom();
    dst.rom_pal = v->pal.data();
    dst.view = std::move(v);
    dst.format = kPixelI8;
    dst.lazy = false;
    dst.counter() += dst.bytes();
    return true;
  }
  const size_t n = static_cast<size_t>(src.width) * src.height;
  std::vector<uint8_t> indices, pal;
  // Two blocks, so each is asked of the heap on its own (see pixel_fits).
  pixel_alloc(n, [&] { indices.assign(src.px(), src.px() + n); });
  pixel_alloc(256 * 4, [&] { pal.assign(src.pal(), src.pal() + 256 * 4); });
  tone_palette(pal.data(), tr, tg, tb, gray);
  become_indexed(dst, std::move(indices), std::move(pal));
  return true;
}

mrb_value bmp_tone_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V src_v, tone_v;
  mrb_get_args(M, "oo", &src_v, &tone_v);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);
  const std::shared_ptr<Bitmap>& src_owner =
      *static_cast<std::shared_ptr<Bitmap>*>(
          mrb_data_get_ptr(M, src_v, &DataType<Bitmap>::data_type));
  Tone& t = DataType<Tone>::get(M, tone_v);

  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "tone_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }

  const int tr = (int)t.red;
  const int tg = (int)t.green;
  const int tb = (int)t.blue;
  const int gray = (int)t.gray;
  dst.dirty = true;
  if (tone_indexed(dst, src_owner, tr, tg, tb, gray))
    return self;
  settle_for_access(dst);
  for (int32_t y = 0; y < src.height; ++y) {
    for (int32_t x = 0; x < src.width; ++x) {
      int r, g, b, a;
      bmp_read(src, x, y, r, g, b, a);
      tone_color(r, g, b, tr, tg, tb, gray);
      bmp_put(dst, x, y, r, g, b, a);
    }
  }
  return self;
}

#if !defined(WIO_TERMINAL)  // only the Ren'Py engine reaches it
// Bitmap#_matrix_blt(src, m0..m15): copy `src` into this bitmap, same size,
// through a 4x4 colour matrix in row order (Ren'Py's matrixcolor). The
// matrix works on premultiplied colour, so its fourth column adds to a
// channel in proportion to the pixel's alpha.
mrb_value bmp_matrix_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V src_v;
  mrb_float m[16];
  mrb_get_args(M, "offffffffffffffff", &src_v, &m[0], &m[1], &m[2], &m[3],
               &m[4], &m[5], &m[6], &m[7], &m[8], &m[9], &m[10], &m[11], &m[12],
               &m[13], &m[14], &m[15]);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);
  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "_matrix_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }
  dst.dirty = true;
  settle_for_access(dst);
  for (int32_t y = 0; y < src.height; ++y) {
    for (int32_t x = 0; x < src.width; ++x) {
      int r, g, b, a;
      bmp_read(src, x, y, r, g, b, a);
      const double fa = a / 255.0;
      const double in[4] = {r * fa, g * fa, b * fa, static_cast<double>(a)};
      double out[4];
      for (int i = 0; i < 4; ++i)
        out[i] = m[i * 4] * in[0] + m[i * 4 + 1] * in[1] +
                 m[i * 4 + 2] * in[2] + m[i * 4 + 3] * in[3];
      const int oa = clamp_channel(static_cast<int>(out[3] + 0.5));
      // Back to straight colour; a pixel left with no alpha keeps none.
      const double k = out[3] > 0.0 ? 255.0 / out[3] : 0.0;
      bmp_put(dst, x, y, clamp_channel(static_cast<int>(out[0] * k + 0.5)),
              clamp_channel(static_cast<int>(out[1] * k + 0.5)),
              clamp_channel(static_cast<int>(out[2] * k + 0.5)), oa);
    }
  }
  return self;
}

// One box-blur pass over `n` premultiplied pixels `stride` apart.
static void box_pass(const float* in, float* out, int n, int stride, int r) {
  for (int c = 0; c < 4; ++c) {
    float sum = 0;
    for (int i = -r; i <= r; ++i)
      sum += in[(i < 0 ? 0 : (i >= n ? n - 1 : i)) * stride + c];
    for (int i = 0; i < n; ++i) {
      out[i * stride + c] = sum / (2 * r + 1);
      const int add = i + r + 1, drop = i - r;
      sum += in[(add >= n ? n - 1 : add) * stride + c] -
             in[(drop < 0 ? 0 : drop) * stride + c];
    }
  }
}

// Bitmap#_blur_blt(src, radius): copy `src` into this bitmap, same size,
// blurred (Ren'Py's blur). Three box passes each way stand in for a
// Gaussian; colour is premultiplied so clear pixels do not darken edges.
mrb_value bmp_blur_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V src_v;
  mrb_float radius;
  mrb_get_args(M, "of", &src_v, &radius);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);
  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "_blur_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }
  const int w = src.width, h = src.height;
  int r = static_cast<int>(radius / 2 + 0.5);
  if (r > 64)
    r = 64;
  std::vector<float> a(static_cast<size_t>(w) * h * 4), b(a.size());
  for (int32_t y = 0; y < h; ++y) {
    for (int32_t x = 0; x < w; ++x) {
      int pr, pg, pb, pa;
      bmp_read(src, x, y, pr, pg, pb, pa);
      float* p = &a[(static_cast<size_t>(y) * w + x) * 4];
      p[0] = pr * pa / 255.0f;
      p[1] = pg * pa / 255.0f;
      p[2] = pb * pa / 255.0f;
      p[3] = static_cast<float>(pa);
    }
  }
  if (r > 0) {
    for (int pass = 0; pass < 3; ++pass) {
      for (int32_t y = 0; y < h; ++y)
        box_pass(&a[static_cast<size_t>(y) * w * 4],
                 &b[static_cast<size_t>(y) * w * 4], w, 4, r);
      for (int32_t x = 0; x < w; ++x)
        box_pass(&b[static_cast<size_t>(x) * 4], &a[static_cast<size_t>(x) * 4],
                 h, w * 4, r);
    }
  }
  dst.dirty = true;
  settle_for_access(dst);
  for (int32_t y = 0; y < h; ++y) {
    for (int32_t x = 0; x < w; ++x) {
      const float* p = &a[(static_cast<size_t>(y) * w + x) * 4];
      const float k = p[3] > 0 ? 255.0f / p[3] : 0;
      bmp_put(dst, x, y, clamp_channel(static_cast<int>(p[0] * k + 0.5f)),
              clamp_channel(static_cast<int>(p[1] * k + 0.5f)),
              clamp_channel(static_cast<int>(p[2] * k + 0.5f)),
              clamp_channel(static_cast<int>(p[3] + 0.5f)));
    }
  }
  return self;
}

static RgssShaderBackend g_shader = {};

extern "C" void rgss_shader_install_backend(const RgssShaderBackend* backend) {
  g_shader = backend ? *backend : RgssShaderBackend{};
}

// A bitmap's pixels as premultiplied RGBA, top row first.
std::vector<uint8_t> premultiplied(Bitmap& b) {
  std::vector<uint8_t> out(static_cast<size_t>(b.width) * b.height * 4);
  uint8_t* p = out.data();
  for (int32_t y = 0; y < b.height; ++y) {
    for (int32_t x = 0; x < b.width; ++x, p += 4) {
      int r, g, bl, a;
      bmp_read(b, x, y, r, g, bl, a);
      p[0] = static_cast<uint8_t>((r * a + 127) / 255);
      p[1] = static_cast<uint8_t>((g * a + 127) / 255);
      p[2] = static_cast<uint8_t>((bl * a + 127) / 255);
      p[3] = static_cast<uint8_t>(a);
    }
  }
  return out;
}

// Two 32-bit pixels mixed, w out of 256 of the second.
inline uint32_t mix_px(uint32_t a, uint32_t b, uint32_t w) {
  constexpr uint64_t kEven = 0x00ff00ff00ff00ffULL;
  const uint64_t wa = (a | static_cast<uint64_t>(a) << 24) & kEven;
  const uint64_t wb = (b | static_cast<uint64_t>(b) << 24) & kEven;
  const uint64_t r = ((wa * (256 - w) + wb * w) >> 8) & kEven;
  return static_cast<uint32_t>(r | r >> 24);
}

// Bitmap#_warp_blt(src, x, y, w, h, m0..m8, near, far): this bitmap redrawn as
// the w x h part of `src` at (x, y) seen in perspective. m is the 3x3 map, row
// by row, from a pixel here to one of the part, whose third row gives one over
// the distance; what is not between near and far is left out. A part drawn
// smaller is averaged over up to 4x4 samples a pixel.
mrb_value bmp_warp_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V src_v;
  mrb_int sx, sy, sw, sh;
  mrb_float m[9], nearest, farthest;
  mrb_get_args(M, "oiiiifffffffffff", &src_v, &sx, &sy, &sw, &sh, &m[0], &m[1],
               &m[2], &m[3], &m[4], &m[5], &m[6], &m[7], &m[8], &nearest,
               &farthest);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);
  ensure_pixels(src);
  const int x0 = std::max<int>(sx, 0), y0 = std::max<int>(sy, 0);
  const int x1 = static_cast<int>(std::min<mrb_int>(sx + sw, src.width));
  const int y1 = static_cast<int>(std::min<mrb_int>(sy + sh, src.height));
  // Premultiplied pixels as words, in a 32-bit buffer's own order: blue low.
  std::vector<uint32_t> px(static_cast<size_t>(src.width) * src.height);
  const bool words = !src.indexed() && pixel_size(src.format) == 4;
  for (int y = y0; y < y1; ++y) {
    const size_t row = static_cast<size_t>(y) * src.width;
    for (int x = x0; x < x1; ++x) {
      uint32_t p;
      if (words) {
        std::memcpy(&p, src.buffer.data() + (row + x) * 4, 4);
      } else {
        int r, g, b, al;
        bmp_read(src, x, y, r, g, b, al);
        p = static_cast<uint32_t>(b) | static_cast<uint32_t>(g) << 8 |
            static_cast<uint32_t>(r) << 16 | static_cast<uint32_t>(al) << 24;
      }
      const uint32_t al = p >> 24;
      if (al != 255) {
        p = ((p & 255) * al + 127) / 255 |
            ((p >> 8 & 255) * al + 127) / 255 << 8 |
            ((p >> 16 & 255) * al + 127) / 255 << 16 | al << 24;
      }
      px[row + x] = p;
    }
  }
  settle_for_access(dst);
  promote_to_direct(dst, /* keep = */ false);
  ensure_pixels(dst);
  std::fill(dst.buffer.begin(), dst.buffer.end(), 0);
  dst.dirty = true;

  float a[9];
  std::copy(m, m + 9, a);
  const float ox = static_cast<float>(sx), oy = static_cast<float>(sy);
  const float lo = static_cast<float>(1 / farthest);
  const float hi = static_cast<float>(1 / nearest);
  const auto tap = [&](int x, int y) -> uint32_t {
    return x < x0 || y < y0 || x >= x1 || y >= y1
               ? 0
               : px[static_cast<size_t>(y) * src.width + x];
  };
  // The bilinear sample at (u, v) in src's pixels, clear past the edge.
  const auto sample = [&](float u, float v) -> uint32_t {
    u += 0.5f;
    v += 0.5f;
    if (!(u > x0 && v > y0 && u < x1 + 1 && v < y1 + 1))
      return 0;
    const int fx = static_cast<int>(u * 256), iu = (fx >> 8) - 1;
    const int fy = static_cast<int>(v * 256), iv = (fy >> 8) - 1;
    const uint32_t wx = fx & 255, wy = fy & 255;
    if (iu >= x0 && iv >= y0 && iu + 1 < x1 && iv + 1 < y1) {
      const uint32_t* p = &px[static_cast<size_t>(iv) * src.width + iu];
      const uint32_t* q = p + src.width;
      return mix_px(mix_px(p[0], p[1], wx), mix_px(q[0], q[1], wx), wy);
    }
    return mix_px(mix_px(tap(iu, iv), tap(iu + 1, iv), wx),
                  mix_px(tap(iu, iv + 1), tap(iu + 1, iv + 1), wx), wy);
  };
  const auto many = [&](int x, int y, int n) -> uint32_t {
    uint32_t sum[4] = {};
    for (int j = 0; j < n * n; ++j) {
      const float qx = x + (j % n + 0.5f) / n, qy = y + (j / n + 0.5f) / n;
      const float d = a[6] * qx + a[7] * qy + a[8];
      if (!(d >= lo && d <= hi))
        continue;
      const uint32_t p = sample(ox + (a[0] * qx + a[1] * qy + a[2]) / d,
                                oy + (a[3] * qx + a[4] * qy + a[5]) / d);
      for (int i = 0; i < 4; ++i)
        sum[i] += p >> (i * 8) & 255;
    }
    uint32_t out = 0;
    for (int i = 0; i < 4; ++i)
      out |= (sum[i] + n * n / 2) / (n * n) << (i * 8);
    return out;
  };
  const bool direct = pixel_size(dst.format) == 4;
  for (int32_t y = 0; y < dst.height; ++y) {
    const float dy = y + 0.5f;
    const float ru = a[1] * dy + a[2], rv = a[4] * dy + a[5];
    const float rc = a[7] * dy + a[8];
    // In runs, so that the compiler does the divisions several at a time.
    constexpr int kRun = 16;
    for (int32_t x = 0; x < dst.width; x += kRun) {
      float us[kRun], vs[kRun], cs[kRun], steps[kRun];
      for (int i = 0; i < kRun; ++i) {
        const float dx = x + i + 0.5f;
        const float c = a[6] * dx + rc, k = 1 / c;
        const float u = (a[0] * dx + ru) * k, v = (a[3] * dx + rv) * k;
        us[i] = u;
        vs[i] = v;
        cs[i] = c;
        // How far apart in src the neighbouring pixels are.
        const float e0 = std::fabs(a[0] - u * a[6]);
        const float e1 = std::fabs(a[1] - u * a[7]);
        const float e2 = std::fabs(a[3] - v * a[6]);
        const float e3 = std::fabs(a[4] - v * a[7]);
        const float f0 = e0 > e1 ? e0 : e1, f1 = e2 > e3 ? e2 : e3;
        steps[i] = (f0 > f1 ? f0 : f1) * k;
      }
      const int run = std::min<int>(kRun, dst.width - x);
      for (int i = 0; i < run; ++i) {
        uint32_t p = 0;
        if (cs[i] > 0 && steps[i] >= 1.5f)
          p = many(x + i, y,
                   steps[i] < 4 ? static_cast<int>(steps[i] + 0.5f) : 4);
        else if (cs[i] >= lo && cs[i] <= hi)
          p = sample(ox + us[i], oy + vs[i]);
        const int al = p >> 24;
        if (al == 0)
          continue;
        int b = p & 255, g = p >> 8 & 255, r = p >> 16 & 255;
        if (al != 255) {
          r = std::min(255, (r * 255 + al / 2) / al);
          g = std::min(255, (g * 255 + al / 2) / al);
          b = std::min(255, (b * 255 + al / 2) / al);
        }
        if (direct) {
          uint8_t* q =
              &dst.buffer[(static_cast<size_t>(y) * dst.width + x + i) * 4];
          q[0] = static_cast<uint8_t>(b);
          q[1] = static_cast<uint8_t>(g);
          q[2] = static_cast<uint8_t>(r);
          q[3] = static_cast<uint8_t>(al);
        } else {
          bmp_put(dst, x + i, y, r, g, b, al);
        }
      }
    }
  }
  return self;
}

// One RgssShaderPass and what it points at.
struct ShaderInput {
  std::string vertex, fragment;
  std::vector<std::string> samplers, names;
  std::vector<std::vector<float>> values;
  std::vector<RgssShaderTexture> textures;
  std::vector<RgssShaderUniform> uniforms;
  std::vector<float> points;
  RgssShaderPass pass = {};

  static constexpr int kRepeat = 0x2901, kClamp = 0x812F, kMirror = 0x8370;

  ShaderInput(const std::string& v, const std::string& f)
      : vertex(v), fragment(f) {
    pass.mesh_x = pass.mesh_y = 2;
    std::fill_n(pass.color_mask, 4, 1);
  }

  void add_texture(const std::string& name,
                   const Bitmap& b,
                   const std::vector<uint8_t>& pixels,
                   int wrap) {
    samplers.push_back(name);
    textures.push_back({nullptr, static_cast<int>(b.width),
                        static_cast<int>(b.height), pixels.data(), wrap, wrap,
                        0});
  }

  // After the textures: `text` is one "name v v ..." line each, with "mesh",
  // "gl_color_mask", "gl_texture_wrap[_sampler]" and
  // "gl_texture_scaling[_sampler]" among the names.
  void read(const std::string& text) {
    std::istringstream lines(text);
    for (std::string line; std::getline(lines, line);) {
      std::istringstream words(line);
      std::string name;
      if (!(words >> name))
        continue;
      std::vector<float> v;
      for (float f; words >> f;)
        v.push_back(f);
      // Calls set(texture) on the one the name ends in, or on all.
      const auto each_texture = [&](const std::string& prop, auto set) {
        for (size_t i = 0; i < textures.size(); ++i) {
          if (name == prop || name == prop + "_" + samplers[i])
            set(textures[i]);
        }
      };
      if (name == "mesh" && v.size() == 2) {
        pass.mesh_x = static_cast<int>(std::clamp(v[0], 2.0f, 256.0f));
        pass.mesh_y = static_cast<int>(std::clamp(v[1], 2.0f, 256.0f));
      } else if (name == "gl_color_mask" && v.size() == 4) {
        for (int i = 0; i < 4; ++i)
          pass.color_mask[i] = v[i] != 0;
      } else if (name.rfind("gl_texture_wrap", 0) == 0 && v.size() == 2) {
        const auto wrap = [&](float f) {
          const int n = static_cast<int>(f);
          return n == kRepeat || n == kMirror ? n : kClamp;
        };
        each_texture("gl_texture_wrap", [&](RgssShaderTexture& t) {
          t.wrap_s = wrap(v[0]);
          t.wrap_t = wrap(v[1]);
        });
      } else if (name.rfind("gl_texture_scaling", 0) == 0 && v.size() == 1) {
        each_texture("gl_texture_scaling",
                     [&](RgssShaderTexture& t) { t.nearest = v[0] == 0; });
      } else {
        names.push_back(name);
        values.push_back(std::move(v));
      }
    }
  }

  // The pass, once nothing above changes or moves any more.
  const RgssShaderPass& ready() {
    for (size_t i = 0; i < textures.size(); ++i)
      textures[i].name = samplers[i].c_str();
    uniforms.clear();
    for (size_t i = 0; i < names.size(); ++i)
      uniforms.push_back({names[i].c_str(), static_cast<int>(values[i].size()),
                          values[i].data()});
    pass.vertex = vertex.c_str();
    pass.fragment = fragment.c_str();
    pass.textures = textures.data();
    pass.texture_count = static_cast<int>(textures.size());
    pass.uniforms = uniforms.data();
    pass.uniform_count = static_cast<int>(uniforms.size());
    return pass;
  }
};

// Bitmap#_shader_blt(src, vertex, fragment, uniforms, textures): draw `src`
// into this bitmap, same size, through a GLSL program (include/
// rgss_shader.hxx). `uniforms` is ShaderInput::read's text; `textures` is
// [sampler name, bitmap, ...] besides src, which is tex0. False -- and nothing
// drawn -- when the build has no GL or the program does not build.
mrb_value bmp_shader_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V src_v, textures_v;
  const char *vs, *fs, *us;
  mrb_int vs_len, fs_len, us_len;
  mrb_get_args(M, "osssA", &src_v, &vs, &vs_len, &fs, &fs_len, &us, &us_len,
               &textures_v);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);
  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "_shader_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }
  if (g_shader.run == nullptr)
    return mrb_false_value();

  ShaderInput input(std::string(vs, vs_len), std::string(fs, fs_len));
  std::list<std::vector<uint8_t>> pixels;
  pixels.push_back(premultiplied(src));
  input.add_texture("tex0", src, pixels.back(), ShaderInput::kClamp);
  for (mrb_int i = 0; i + 1 < RARRAY_LEN(textures_v); i += 2) {
    Bitmap& b = DataType<Bitmap>::get(M, mrb_ary_ref(M, textures_v, i + 1));
    const V name = mrb_obj_as_string(M, mrb_ary_ref(M, textures_v, i));
    pixels.push_back(premultiplied(b));
    input.add_texture(std::string(RSTRING_PTR(name), RSTRING_LEN(name)), b,
                      pixels.back(), ShaderInput::kClamp);
  }
  input.read(std::string(us, us_len));
  const int32_t w = src.width, h = src.height;
  std::vector<uint8_t> out(static_cast<size_t>(w) * h * 4);
  if (!g_shader.run(&input.ready(), 1, w, h, out.data()))
    return mrb_false_value();
  dst.dirty = true;
  settle_for_access(dst);
  for (int32_t y = 0; y < h; ++y) {
    for (int32_t x = 0; x < w; ++x) {
      const uint8_t* p = &out[(static_cast<size_t>(h - 1 - y) * w + x) * 4];
      // Back to straight colour; a pixel left with no alpha keeps none.
      const int a = p[3];
      const auto straight = [a](int c) {
        return a > 0 ? clamp_channel((c * 255 + a / 2) / a) : 0;
      };
      bmp_put(dst, x, y, straight(p[0]), straight(p[1]), straight(p[2]), a);
    }
  }
  return mrb_true_value();
}

// One vertex attribute or index list of a mesh, read where glTF has it: in a
// String of little-endian numbers.
struct MeshArray {
  const uint8_t* p = nullptr;
  size_t stride = 0;
  int type = 0;  // glTF's componentType, GL's own numbers
  int parts = 0;

  float at(size_t i, int k) const {
    const uint8_t* q = p + i * stride;
    switch (type) {
      case 5121:
        return q[k] / 255.0f;
      case 5123:
        return static_cast<float>(q[k * 2] | q[k * 2 + 1] << 8) / 65535.0f;
      default: {
        float f;
        std::memcpy(&f, q + k * 4, 4);
        return f;
      }
    }
  }
  uint32_t index(size_t i) const {
    const uint8_t* q = p + i * stride;
    uint32_t v = q[0];
    if (type != 5121)
      v |= static_cast<uint32_t>(q[1]) << 8;
    if (type == 5125)
      v |= static_cast<uint32_t>(q[2]) << 16 | static_cast<uint32_t>(q[3])
                                                   << 24;
    return v;
  }
};

// `v` is nil or [bytes, offset, stride (0: packed), type, parts, count]; sets
// the count, and false when the numbers do not all lie in the bytes.
bool mesh_array(mrb_state* M, V v, MeshArray& out, size_t& count) {
  if (!mrb_array_p(v) || ary_size(v) != 6)
    return false;
  const V bytes = mrb_ary_ref(M, v, 0);
  if (!mrb_string_p(bytes))
    return false;
  const mrb_int offset = mrb_as_int(M, mrb_ary_ref(M, v, 1));
  const mrb_int stride = mrb_as_int(M, mrb_ary_ref(M, v, 2));
  const mrb_int type = mrb_as_int(M, mrb_ary_ref(M, v, 3));
  const mrb_int parts = mrb_as_int(M, mrb_ary_ref(M, v, 4));
  const mrb_int n = mrb_as_int(M, mrb_ary_ref(M, v, 5));
  const int size = type == 5121                   ? 1
                   : type == 5123                 ? 2
                   : type == 5125 || type == 5126 ? 4
                                                  : 0;
  if (size == 0 || parts < 1 || parts > 4 || offset < 0 || stride < 0 || n < 1)
    return false;
  const uint64_t step =
      stride > 0 ? static_cast<uint64_t>(stride) : size * parts;
  const uint64_t end = static_cast<uint64_t>(offset) +
                       step * (static_cast<uint64_t>(n) - 1) +
                       static_cast<uint64_t>(size * parts);
  if (step > 65536 || n > 0x3fffffff ||
      end > static_cast<uint64_t>(RSTRING_LEN(bytes)))
    return false;
  out.p = reinterpret_cast<const uint8_t*>(RSTRING_PTR(bytes)) + offset;
  out.stride = static_cast<size_t>(step);
  out.type = static_cast<int>(type);
  out.parts = static_cast<int>(parts);
  count = static_cast<size_t>(n);
  return true;
}

// A texture as premultiplied RGBA and its halves down to one pixel.
struct MeshTexture {
  struct Level {
    int w, h;
    std::vector<uint8_t> px;
  };
  std::vector<Level> levels;

  explicit MeshTexture(Bitmap& b) {
    levels.push_back({b.width, b.height, premultiplied(b)});
    while (levels.back().w > 1 || levels.back().h > 1) {
      const Level& a = levels.back();
      Level c = {std::max(a.w / 2, 1), std::max(a.h / 2, 1), {}};
      c.px.resize(static_cast<size_t>(c.w) * c.h * 4);
      for (int y = 0; y < c.h; ++y) {
        const int y0 = std::min(y * 2, a.h - 1), y1 = std::min(y0 + 1, a.h - 1);
        for (int x = 0; x < c.w; ++x) {
          const int x0 = std::min(x * 2, a.w - 1);
          const int x1 = std::min(x0 + 1, a.w - 1);
          for (int k = 0; k < 4; ++k) {
            const auto at = [&](int i, int j) {
              return a.px[(static_cast<size_t>(j) * a.w + i) * 4 + k];
            };
            c.px[(static_cast<size_t>(y) * c.w + x) * 4 + k] =
                static_cast<uint8_t>(
                    (at(x0, y0) + at(x1, y0) + at(x0, y1) + at(x1, y1) + 2) /
                    4);
          }
        }
      }
      levels.push_back(std::move(c));
    }
  }

  static int wrapped(int i, int n, bool repeat) {
    if (!repeat)
      return std::clamp(i, 0, n - 1);
    i %= n;
    return i < 0 ? i + n : i;
  }

  // Bilinear at (u, v), 0 to 1 across, `step` texels of the full size to a
  // pixel; 0 to 255 a channel.
  void sample(float u, float v, float step, bool repeat, float* out) const {
    size_t n = 0;
    while (step > 1.42f && n + 1 < levels.size()) {
      step /= 2;
      ++n;
    }
    const Level& l = levels[n];
    if (repeat) {
      u -= std::floor(u);
      v -= std::floor(v);
    }
    u = std::clamp(u, 0.0f, 1.0f) * l.w - 0.5f;
    v = std::clamp(v, 0.0f, 1.0f) * l.h - 0.5f;
    const int iu = static_cast<int>(std::floor(u));
    const int iv = static_cast<int>(std::floor(v));
    const float fu = u - iu, fv = v - iv;
    const uint8_t* p[4];
    for (int i = 0; i < 4; ++i)
      p[i] =
          &l.px[(static_cast<size_t>(wrapped(iv + i / 2, l.h, repeat)) * l.w +
                 wrapped(iu + i % 2, l.w, repeat)) *
                4];
    for (int k = 0; k < 4; ++k)
      out[k] = (p[0][k] * (1 - fu) + p[1][k] * fu) * (1 - fv) +
               (p[2][k] * (1 - fu) + p[3][k] * fu) * fv;
  }
};

// Premultiplied RGBA of dst's size, top row first, drawn over it.
void lay_over(Bitmap& dst, const std::vector<uint8_t>& px) {
  dst.dirty = true;
  for (int y = 0; y < dst.height; ++y) {
    for (int x = 0; x < dst.width; ++x) {
      const uint8_t* p = &px[(static_cast<size_t>(y) * dst.width + x) * 4];
      if (p[3] == 0)
        continue;
      int c[4];
      bmp_read(dst, x, y, c[0], c[1], c[2], c[3]);
      const float under = c[3] * (255 - p[3]) / 255.0f, a = p[3] + under;
      for (int k = 0; k < 3; ++k)
        c[k] = std::clamp(
            static_cast<int>((p[k] * 255.0f + c[k] * under) / a + 0.5f), 0,
            255);
      bmp_put(dst, x, y, c[0], c[1], c[2],
              std::min(255, static_cast<int>(a + 0.5f)));
    }
  }
}

// The points of face f of a list (0), a strip (1) or a fan (2).
void mesh_face(int form, size_t f, size_t* at) {
  for (size_t i = 0; i < 3; ++i)
    at[i] = form == 0 ? f * 3 + i : f + i;
  if (form == 1 && f % 2 == 1)
    std::swap(at[1], at[2]);
  if (form == 2)
    at[0] = 0;
}

size_t mesh_faces(int form, size_t count) {
  return form == 0 ? count / 3 : (count < 3 ? 0 : count - 2);
}

// Bitmap#_mesh_blt(meshes, near, far): triangles drawn over this bitmap, with
// one depth buffer for the call. A mesh is [texture or nil, [r, g, b, a] to
// multiply it by (straight, 0 to 1), a 3x3 matrix for its normals or nil for
// no light, whether the texture repeats, the winding shown (1: clockwise on
// the screen, -1: the other, 0: both), a 4x4 matrix row by row, triangles 0 /
// strip 1 / fan 2, positions, texture coordinates, normals, indices], the last
// four as mesh_array reads them. The matrix gives [x * w, y * w, z, w] with x
// and y in pixels, z greater when nearer and w the distance, of which only
// near to far is drawn. The light comes from the viewer. Like Ren'Py's, a
// clear pixel hides what is drawn behind it later. False if a mesh does not
// hold what it claims to; the others are drawn. With a true fourth argument
// the bitmap keeps the depths for _depth_cut.
mrb_value bmp_mesh_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V meshes;
  mrb_float nearest, farthest;
  mrb_bool keep = false;
  mrb_get_args(M, "Aff|b", &meshes, &nearest, &farthest, &keep);
  settle_for_access(dst);
  const int width = dst.width, height = dst.height;
  const float lo = static_cast<float>(nearest);
  const float hi = static_cast<float>(farthest);
  const size_t area = static_cast<size_t>(width) * height;
  std::vector<float> depth(area, -std::numeric_limits<float>::infinity());
  // Premultiplied; dst is composed with it at the end.
  std::vector<uint8_t> out(area * 4);
  std::vector<std::pair<Bitmap*, std::unique_ptr<MeshTexture>>> textures;
  // x, y, z over w, one over w, then u, v and the light, each over w.
  struct Vertex {
    float x, y, z, w, u, v, l;
  };
  bool whole = true;
  for (mrb_int n = 0; n < ary_size(meshes); ++n) {
    const V mesh = mrb_ary_ref(M, meshes, n);
    if (!mrb_array_p(mesh) || ary_size(mesh) != 11) {
      whole = false;
      continue;
    }
    const auto numbers = [&](int at, float* to, int count) {
      const V v = mrb_ary_ref(M, mesh, at);
      if (!mrb_array_p(v) || ary_size(v) != count)
        return false;
      for (int i = 0; i < count; ++i)
        to[i] = static_cast<float>(mrb_as_float(M, mrb_ary_ref(M, v, i)));
      return true;
    };
    float color[4], turn[9], m[16];
    MeshArray pos, uv, normal, index;
    size_t points = 0, uvs = 0, normals = 0, count = 0;
    const V light_v = mrb_ary_ref(M, mesh, 2);
    const bool lit = !mrb_nil_p(light_v) && numbers(2, turn, 9);
    const bool has_uv = mesh_array(M, mrb_ary_ref(M, mesh, 8), uv, uvs);
    const bool has_normal =
        lit && mesh_array(M, mrb_ary_ref(M, mesh, 9), normal, normals);
    const V index_v = mrb_ary_ref(M, mesh, 10);
    const bool indexed = !mrb_nil_p(index_v);
    if (!numbers(1, color, 4) || !numbers(5, m, 16) ||
        !mesh_array(M, mrb_ary_ref(M, mesh, 7), pos, points) ||
        pos.type != 5126 || pos.parts != 3 ||
        (has_uv && (uv.parts != 2 || uvs < points || uv.type == 5125)) ||
        (has_normal &&
         (normal.parts != 3 || normals < points || normal.type != 5126)) ||
        (indexed && (!mesh_array(M, index_v, index, count) ||
                     index.parts != 1 || index.type == 5126))) {
      whole = false;
      continue;
    }
    if (!indexed)
      count = points;
    const bool repeat = mrb_test(mrb_ary_ref(M, mesh, 3));
    const int front = static_cast<int>(mrb_as_int(M, mrb_ary_ref(M, mesh, 4)));
    const int form = static_cast<int>(mrb_as_int(M, mrb_ary_ref(M, mesh, 6)));
    const MeshTexture* texture = nullptr;
    const V tex_v = mrb_ary_ref(M, mesh, 0);
    if (!mrb_nil_p(tex_v)) {
      Bitmap& b = DataType<Bitmap>::get(M, tex_v);
      for (const auto& t : textures)
        if (t.first == &b)
          texture = t.second.get();
      if (texture == nullptr && b.width > 0 && b.height > 0) {
        settle_for_access(b);
        textures.emplace_back(&b, std::make_unique<MeshTexture>(b));
        texture = textures.back().second.get();
      }
    }
    const float tw = texture ? static_cast<float>(texture->levels[0].w) : 1;
    const float th = texture ? static_cast<float>(texture->levels[0].h) : 1;
    for (int k = 0; k < 3; ++k)
      color[k] *= color[3];

    // Before the division: x * w, y * w, z, w, u, v, light.
    std::vector<Vertex> seen(points);
    for (size_t i = 0; i < points; ++i) {
      const float p[3] = {pos.at(i, 0), pos.at(i, 1), pos.at(i, 2)};
      float r[4];
      for (int k = 0; k < 4; ++k)
        r[k] = m[k * 4] * p[0] + m[k * 4 + 1] * p[1] + m[k * 4 + 2] * p[2] +
               m[k * 4 + 3];
      float l = 1;
      if (has_normal) {
        const float a[3] = {normal.at(i, 0), normal.at(i, 1), normal.at(i, 2)};
        float q[3];
        for (int k = 0; k < 3; ++k)
          q[k] = turn[k * 3] * a[0] + turn[k * 3 + 1] * a[1] +
                 turn[k * 3 + 2] * a[2];
        const float size = std::sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2]);
        l = size > 0 ? 0.3f + 0.7f * std::fabs(q[2] / size) : 1;
      }
      seen[i] = {r[0],
                 r[1],
                 r[2],
                 r[3],
                 has_uv ? uv.at(i, 0) : 0,
                 has_uv ? uv.at(i, 1) : 0,
                 l};
    }

    const auto draw = [&](Vertex a, Vertex b, Vertex c) {
      for (Vertex* p : {&a, &b, &c}) {
        const float k = 1 / p->w;
        *p = {p->x * k, p->y * k, p->z * k, k, p->u * k, p->v * k, p->l * k};
      }
      const float x1 = b.x - a.x, y1 = b.y - a.y;
      const float x2 = c.x - a.x, y2 = c.y - a.y;
      const float size = x1 * y2 - x2 * y1;
      if (!(std::fabs(size) > 1e-9f) || !std::isfinite(size) ||
          (front != 0 && (size > 0) != (front > 0)))
        return;
      // Every value is linear on the screen: its slopes from a.
      struct Slope {
        float at, dx, dy;
      };
      const auto slope = [&](float Vertex::* f) -> Slope {
        const float d1 = b.*f - a.*f, d2 = c.*f - a.*f;
        return {a.*f, (d1 * y2 - d2 * y1) / size, (d2 * x1 - d1 * x2) / size};
      };
      const Slope sz = slope(&Vertex::z), sw = slope(&Vertex::w);
      const Slope su = slope(&Vertex::u), sv = slope(&Vertex::v);
      const Slope sl = slope(&Vertex::l);
      const Vertex* v[3] = {&a, &b, &c};
      std::sort(v, v + 3,
                [](const Vertex* p, const Vertex* q) { return p->y < q->y; });
      const auto first = [](float f, int end) {
        return static_cast<int>(
            std::ceil(std::clamp(f - 0.5f, 0.0f, static_cast<float>(end))));
      };
      const int bottom = first(v[2]->y, height);
      for (int y = first(v[0]->y, height); y < bottom; ++y) {
        const float cy = y + 0.5f;
        // A side's x comes from its upper end whichever triangle has it, so
        // that neighbours neither overlap nor leave a gap.
        const auto side = [&](const Vertex* p, const Vertex* q) {
          return q->y > p->y
                     ? p->x + (q->x - p->x) * (cy - p->y) / (q->y - p->y)
                     : p->x;
        };
        float xa = side(v[0], v[2]);
        float xb = cy < v[1]->y ? side(v[0], v[1]) : side(v[1], v[2]);
        if (xa > xb)
          std::swap(xa, xb);
        const int right = first(xb, width);
        for (int x = first(xa, width); x < right; ++x) {
          const float dx = x + 0.5f - a.x, dy = cy - a.y;
          const auto value = [&](const Slope& s) {
            return s.at + s.dx * dx + s.dy * dy;
          };
          const size_t i = static_cast<size_t>(y) * width + x;
          const float z = value(sz), k = value(sw);
          if (z < depth[i] || k * hi < 1)
            continue;
          depth[i] = z;
          const float w = 1 / k;
          float px[4] = {255, 255, 255, 255};
          if (texture) {
            const float u = value(su) * w, t = value(sv) * w;
            const float ux = (su.dx - u * sw.dx) * w * tw;
            const float uy = (su.dy - u * sw.dy) * w * tw;
            const float tx = (sv.dx - t * sw.dx) * w * th;
            const float ty = (sv.dy - t * sw.dy) * w * th;
            const float step = std::max(std::max(std::fabs(ux), std::fabs(uy)),
                                        std::max(std::fabs(tx), std::fabs(ty)));
            if (std::isfinite(u) && std::isfinite(t))
              texture->sample(u, t, step, repeat, px);
          }
          const float l = lit ? std::min(value(sl) * w, 1.0f) : 1;
          uint8_t* q = &out[i * 4];
          const float under = 1 - px[3] * color[3] / 255;
          for (int j = 0; j < 4; ++j) {
            const float top = px[j] * color[j] * (j < 3 ? l : 1);
            q[j] = static_cast<uint8_t>(
                std::clamp(top + q[j] * under + 0.5f, 0.0f, 255.0f));
          }
        }
      }
    };

    const size_t faces = mesh_faces(form, count);
    for (size_t f = 0; f < faces; ++f) {
      size_t at[3];
      mesh_face(form, f, at);
      Vertex t[4];
      int kept = 0;
      Vertex c[3];
      bool inside = true;
      for (int i = 0; i < 3; ++i) {
        const size_t p = indexed ? index.index(at[i]) : at[i];
        if (p >= points) {
          inside = whole = false;
          break;
        }
        c[i] = seen[p];
      }
      if (!inside)
        continue;
      // Cut where it comes nearer than near.
      for (int i = 0; i < 3; ++i) {
        const Vertex &p = c[i], &q = c[(i + 1) % 3];
        if (p.w >= lo)
          t[kept++] = p;
        if ((p.w >= lo) != (q.w >= lo)) {
          const float k = (lo - p.w) / (q.w - p.w);
          const auto mix = [k](float g, float h) { return g + (h - g) * k; };
          t[kept++] = {mix(p.x, q.x), mix(p.y, q.y), mix(p.z, q.z), lo,
                       mix(p.u, q.u), mix(p.v, q.v), mix(p.l, q.l)};
        }
      }
      if (kept >= 3)
        draw(t[0], t[1], t[2]);
      if (kept == 4)
        draw(t[0], t[2], t[3]);
    }
  }

  lay_over(dst, out);
  if (keep)
    dst.depth = std::make_unique<std::vector<float>>(std::move(depth));
  else
    dst.depth.reset();
  return mrb_bool_value(whole);
}

// The arrays of one of _shade_meshes' meshes as the triangles
// RgssShaderPass::points wants. False when a list or an index does not fit.
// What a model lacks is made up as Ren'Py's importer does: a point's normal
// and tangents are its last face's, then the mean over the points in one place
// (for tangents, those less than 45 degrees apart).
bool shaded_points(mrb_state* M,
                   V mesh,
                   bool tangents,
                   std::vector<float>& to) {
  const auto ref = [&](int i) { return mrb_ary_ref(M, mesh, i); };
  const int form = static_cast<int>(mrb_as_int(M, ref(5)));
  MeshArray pos, uv, normal, tangent, index;
  size_t points = 0, uvs = 0, normals = 0, turns = 0, count = 0;
  if (!mesh_array(M, ref(6), pos, points) || pos.type != 5126 || pos.parts != 3)
    return false;
  const bool has_uv = mesh_array(M, ref(7), uv, uvs);
  const bool has_normal = mesh_array(M, ref(8), normal, normals);
  const bool has_tangent = mesh_array(M, ref(9), tangent, turns);
  const bool indexed = !mrb_nil_p(ref(10));
  if ((has_uv && (uv.parts != 2 || uvs < points || uv.type == 5125)) ||
      (has_normal &&
       (normal.parts != 3 || normals < points || normal.type != 5126)) ||
      (has_tangent &&
       (tangent.parts != 4 || turns < points || tangent.type != 5126)) ||
      (indexed && (!mesh_array(M, ref(10), index, count) || index.parts != 1 ||
                   index.type == 5126)))
    return false;
  if (!indexed)
    count = points;
  using Vec = std::array<float, 3>;
  const auto cross = [](const Vec& a, const Vec& b) -> Vec {
    return {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0]};
  };
  const auto unit = [](Vec a) {
    const float n = std::sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
    for (float& c : a)
      c = n > 0 ? c / n : 0;
    return a;
  };
  // a without its part along n.
  const auto beside = [](Vec a, const Vec& n) {
    const float k = a[0] * n[0] + a[1] * n[1] + a[2] * n[2];
    for (int i = 0; i < 3; ++i)
      a[i] -= n[i] * k;
    return a;
  };
  const auto add = [](Vec& a, const Vec& b) {
    for (int i = 0; i < 3; ++i)
      a[i] += b[i];
  };

  const size_t faces = mesh_faces(form, count);
  std::vector<size_t> corners(faces * 3);
  for (size_t f = 0; f < faces; ++f) {
    size_t at[3];
    mesh_face(form, f, at);
    for (int i = 0; i < 3; ++i) {
      corners[f * 3 + i] = indexed ? index.index(at[i]) : at[i];
      if (corners[f * 3 + i] >= points)
        return false;
    }
  }
  std::vector<Vec> place(points), up(points), along(points), across(points);
  for (size_t i = 0; i < points; ++i) {
    place[i] = {pos.at(i, 0), pos.at(i, 1), pos.at(i, 2)};
    if (has_normal)
      up[i] = {normal.at(i, 0), normal.at(i, 1), normal.at(i, 2)};
  }
  const auto side = [&](size_t a, size_t b) -> Vec {
    return {place[b][0] - place[a][0], place[b][1] - place[a][1],
            place[b][2] - place[a][2]};
  };
  std::map<Vec, std::vector<size_t>> places;
  if (!has_normal || (tangents && !has_tangent))
    for (size_t i = 0; i < points; ++i)
      places[place[i]].push_back(i);
  if (!has_normal) {
    for (size_t f = 0; f < faces; ++f) {
      const size_t* c = &corners[f * 3];
      up[c[0]] = up[c[1]] = up[c[2]] =
          unit(cross(side(c[0], c[1]), side(c[0], c[2])));
    }
    for (const auto& [_, here] : places) {
      Vec sum = {};
      for (const size_t i : here)
        add(sum, up[i]);
      for (const size_t i : here)
        up[i] = unit(sum);
    }
  }
  if (tangents && has_tangent) {
    for (size_t i = 0; i < points; ++i) {
      along[i] = {tangent.at(i, 0), tangent.at(i, 1), tangent.at(i, 2)};
      across[i] = cross(up[i], along[i]);
      for (float& c : across[i])
        c *= tangent.at(i, 3);
    }
  } else if (tangents && has_uv) {
    for (size_t f = 0; f < faces; ++f) {
      const size_t* c = &corners[f * 3];
      const Vec v = side(c[0], c[1]), w = side(c[0], c[2]);
      float sx = uv.at(c[1], 0) - uv.at(c[0], 0);
      float sy = uv.at(c[1], 1) - uv.at(c[0], 1);
      float tx = uv.at(c[2], 0) - uv.at(c[0], 0);
      float ty = uv.at(c[2], 1) - uv.at(c[0], 1);
      const float turn = tx * sy - ty * sx < 0 ? -1.0f : 1.0f;
      if (sx * ty == sy * tx) {
        sx = ty = 0;
        sy = tx = 1;
      }
      Vec t, b;
      for (int i = 0; i < 3; ++i) {
        t[i] = (w[i] * sy - v[i] * ty) * turn;
        b[i] = (w[i] * sx - v[i] * tx) * turn;
      }
      for (int i = 0; i < 3; ++i) {
        const Vec& n = up[c[i]];
        along[c[i]] = unit(beside(t, n));
        across[c[i]] = unit(beside(beside(b, n), along[c[i]]));
      }
    }
    const auto alike = [](const Vec& a, const Vec& b) {
      return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] > 0.7071f;
    };
    const std::vector<Vec> t = along, b = across;
    for (const auto& [_, here] : places) {
      for (const size_t i : here) {
        Vec st = {}, sb = {};
        for (const size_t j : here) {
          if (alike(up[i], up[j]) && alike(t[i], t[j]) && alike(b[i], b[j])) {
            add(st, t[j]);
            add(sb, b[j]);
          }
        }
        along[i] = unit(st);
        across[i] = unit(sb);
      }
    }
  }
  to.reserve(corners.size() * 14);
  for (const size_t i : corners) {
    to.insert(to.end(), place[i].begin(), place[i].end());
    to.push_back(has_uv ? uv.at(i, 0) : 0);
    to.push_back(has_uv ? uv.at(i, 1) : 0);
    for (const Vec* v : {&up[i], &along[i], &across[i]})
      to.insert(to.end(), v->begin(), v->end());
  }
  return true;
}

// The fragment shader that writes how far its fragment is, in four bytes, in
// place of its colour: what it discards stays out. It is kept off 0, which is
// nothing drawn.
std::string depth_fragment(std::string text) {
  const std::string head = "void main() {";
  const size_t at = text.rfind(head);
  if (at == std::string::npos)
    return "";
  const bool modern = text.rfind("#version 300", 0) == 0;
  text.replace(at, head.size(), "void shaded_main() {");
  return text +
         "void main() {\n"
         "shaded_main();\n"
         "vec4 depth = fract((gl_FragCoord.z * 0.998 + 0.001) * "
         "vec4(1.0, 255.0, 65025.0, 16581375.0));\n" +
         (modern ? "fragment_color" : "gl_FragColor") +
         " = depth - depth.yzww * vec4(vec3(1.0 / 255.0), 0.0);\n}\n";
}

// Bitmap#_shade_meshes(meshes, scale, add, keep): meshes drawn over this
// bitmap through GLSL programs, with one depth buffer for the call. A mesh is
// [vertex, fragment, uniforms (as _shader_blt has them), [sampler name,
// bitmap, ...], the winding shown as _mesh_blt has it, triangles 0 / strip 1 /
// fan 2, positions, texture coordinates, normals, tangents, indices], the last
// five as mesh_array reads them; the lists after the positions may be nil.
// Textures repeat. With keep the bitmap keeps the depths for _depth_cut: scale
// times GL's (0 near to 1 far) plus add. False, and nothing drawn, without GL
// or when a program does not build.
mrb_value bmp_shade_meshes(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  V meshes;
  mrb_float scale, more;
  mrb_bool keep;
  mrb_get_args(M, "Affb", &meshes, &scale, &more, &keep);
  if (g_shader.run == nullptr)
    return mrb_false_value();
  settle_for_access(dst);
  const auto text = [&](V list, mrb_int i) {
    const V v = mrb_obj_as_string(M, mrb_ary_ref(M, list, i));
    return std::string(RSTRING_PTR(v), RSTRING_LEN(v));
  };
  std::map<Bitmap*, std::vector<uint8_t>> pixels;
  std::list<ShaderInput> inputs;
  for (mrb_int n = 0; n < ary_size(meshes); ++n) {
    const V mesh = mrb_ary_ref(M, meshes, n);
    if (!mrb_array_p(mesh) || ary_size(mesh) != 11 ||
        !mrb_array_p(mrb_ary_ref(M, mesh, 3)))
      mrb_raise(M, E_ARGUMENT_ERROR, "_shade_meshes: not a mesh");
    ShaderInput input(text(mesh, 0), text(mesh, 1));
    const bool tangents = input.vertex.find("tangent") != std::string::npos;
    if (!shaded_points(M, mesh, tangents, input.points)) {
      std::fprintf(stderr, "[RGSS] mesh %d reaches past its data; left out\n",
                   static_cast<int>(n));
      continue;
    }
    if (input.points.empty())
      continue;
    const V textures = mrb_ary_ref(M, mesh, 3);
    for (mrb_int i = 0; i + 1 < ary_size(textures); i += 2) {
      Bitmap& b = DataType<Bitmap>::get(M, mrb_ary_ref(M, textures, i + 1));
      auto it = pixels.find(&b);
      if (it == pixels.end()) {
        settle_for_access(b);
        it = pixels.emplace(&b, premultiplied(b)).first;
      }
      input.add_texture(text(textures, i), b, it->second, ShaderInput::kRepeat);
    }
    input.read(text(mesh, 2));
    input.pass.front = static_cast<int>(mrb_as_int(M, mrb_ary_ref(M, mesh, 4)));
    input.pass.blend = 1;
    inputs.push_back(std::move(input));
  }
  if (inputs.empty())
    return mrb_true_value();

  const int w = dst.width, h = dst.height;
  const size_t row = static_cast<size_t>(w) * 4;
  std::vector<uint8_t> read(row * h), out(row * h);
  const auto run = [&] {
    std::vector<RgssShaderPass> passes;
    for (ShaderInput& i : inputs) {
      i.pass.points = i.points.data();
      i.pass.point_count = static_cast<int>(i.points.size() / 14);
      passes.push_back(i.ready());
    }
    if (!g_shader.run(passes.data(), static_cast<int>(passes.size()), w, h,
                      read.data()))
      return false;
    for (int y = 0; y < h; ++y)
      std::copy_n(&read[row * (h - 1 - y)], row, &out[row * y]);
    return true;
  };
  if (!run())
    return mrb_false_value();
  lay_over(dst, out);
  dst.depth.reset();
  if (!keep)
    return mrb_true_value();
  for (ShaderInput& i : inputs) {
    i.fragment = depth_fragment(i.fragment);
    i.pass.blend = 0;
    std::fill_n(i.pass.color_mask, 4, 1);
  }
  if (!run()) {
    std::fprintf(stderr,
                 "[RGSS] a shader's depth is not read; nothing it "
                 "drew hides what is behind\n");
    return mrb_true_value();
  }
  dst.depth = std::make_unique<std::vector<float>>(
      static_cast<size_t>(w) * h, -std::numeric_limits<float>::infinity());
  for (size_t i = 0; i < dst.depth->size(); ++i) {
    const uint8_t* p = &out[i * 4];
    if ((p[0] | p[1] | p[2] | p[3]) == 0)
      continue;
    const double z =
        (p[0] + p[1] / 255.0 + p[2] / 65025.0 + p[3] / 16581375.0) / 255.0;
    (*dst.depth)[i] = static_cast<float>((z - 0.001) / 0.998 * scale + more);
  }
  return mrb_true_value();
}

// What _depth_cut compares: a flat picture on the screen or a bitmap
// _mesh_blt drew with its depths kept.
struct DepthSolid {
  // A flat one: the map from the screen to the picture as _warp_blt has it,
  // the part [x0, y0, x1, y1) that is there, and one over the distance's
  // bounds. The depth is z . (map * [x, y, 1]).
  float m[9] = {}, z[3] = {}, x0 = 0, y0 = 0, x1 = 0, y1 = 0, lo = 0, hi = 0;
  const Bitmap* drawn = nullptr;
  int left = 0, top = 0;

  // The depth at a pixel's middle, false where it is not drawn.
  bool at(int x, int y, float& out) const {
    if (drawn) {
      const int i = x - left, j = y - top;
      if (i < 0 || j < 0 || i >= drawn->width || j >= drawn->height)
        return false;
      out = (*drawn->depth)[static_cast<size_t>(j) * drawn->width + i];
      return out > -std::numeric_limits<float>::infinity();
    }
    const float px = x + 0.5f, py = y + 0.5f;
    const float u = m[0] * px + m[1] * py + m[2];
    const float v = m[3] * px + m[4] * py + m[5];
    const float k = m[6] * px + m[7] * py + m[8];
    out = z[0] * u + z[1] * v + z[2] * k;
    return k >= lo && k <= hi && u >= x0 * k && v >= y0 * k && u < x1 * k &&
           v < y1 * k;
  }
};

// The part of (x, y, w, h) of a picture that is not clear and
// config.expand_texture_bounds around it: all Ren'Py puts in a texture, and so
// all that hides what is behind.
void seen_part(Bitmap& b, int x, int y, int w, int h, DepthSolid& out) {
  constexpr int kAround = 8;
  const int x1 = std::min<int>(x + w, b.width);
  const int y1 = std::min<int>(y + h, b.height);
  int l = x1, t = y1, r = x, d = y;
  for (int j = std::max<int>(y, 0); j < y1; ++j) {
    for (int i = std::max<int>(x, 0); i < x1; ++i) {
      if (i >= l && i < r && j >= t && j < d)
        continue;
      int c[4];
      bmp_read(b, i, j, c[0], c[1], c[2], c[3]);
      if (c[3] == 0)
        continue;
      l = std::min<int>(l, i);
      t = std::min<int>(t, j);
      r = std::max<int>(r, i + 1);
      d = std::max<int>(d, j + 1);
    }
  }
  out.x0 = static_cast<float>(std::max<int>(l - kAround - x, 0));
  out.y0 = static_cast<float>(std::max<int>(t - kAround - y, 0));
  out.x1 = static_cast<float>(std::min<int>(r + kAround - x, w));
  out.y1 = static_cast<float>(std::min<int>(d + kAround - y, h));
}

// Bitmap#_depth_cut(x, y, solids): clear the pixels of this bitmap, whose
// corner is the screen's (x, y), that lie behind one of the solids after the
// first, which is what the bitmap itself shows. A solid is [bitmap, left, top]
// for one drawn by _mesh_blt with its depths kept, or [picture, x, y, w, h,
// map, z, near, far] for a flat one: the map as _warp_blt takes it, but from
// the screen, and z the depth it gives per u, per v and at 0, 0.
mrb_value bmp_depth_cut(mrb_state* M, V self) {
  Bitmap& dst = bmp_raw(M, self);
  mrb_int left, top;
  V list;
  mrb_get_args(M, "iiA", &left, &top, &list);
  std::vector<DepthSolid> solids;
  for (mrb_int n = 0; n < ary_size(list); ++n) {
    const V v = mrb_ary_ref(M, list, n);
    if (!mrb_array_p(v) || (ary_size(v) != 3 && ary_size(v) != 9))
      mrb_raise(M, E_ARGUMENT_ERROR, "_depth_cut: not a solid");
    DepthSolid s;
    Bitmap& b = DataType<Bitmap>::get(M, mrb_ary_ref(M, v, 0));
    const auto whole = [&](int at) {
      return static_cast<int>(mrb_as_int(M, mrb_ary_ref(M, v, at)));
    };
    if (ary_size(v) == 3) {
      // Nothing to compare with where nothing was drawn.
      if (!b.depth ||
          b.depth->size() != static_cast<size_t>(b.width) * b.height) {
        if (n == 0)
          return self;
        continue;
      }
      s.drawn = &b;
      s.left = whole(1);
      s.top = whole(2);
    } else {
      const auto numbers = [&](int at, float* to, int count) {
        const V a = mrb_ary_ref(M, v, at);
        if (!mrb_array_p(a) || ary_size(a) != count)
          mrb_raise(M, E_ARGUMENT_ERROR, "_depth_cut: not a map");
        for (int i = 0; i < count; ++i)
          to[i] = static_cast<float>(mrb_as_float(M, mrb_ary_ref(M, a, i)));
      };
      numbers(5, s.m, 9);
      numbers(6, s.z, 3);
      s.lo = static_cast<float>(1 / mrb_as_float(M, mrb_ary_ref(M, v, 8)));
      s.hi = static_cast<float>(1 / mrb_as_float(M, mrb_ary_ref(M, v, 7)));
      // The first need not be measured: its edges are not looked at.
      if (n > 0)
        seen_part(b, whole(1), whole(2), whole(3), whole(4), s);
    }
    solids.push_back(s);
  }
  if (solids.size() < 2)
    return self;
  // The first is compared past its own edges too, which are drawn soft.
  DepthSolid& own = solids[0];
  settle_for_access(dst);
  dst.dirty = true;
  for (int y = 0; y < dst.height; ++y) {
    for (int x = 0; x < dst.width; ++x) {
      const int sx = static_cast<int>(left) + x;
      const int sy = static_cast<int>(top) + y;
      float z, other;
      if (!own.at(sx, sy, z) && own.drawn)
        continue;
      for (size_t i = 1; i < solids.size(); ++i) {
        // Pictures in one plane, whatever the rounding, do not hide the later.
        if (solids[i].at(sx, sy, other) && other > z + 0.01f) {
          bmp_put(dst, x, y, 0, 0, 0, 0);
          break;
        }
      }
    }
  }
  return self;
}
#endif  // !defined(WIO_TERMINAL)

// RGSS Bitmap#gradient_fill_rect(rect, color1, color2, vertical=false) or
// (x, y, width, height, color1, color2, vertical=false): fill the rect with a
// linear gradient from color1 to color2, left-to-right (or top-to-bottom when
// vertical). Like fill_rect, it overwrites the pixels (colour + alpha).
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value bmp_gradient_fill_rect(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  mrb_int x, y, w, h;
  V col1, col2;
  mrb_bool vertical = false;
  if (mrb_get_argc(M) <= 4) {
    V r;
    mrb_get_args(M, "ooo|b", &r, &col1, &col2, &vertical);
    Rect& rc = DataType<Rect>::get(M, r);
    x = rc.x;
    y = rc.y;
    w = rc.width;
    h = rc.height;
  } else {
    mrb_get_args(M, "iiiioo|b", &x, &y, &w, &h, &col1, &col2, &vertical);
  }
  Color& c1 = DataType<Color>::get(M, col1);
  Color& c2 = DataType<Color>::get(M, col2);
  const mrb_int span = vertical ? h : w;
  for (mrb_int j = y; j < y + h; ++j) {
    for (mrb_int i = x; i < x + w; ++i) {
      const mrb_int pos = vertical ? (j - y) : (i - x);
      const double t = span > 1 ? static_cast<double>(pos) / (span - 1) : 0.0;
      bmp_put(b, i, j, c1.red + (c2.red - c1.red) * t,
              c1.green + (c2.green - c1.green) * t,
              c1.blue + (c2.blue - c1.blue) * t,
              c1.alpha + (c2.alpha - c1.alpha) * t);
    }
  }
  b.dirty = true;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

// RGSS Bitmap#hue_change(hue): rotate every pixel's hue by `hue` degrees,
// preserving saturation, value and alpha (an RGB -> HSV -> RGB pass, matching
// RMXP's hue rotation). A hue of 0 (mod 360) is a no-op.
// RGSS Bitmap#blur: soften the whole bitmap in place.
//
// A 3x3 box blur, run over a copy so every output pixel reads the *original*
// neighbourhood -- blurring in place would feed already-blurred pixels back in
// and smear along the scan order rather than evenly. Edge pixels average only
// the neighbours that exist, so the border is not darkened toward transparent.
//
// The channels are averaged premultiplied by alpha, which is what stops a
// transparent neighbour dragging colour out of an opaque pixel: a transparent
// pixel has no colour to contribute, only weight. RGSS's own blur is a
// fixed, mild one with no parameters, so there is nothing here to tune.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value bmp_blur(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  if (b.width < 1 || b.height < 1)
    return self;
  promote_to_direct(b);
  const std::vector<uint8_t> src = b.buffer;
  // Read through the untouched copy, not the bitmap being written.
  auto read_src = [&](int32_t x, int32_t y, int& r, int& g, int& bl, int& a) {
    const unsigned bpp = pixel_size(b.format);
    const uint8_t* p = src.data() + ((size_t)y * b.width + x) * bpp;
    bl = p[0];
    g = p[1];
    r = p[2];
    a = bpp >= 4 ? p[3] : 255;
  };
  for (int32_t y = 0; y < b.height; ++y) {
    for (int32_t x = 0; x < b.width; ++x) {
      int rs = 0, gs = 0, bs = 0, as = 0, n = 0;
      for (int32_t dy = -1; dy <= 1; ++dy) {
        for (int32_t dx = -1; dx <= 1; ++dx) {
          const int32_t sx = x + dx, sy = y + dy;
          if (sx < 0 || sy < 0 || sx >= b.width || sy >= b.height)
            continue;
          int r, g, bl, a;
          read_src(sx, sy, r, g, bl, a);
          rs += r * a / 255;
          gs += g * a / 255;
          bs += bl * a / 255;
          as += a;
          ++n;
        }
      }
      if (n == 0)
        continue;
      const int a = as / n;
      // Undo the premultiply. A fully transparent result has no colour to
      // recover, so leave it black rather than dividing by zero.
      const int r = a > 0 ? std::min(255, rs * 255 / n / a) : 0;
      const int g = a > 0 ? std::min(255, gs * 255 / n / a) : 0;
      const int bl = a > 0 ? std::min(255, bs * 255 / n / a) : 0;
      bmp_put(b, x, y, r, g, bl, a);
    }
  }
  b.dirty = true;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

// RGSS Bitmap#radial_blur(angle, division): a rotational blur about the centre.
//
// `division` copies of the image, spread evenly over `angle` degrees and
// centred on the original (so the result is symmetric rather than smeared to
// one side), averaged together. Sampling is nearest-neighbour; samples that
// rotate off the bitmap contribute nothing, which keeps the corners from
// pulling in transparent pixels and going dark. As in #blur the average is
// taken premultiplied.
//
// division < 2 or angle == 0 is the identity, matching "no rotation to spread
// over" rather than dividing by zero.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value bmp_radial_blur(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  mrb_int angle, division;
  mrb_get_args(M, "ii", &angle, &division);
  if (division < 2 || angle == 0 || b.width < 1 || b.height < 1)
    return self;
  promote_to_direct(b);
  const std::vector<uint8_t> src = b.buffer;
  const unsigned bpp = pixel_size(b.format);
  auto read_src = [&](int32_t x, int32_t y, int& r, int& g, int& bl, int& a) {
    const uint8_t* p = src.data() + ((size_t)y * b.width + x) * bpp;
    bl = p[0];
    g = p[1];
    r = p[2];
    a = bpp >= 4 ? p[3] : 255;
  };
  const double cx = (b.width - 1) / 2.0;
  const double cy = (b.height - 1) / 2.0;
  const double span = angle * 3.14159265358979323846 / 180.0;
  for (int32_t y = 0; y < b.height; ++y) {
    for (int32_t x = 0; x < b.width; ++x) {
      int rs = 0, gs = 0, bs = 0, as = 0, n = 0;
      for (mrb_int k = 0; k < division; ++k) {
        // -span/2 .. +span/2, so the unrotated image sits in the middle.
        const double t = (double)k / (double)(division - 1) - 0.5;
        const double th = span * t;
        const double s = std::sin(th), c = std::cos(th);
        const double dx = x - cx, dy = y - cy;
        const int32_t sx = (int32_t)::lround(cx + dx * c - dy * s);
        const int32_t sy = (int32_t)::lround(cy + dx * s + dy * c);
        if (sx < 0 || sy < 0 || sx >= b.width || sy >= b.height)
          continue;
        int r, g, bl, a;
        read_src(sx, sy, r, g, bl, a);
        rs += r * a / 255;
        gs += g * a / 255;
        bs += bl * a / 255;
        as += a;
        ++n;
      }
      if (n == 0)
        continue;
      const int a = as / n;
      const int r = a > 0 ? std::min(255, rs * 255 / n / a) : 0;
      const int g = a > 0 ? std::min(255, gs * 255 / n / a) : 0;
      const int bl = a > 0 ? std::min(255, bs * 255 / n / a) : 0;
      bmp_put(b, x, y, r, g, bl, a);
    }
  }
  b.dirty = true;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
// One pixel's hue rotated by `hue` degrees, as the doubles bmp_put truncates.
static void hue_rotate_px(int r, int g, int bl, mrb_int hue, double out[3]) {
  const double rf = r / 255.0, gf = g / 255.0, bf = bl / 255.0;
  const double mx = std::max(rf, std::max(gf, bf));
  const double mn = std::min(rf, std::min(gf, bf));
  const double delta = mx - mn;
  double h = 0.0;
  if (delta > 0.0) {
    if (mx == rf)
      h = 60.0 * std::fmod((gf - bf) / delta, 6.0);
    else if (mx == gf)
      h = 60.0 * ((bf - rf) / delta + 2.0);
    else
      h = 60.0 * ((rf - gf) / delta + 4.0);
    if (h < 0.0)
      h += 360.0;
  }
  const double s = mx == 0.0 ? 0.0 : delta / mx;
  const double v = mx;
  h = std::fmod(h + hue, 360.0);
  // HSV -> RGB.
  const double c = v * s;
  const double xx = c * (1.0 - std::fabs(std::fmod(h / 60.0, 2.0) - 1.0));
  const double m = v - c;
  double nr, ng, nb;
  if (h < 60.0) {
    nr = c;
    ng = xx;
    nb = 0.0;
  } else if (h < 120.0) {
    nr = xx;
    ng = c;
    nb = 0.0;
  } else if (h < 180.0) {
    nr = 0.0;
    ng = c;
    nb = xx;
  } else if (h < 240.0) {
    nr = 0.0;
    ng = xx;
    nb = c;
  } else if (h < 300.0) {
    nr = xx;
    ng = 0.0;
    nb = c;
  } else {
    nr = c;
    ng = 0.0;
    nb = xx;
  }
  out[0] = (nr + m) * 255.0;
  out[1] = (ng + m) * 255.0;
  out[2] = (nb + m) * 255.0;
}

mrb_value bmp_hue_change(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  mrb_int hue;
  mrb_get_args(M, "i", &hue);
  hue = ((hue % 360) + 360) % 360;
  if (hue == 0)
    return self;
  double o[3];
  if (b.indexed()) {
    // Each pixel's result depends on its colour alone, so rotating the
    // palette is the per-pixel pass exactly; alpha is untouched either way.
    own_palette(b);
    for (size_t k = 0; k < b.palette.size(); k += 4) {
      uint8_t* e = &b.palette[k];
      hue_rotate_px(e[2], e[1], e[0], hue, o);
      e[0] = (uint8_t)o[2];
      e[1] = (uint8_t)o[1];
      e[2] = (uint8_t)o[0];
    }
    b.dirty = true;
    return self;
  }
  for (int32_t y = 0; y < b.height; ++y) {
    for (int32_t x = 0; x < b.width; ++x) {
      int r, g, bl, a;
      bmp_read(b, x, y, r, g, bl, a);
      hue_rotate_px(r, g, bl, hue, o);
      bmp_put(b, x, y, o[0], o[1], o[2], a);
    }
  }
  b.dirty = true;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

mrb_value bmp_get_pixel(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  mrb_int x, y;
  mrb_get_args(M, "ii", &x, &y);
  int r = 0, g = 0, bl = 0, a = 0;
  if (x >= 0 && y >= 0 && x < b.width && y < b.height)
    bmp_read(b, x, y, r, g, bl, a);
  const V args[] = {rgss::num_value(M, r), rgss::num_value(M, g),
                    rgss::num_value(M, bl), rgss::num_value(M, a)};
  return mrb_obj_new(
      M,
      mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                             MRB_SYM(Color)),
      4, args);
}

#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value bmp_set_pixel(mrb_state* M, V self) {
  Bitmap& b = bmp_self(M, self);
  mrb_int x, y;
  V col;
  mrb_get_args(M, "iio", &x, &y, &col);
  Color& c = DataType<Color>::get(M, col);
  bmp_put(b, x, y, c.red, c.green, c.blue, c.alpha);
  b.dirty = true;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

#if !defined(WIO_TERMINAL)
// One channel of tktk_bitmap.dll's blend types 3 to 7, over both colours
// multiplied by their alpha.
static int tktk_channel(int type, int d, int s) {
  switch (type) {
    case 3:  // multiply
      return d * s / 255;
    case 4:  // dodge
      return s == 255 ? 255 : std::min(d * 255 / (255 - s), 255);
    case 5:  // burn
      return s == 0 ? 0 : std::max(255 - (255 - d) * 255 / s, 0);
    case 6:  // screen
      return d + s - d * s / 255;
    default:  // overlay
      return d < 128 ? 2 * d * s / 255 : 2 * (d + s - d * s / 255) - 255;
  }
}

// RGSS.bitmap_blend(dest, x, y, src, sx, sy, w, h, type, opacity): what
// tktk_bitmap.dll's BlendBlt computes, for its stand-in
// (mruby-rpgxp/mrblib/tktk_bitmap.rb). Types 0 to 2 are normal, add and
// subtract; the others leave the target opaque and ignore the opacity. Fitted
// to the DLL's own results, for semi-transparent pixels too.
mrb_value bmp_tktk_blend(mrb_state* M, V) {
  V dest, source;
  mrb_int x, y, sx, sy, w, h, type, opacity;
  mrb_get_args(M, "oiioiiiiii", &dest, &x, &y, &source, &sx, &sy, &w, &h, &type,
               &opacity);
  Bitmap& b = DataType<Bitmap>::get(M, dest);
  const Bitmap& from = DataType<Bitmap>::get(M, source);
  if (type < 0 || type > 7)
    return mrb_nil_value();
  // The DLL moves a source corner left of or above the bitmap to its edge.
  sx = std::max(sx, mrb_int(0));
  sy = std::max(sy, mrb_int(0));
  const mrb_int left = std::max(mrb_int(0), -x);
  const mrb_int top = std::max(mrb_int(0), -y);
  w = std::min({w, b.width - x, from.width - sx});
  h = std::min({h, b.height - y, from.height - sy});
  opacity = std::clamp(opacity, mrb_int(0), mrb_int(255));
  for (mrb_int row = top; row < h; ++row) {
    for (mrb_int col = left; col < w; ++col) {
      int s[4], d[4], out[4];
      bmp_read(from, sx + col, sy + row, s[0], s[1], s[2], s[3]);
      bmp_read(b, x + col, y + row, d[0], d[1], d[2], d[3]);
      if (type >= 3) {
        for (int i = 0; i < 3; ++i)
          out[i] = tktk_channel(type, d[i] * d[3] / 255, s[i] * s[3] / 255);
        out[3] = 255;
      } else {
        const int alpha = s[3] * static_cast<int>(opacity) / 255;
        if (alpha == 0)
          continue;
        if (type == 0 && d[3] == 0) {
          std::copy(s, s + 4, out);
        } else {
          out[3] = type == 0 ? alpha + d[3] - alpha * d[3] / 255
                             : std::max(alpha, d[3]);
          for (int i = 0; i < 3; ++i) {
            const int above = s[i] * alpha, below = d[i] * d[3];
            out[i] = type == 0   ? (above * 255 + below * (255 - alpha)) /
                                       (out[3] * 255)
                     : type == 1 ? std::min((below + above) / out[3], 255)
                                 : std::max((below - above) / out[3], 0);
          }
        }
      }
      bmp_put(b, x + col, y + row, out[0], out[1], out[2], out[3]);
    }
  }
  b.dirty = true;
  return mrb_nil_value();
}

// RGSS.bitmap_invert(bitmap): tktk_bitmap.dll's InvertColor. Alpha stays.
mrb_value bmp_tktk_invert(mrb_state* M, V) {
  V bitmap;
  mrb_get_args(M, "o", &bitmap);
  Bitmap& b = DataType<Bitmap>::get(M, bitmap);
  for (int32_t y = 0; y < b.height; ++y) {
    for (int32_t x = 0; x < b.width; ++x) {
      int r, g, bl, a;
      bmp_read(b, x, y, r, g, bl, a);
      bmp_put(b, x, y, 255 - r, 255 - g, 255 - bl, a);
    }
  }
  b.dirty = true;
  return mrb_nil_value();
}

// A Bitmap as trgssx_draw.hxx draws on it.
struct TrgssxCanvas {
  Bitmap& b;
  int width, height;
  TrgssxCanvas(mrb_state* M, V v)
      : b(DataType<Bitmap>::get(M, v)), width(b.width), height(b.height) {}
  void get(int x, int y, int* c) const {
    bmp_read(b, x, y, c[0], c[1], c[2], c[3]);
  }
  void put(int x, int y, const int* c) {
    bmp_put(b, x, y, c[0], c[1], c[2], c[3]);
  }
};

// The `[x, y, ...].pack('l*')` a script or the engine made, as numbers.
static std::vector<int32_t> packed_ints(const char* bytes, mrb_int size) {
  std::vector<int32_t> out(static_cast<size_t>(size) / 4);
  if (!out.empty())
    std::memcpy(out.data(), bytes, out.size() * 4);
  return out;
}

static std::vector<int32_t> packed_ints(V string) {
  return mrb_string_p(string)
             ? packed_ints(RSTRING_PTR(string), RSTRING_LEN(string))
             : std::vector<int32_t>();
}

static std::vector<trgssx::Point> packed_points(const char* bytes,
                                                mrb_int size) {
  const std::vector<int32_t> at = packed_ints(bytes, size);
  std::vector<trgssx::Point> out;
  for (size_t i = 0; i + 1 < at.size(); i += 2)
    out.push_back({static_cast<double>(at[i]), static_cast<double>(at[i + 1])});
  return out;
}

// RGSS.bitmap_copy(dest, x, y, w, h, src, sx, sy, op, spans): TRGSSX.dll's
// BlendBlt, RopBlt and ClipBlt; false for an `op` it does not have. `spans` is
// nil, or packed rows of y, left, right to stay within.
mrb_value bmp_trgssx_copy(mrb_state* M, V) {
  V dest, source, spans;
  mrb_int x, y, w, h, sx, sy, op;
  mrb_get_args(M, "oiiiioiiio", &dest, &x, &y, &w, &h, &source, &sx, &sy, &op,
               &spans);
  if (op != static_cast<int>(op) || !trgssx::known_op(static_cast<int>(op)))
    return mrb_false_value();
  TrgssxCanvas canvas(M, dest);
  const TrgssxCanvas from(M, source);
  const std::vector<int32_t> rows = packed_ints(spans);
  static const int32_t none = 0;
  trgssx::copy(canvas, x, y, w, h, from, sx, sy, static_cast<int>(op),
               mrb_nil_p(spans) ? nullptr
               : rows.empty()   ? &none
                                : rows.data(),
               rows.size() / 3);
  canvas.b.dirty = true;
  return mrb_true_value();
}

// RGSS.bitmap_skew(dest, x, y, src, sx, sy, w, h, slope, opacity, nearest):
// TRGSSX.dll's SkewBltR.
mrb_value bmp_trgssx_skew(mrb_state* M, V) {
  V dest, source;
  mrb_int x, y, sx, sy, w, h, slope, opacity;
  mrb_bool nearest;
  mrb_get_args(M, "oiioiiiiiib", &dest, &x, &y, &source, &sx, &sy, &w, &h,
               &slope, &opacity, &nearest);
  TrgssxCanvas canvas(M, dest);
  const TrgssxCanvas from(M, source);
  trgssx::skew(canvas, x, y, from, sx, sy, w, h, slope, opacity, nearest);
  canvas.b.dirty = true;
  return mrb_nil_value();
}

// RGSS.bitmap_fill_polygon(dest, points, inner, outer, round, smooth, circle):
// TRGSSX.dll's FillPolygon, and FillRegularPolygon when `circle` holds its
// packed middle and radius. Colours are 0xAARRGGBB.
mrb_value bmp_trgssx_fill(mrb_state* M, V) {
  V dest, circle;
  const char* points;
  mrb_int size, inner, outer;
  mrb_bool round, smooth;
  mrb_get_args(M, "osiibbo", &dest, &points, &size, &inner, &outer, &round,
               &smooth, &circle);
  TrgssxCanvas canvas(M, dest);
  trgssx::Circle known{};
  const std::vector<int32_t> at = packed_ints(circle);
  const bool regular = at.size() >= 3;
  if (regular) {
    known = {{static_cast<double>(at[0]), static_cast<double>(at[1])},
             static_cast<double>(at[2])};
  }
  trgssx::fill(canvas, packed_points(points, size),
               static_cast<uint32_t>(inner), static_cast<uint32_t>(outer),
               round, smooth, regular ? &known : nullptr);
  canvas.b.dirty = true;
  return mrb_nil_value();
}

// RGSS.bitmap_draw_polygon(dest, points, color, width, spoke, smooth):
// TRGSSX.dll's DrawPolygon and DrawRegularPolygon, or DrawSpoke, whose first
// point is the hub.
mrb_value bmp_trgssx_stroke(mrb_state* M, V) {
  V dest;
  const char* points;
  mrb_int size, color, width;
  mrb_bool spoke, smooth;
  mrb_get_args(M, "osiibb", &dest, &points, &size, &color, &width, &spoke,
               &smooth);
  TrgssxCanvas canvas(M, dest);
  trgssx::stroke(canvas, packed_points(points, size),
                 static_cast<uint32_t>(color), width, spoke, smooth);
  canvas.b.dirty = true;
  return mrb_nil_value();
}

// RGSS.bitmap_bmp(bitmap): a 24-bit BMP file of it, without its alpha, for
// TRGSSX.dll's SaveToBitmapA and TCap.dll's CaptureA.
mrb_value bmp_file_bytes(mrb_state* M, V) {
  V bitmap;
  mrb_get_args(M, "o", &bitmap);
  const TrgssxCanvas from(M, bitmap);
  const size_t stride = (static_cast<size_t>(from.width) * 3 + 3) / 4 * 4;
  std::string out(54 + stride * from.height, '\0');
  const auto number = [&](size_t at, size_t v, int bytes) {
    for (int i = 0; i < bytes; ++i)
      out[at + i] = static_cast<char>(v >> (8 * i) & 255);
  };
  out[0] = 'B';
  out[1] = 'M';
  number(2, out.size(), 4);
  number(10, 54, 4);
  number(14, 40, 4);
  number(18, from.width, 4);
  number(22, from.height, 4);
  number(26, 1, 2);
  number(28, 24, 2);
  for (int y = 0; y < from.height; ++y) {
    char* row = &out[54 + stride * (from.height - 1 - y)];
    for (int x = 0; x < from.width; ++x) {
      int c[4];
      from.get(x, y, c);
      for (int i = 0; i < 3; ++i)
        row[x * 3 + i] = static_cast<char>(c[2 - i]);
    }
  }
  return mrb_str_new(M, out.data(), out.size());
}

// One byte of a bitmap as Windows lays its pixels out: rows of `depth` bytes a
// pixel (blue, green, red, and alpha with 4), each filled up to four bytes, the
// bottom row first unless `down`.
struct BitmapBits {
  Bitmap& b;
  int depth;
  bool down;
  size_t stride, size;
  BitmapBits(mrb_state* M, V bitmap, mrb_int bits, bool down)
      : b(DataType<Bitmap>::get(M, bitmap)),
        depth(bits == 24 ? 3 : 4),
        down(down),
        stride((static_cast<size_t>(b.width) * depth + 3) / 4 * 4),
        size(stride * b.height) {}
  // Calls fn(x, y, first, count, at) for every pixel with bytes among the
  // `length` from `offset`: `count` of its bytes from `first` on, `at` bytes
  // in.
  template <class F>
  void each(size_t offset, size_t length, F fn) const {
    const size_t end = std::min(size, offset + length);
    for (size_t i = offset; i < end;) {
      const size_t in_row = i % stride;
      const size_t x = in_row / depth;
      const size_t first = in_row % depth;
      size_t count = std::min(depth - first, end - i);
      const size_t row = i / stride;
      if (x < static_cast<size_t>(b.width))
        fn(static_cast<int>(x),
           static_cast<int>(down ? row : b.height - 1 - row), first, count,
           i - offset);
      else
        count = std::min(stride - in_row, end - i);
      i += count;
    }
  }
};

// The place of B, G, R, A in bmp_read's r, g, b, a.
constexpr int kBitsChannel[4] = {2, 1, 0, 3};

// RGSS.bitmap_bits(bitmap, bits, down, offset, size) -> those bytes of it.
mrb_value bmp_bits(mrb_state* M, V) {
  V bitmap;
  mrb_int bits, offset, length;
  mrb_bool down;
  mrb_get_args(M, "oibii", &bitmap, &bits, &down, &offset, &length);
  const BitmapBits from(M, bitmap, bits, down);
  if (offset < 0 || length <= 0 || static_cast<size_t>(offset) >= from.size)
    return mrb_str_new(M, "", 0);
  std::string out(std::min<size_t>(length, from.size - offset), '\0');
  from.each(offset, length,
            [&](int x, int y, size_t first, size_t count, size_t at) {
              int c[4];
              bmp_read(from.b, x, y, c[0], c[1], c[2], c[3]);
              for (size_t i = 0; i < count; ++i)
                out[at + i] = static_cast<char>(c[kBitsChannel[first + i]]);
            });
  return mrb_str_new(M, out.data(), out.size());
}

// RGSS.bitmap_set_bits(bitmap, bits, down, offset, bytes, opaque): the reverse.
// `opaque` is for GDI's own bitmaps, whose fourth byte means nothing.
mrb_value bmp_set_bits(mrb_state* M, V) {
  V bitmap;
  mrb_int bits, offset, length;
  const char* bytes;
  mrb_bool down, opaque;
  mrb_get_args(M, "oibisb", &bitmap, &bits, &down, &offset, &bytes, &length,
               &opaque);
  if (offset < 0)
    return mrb_nil_value();
  const BitmapBits to(M, bitmap, bits, down);
  to.each(offset, length,
          [&](int x, int y, size_t first, size_t count, size_t at) {
            int c[4] = {0, 0, 0, 255};
            if (count < static_cast<size_t>(to.depth))
              bmp_read(to.b, x, y, c[0], c[1], c[2], c[3]);
            for (size_t i = 0; i < count; ++i)
              c[kBitsChannel[first + i]] = static_cast<uint8_t>(bytes[at + i]);
            bmp_put(to.b, x, y, c[0], c[1], c[2],
                    opaque || to.depth == 3 ? 255 : c[3]);
          });
  to.b.dirty = true;
  return mrb_nil_value();
}

// RGSS.bitmap_image(bitmap, jpeg) -> it as a PNG or JPEG file; nil in the
// builds without an encoder.
mrb_value bmp_image_bytes(mrb_state* M, V) {
  V bitmap;
  mrb_bool jpeg;
  mrb_get_args(M, "ob", &bitmap, &jpeg);
#if !defined(PSP_BUILD) && !defined(MAIX_BUILD)
  const TrgssxCanvas from(M, bitmap);
  const int channels = jpeg ? 3 : 4;
  std::vector<uint8_t> px;
  px.reserve(static_cast<size_t>(from.width) * from.height * channels);
  for (int y = 0; y < from.height; ++y)
    for (int x = 0; x < from.width; ++x) {
      int c[4];
      from.get(x, y, c);
      for (int i = 0; i < channels; ++i)
        px.push_back(static_cast<uint8_t>(c[i]));
    }
  const std::string out =
      rgss_encode_image(from.width, from.height, channels, px.data(), jpeg);
  return mrb_str_new(M, out.data(), out.size());
#else
  return mrb_nil_value();
#endif
}
#endif  // !defined(WIO_TERMINAL)

// RGSS._sleep(seconds): blocks the whole program. The XP engine's Kernel#sleep
// (mruby-rpgxp/mrblib_mrbbc/thread.rb) ends here for the main program, since
// the runtime's own cannot be reached once a program defines the name.
mrb_value rgss_sleep(mrb_state* M, V) {
  mrb_float seconds;
  mrb_get_args(M, "f", &seconds);
  if (seconds > 0)
    gfx::delay_ms(static_cast<uint32_t>(seconds * 1000));
  return mrb_nil_value();
}

#ifdef RPGMAKER_MRBBC
// RGSS.builtin_pack(array, format) and RGSS.builtin_unpack(string, format): the
// runtime's own, for the script methods that add pointers to them (user32.rb).
// An alias of a built-in cannot be called there.
// The runtime's header declares them without C linkage; these take MVs too.
extern "C" void mrbbc_pack(void* out, const void* items, const void* format);
extern "C" void mrbbc_unpack(void* out, const void* bytes, const void* format);

mrb_value rgss_pack(mrb_state* M, V) {
  V items, format, out;
  mrb_get_args(M, "oo", &items, &format);
  mrbbc_pack(static_cast<void*>(&out), &items, &format);
  return out;
}

mrb_value rgss_unpack(mrb_state* M, V) {
  V bytes, format, out;
  mrb_get_args(M, "oo", &bytes, &format);
  mrbbc_unpack(static_cast<void*>(&out), &bytes, &format);
  return out;
}

// RGSS.builtin_encode(string, to, from, options), likewise (encoding.rb).
mrb_value rgss_encode(mrb_state* M, V) {
  V text, to, from, options, out;
  mrb_get_args(M, "oooo", &text, &to, &from, &options);
  mrbbc_str_encode2(&out, &text, &to, &from, &options, 0);
  return out;
}
#endif

#ifdef RGSS_PLUGIN_HOST
// RGSS.bitmap_rgba(bitmap) -> the pixels as R, G, B, A bytes, top row first,
// for a DLL in the plugin host that draws on the bitmap (Win32API::Bitmaps).
mrb_value bmp_rgba(mrb_state* M, V) {
  V bitmap;
  mrb_get_args(M, "o", &bitmap);
  Bitmap& b = bmp_self(M, bitmap);
  std::string out(static_cast<size_t>(b.width) * b.height * 4, '\0');
  uint8_t* p = reinterpret_cast<uint8_t*>(&out[0]);
  for (mrb_int y = 0; y < b.height; ++y)
    for (mrb_int x = 0; x < b.width; ++x, p += 4) {
      int r = 0, g = 0, bl = 0, a = 0;
      bmp_read(b, x, y, r, g, bl, a);
      p[0] = static_cast<uint8_t>(r);
      p[1] = static_cast<uint8_t>(g);
      p[2] = static_cast<uint8_t>(bl);
      p[3] = static_cast<uint8_t>(a);
    }
  return mrb_str_new(M, out.data(), out.size());
}

// RGSS.bitmap_set_rgba(bitmap, bytes): the reverse; false if the size differs.
mrb_value bmp_set_rgba(mrb_state* M, V) {
  V bitmap;
  const char* bytes;
  mrb_int size;
  mrb_get_args(M, "os", &bitmap, &bytes, &size);
  Bitmap& b = bmp_self(M, bitmap);
  if (static_cast<size_t>(size) != static_cast<size_t>(b.width) * b.height * 4)
    return mrb_false_value();
  const uint8_t* p = reinterpret_cast<const uint8_t*>(bytes);
  for (mrb_int y = 0; y < b.height; ++y)
    for (mrb_int x = 0; x < b.width; ++x, p += 4)
      bmp_put(b, x, y, p[0], p[1], p[2], p[3]);
  b.dirty = true;
  return mrb_true_value();
}

gfx::Display* get_display(mrb_state* M);

// RGSS.screen_hex565(whole) -> the rendered screen for a DynRPG plugin to draw
// over (tools/dynrpg-host/drawing.hpp), as RPG_RT's 16-bit screen holds it (5
// bits red, 6 green, 5 blue), 4 hex digits a pixel: "I <pixels>", top row
// first, or without `whole` "U <row> <pixels> ..." with the rows that changed
// since the last one. nil where the screen cannot be captured.
mrb_value rgss_screen_hex565(mrb_state* M, V) {
  static std::vector<uint16_t> sent;
  bool whole;
  mrb_get_args(M, "b", &whole);
  gfx::Snapshot snap;
  if (!gfx::can_snapshot())
    return mrb_nil_value();
  {
    PixelGcHold hold;
    if (gfx::snapshot_take(get_display(M), snap) != gfx::SnapResult::kOk)
      return mrb_nil_value();
  }
  const size_t w = snap.w, h = snap.h;
  if (sent.size() != w * h) {
    sent.assign(w * h, 0);
    whole = true;
  }
  std::string out = whole ? "I " : "U";
  out.reserve(whole ? w * h * 4 + 2 : 4096);
  std::vector<uint16_t> row(w);
  for (size_t y = 0; y < h; ++y) {
    const uint8_t* from = snap.data + y * snap.stride;
    for (size_t x = 0; x < w; ++x, from += 4)
      row[x] = (from[2] & 0xF8) << 8 | (from[1] & 0xFC) << 3 | from[0] >> 3;
    uint16_t* const was = &sent[y * w];
    if (!whole) {
      if (!std::memcmp(was, row.data(), w * 2))
        continue;
      out += ' ';
      out += std::to_string(y);
      out += ' ';
    }
    std::memcpy(was, row.data(), w * 2);
    const size_t at = out.size();
    out.resize(at + w * 4);
    char* p = &out[at];
    for (const uint16_t v : row)
      for (int shift = 12; shift >= 0; shift -= 4)
        *p++ = "0123456789abcdef"[v >> shift & 15];
  }
  gfx::snapshot_release(snap);
  return mrb_str_new(M, out.data(), out.size());
}

// RGSS.bitmap_put_hex565(bitmap, x, y, hex): opaque pixels from x, y
// rightwards.
mrb_value bmp_put_hex565(mrb_state* M, V) {
  V bitmap;
  mrb_int x, y, size;
  const char* hex;
  mrb_get_args(M, "oiis", &bitmap, &x, &y, &hex, &size);
  Bitmap& b = bmp_self(M, bitmap);
  if (x < 0 || y < 0 || y >= b.height)
    return mrb_nil_value();
  for (mrb_int i = 0; i + 4 <= size && x < b.width; i += 4, ++x) {
    unsigned v = 0;
    for (int digit = 0; digit < 4; ++digit) {
      const char c = hex[i + digit];
      v = v << 4 | ((c <= '9' ? c - '0' : c - 'a' + 10) & 15);
    }
    const int r = v >> 11, g = v >> 5 & 63, bl = v & 31;
    bmp_put(b, x, y, r << 3 | r >> 2, g << 2 | g >> 4, bl << 3 | bl >> 2, 255);
  }
  b.dirty = true;
  return mrb_nil_value();
}
#endif  // RGSS_PLUGIN_HOST

// Composite one source row onto one destination row: `w` pixels from source
// row `sy` starting at column `sx`, written from destination column `x` on row
// `y`. The per-pixel body of the old blt_pixels loop, kept verbatim so the
// fast path below cannot drift from it. Callers pass an already-clipped rect,
// so no bounds checks -- every pixel lands inside both bitmaps.
using rgss::stretch::over_px;

// A source row's pixels as over_px reads them: an indexed row through its
// palette, a direct one in place.
struct SrcRow {
  const uint8_t* row;
  const uint8_t* pal;  // null for a direct source
  unsigned bpp;        // of a direct source
  SrcRow(const Bitmap& b, mrb_int y)
      : row(b.indexed() ? b.px() + static_cast<size_t>(y) * b.width
                        : b.buffer.data() + static_cast<size_t>(y) * b.width *
                                                pixel_size(b.format)),
        pal(b.indexed() ? b.pal() : nullptr),
        bpp(b.indexed() ? 1 : pixel_size(b.format)) {}
  const uint8_t* at(mrb_int x) const {
    return pal ? pal + row[x] * 4u : row + static_cast<size_t>(x) * bpp;
  }
  int alpha(const uint8_t* p) const { return pal || bpp >= 4 ? p[3] : 255; }
};

// `dst` holds direct pixels (blt_pixels promoted it).
static void blt_row_pixels(Bitmap& dst,
                           const Bitmap& sb,
                           mrb_int x,
                           mrb_int y,
                           mrb_int sx,
                           mrb_int sy,
                           mrb_int w,
                           int opacity) {
  const unsigned bpp = pixel_size(dst.format);
  uint8_t* d = dst.buffer.data() + ((size_t)y * dst.width + x) * bpp;
  const SrcRow src(sb, sy);
  for (mrb_int col = 0; col < w; ++col, d += bpp) {
    const uint8_t* p = src.at(sx + col);
    const int alpha = src.alpha(p) * opacity / 255;
    if (alpha > 0)
      over_px(d, bpp, p, alpha);
  }
}

// blt_row_pixels at full opacity from an indexed source, with the palette
// lookup inlined: the chipset/charset blits of the map renderer's hot path.
static void blt_row_indexed(Bitmap& dst,
                            const Bitmap& sb,
                            mrb_int x,
                            mrb_int y,
                            mrb_int sx,
                            mrb_int sy,
                            mrb_int w) {
  const unsigned bpp = pixel_size(dst.format);
  const uint8_t* s = sb.px() + (size_t)sy * sb.width + sx;
  uint8_t* d = dst.buffer.data() + ((size_t)y * dst.width + x) * bpp;
  const uint8_t* pal = sb.pal();
  for (mrb_int col = 0; col < w; ++col, d += bpp) {
    const uint8_t* p = pal + s[col] * 4u;
    if (p[3] > 0)
      over_px(d, bpp, p, p[3]);
  }
}

// Clip a blit of sb's (sx, sy, w, h) at (x, y) against both bitmaps, carrying
// the destination along with the source.
static void clip_blit(const Bitmap& dst,
                      const Bitmap& sb,
                      mrb_int& x,
                      mrb_int& y,
                      mrb_int& sx,
                      mrb_int& sy,
                      mrb_int& w,
                      mrb_int& h) {
  if (sx < 0) {
    w += sx;
    x -= sx;
    sx = 0;
  }
  if (sy < 0) {
    h += sy;
    y -= sy;
    sy = 0;
  }
  if (x < 0) {
    w += x;
    sx -= x;
    x = 0;
  }
  if (y < 0) {
    h += y;
    sy -= y;
    y = 0;
  }
  if (sx + w > sb.width)
    w = sb.width - sx;
  if (sy + h > sb.height)
    h = sb.height - sy;
  if (x + w > dst.width)
    w = dst.width - x;
  if (y + h > dst.height)
    h = dst.height - y;
}

// The pixel loop #blt and #blt_quads share: composite src_rect over (x, y)
// at `opacity`. Kept in one place so the batched form cannot drift from the
// single-rect one.
static void blt_pixels(Bitmap& dst,
                       const Bitmap& sb,
                       mrb_int x,
                       mrb_int y,
                       const Rect& rc,
                       int opacity) {
  mrb_int sx = rc.x, sy = rc.y, w = rc.width, h = rc.height;
  if (w <= 0 || h <= 0)
    return;
  // Before any format test below: `sb` may be this same bitmap.
  promote_to_direct(dst);
  // Clip against both bitmaps up front, carrying the destination along with
  // the source the way bmp_copy_blt does. The old loop checked every pixel
  // against both bitmaps instead; iterating only the intersection draws the
  // same set.
  clip_blit(dst, sb, x, y, sx, sy, w, h);
  if (w <= 0 || h <= 0)
    return;

  if (opacity >= 255 && sb.indexed()) {
    for (mrb_int row = 0; row < h; ++row)
      blt_row_indexed(dst, sb, x, y + row, sx, sy + row, w);
    return;
  }

  // Row-copy fast path. Chipset tiles -- the map renderer's rebuild and
  // animation-step hot path through #blt_quads -- are fully opaque rows of
  // plain colour, and for them the per-pixel read/branch/write below is pure
  // overhead: bmp_read/bmp_put re-derive the bytes-per-pixel and redo the
  // bounds checks for every pixel. When both bitmaps share a format, a row
  // whose every alpha byte is 255 is exactly what memcpy puts down (the
  // opaque branch above overwrites the whole pixel including alpha), so copy
  // it in one go; rows with any transparency fall back to the pixel loop.
  if (opacity >= 255 && dst.format == sb.format) {
    const unsigned bpp = pixel_size(dst.format);
    for (mrb_int row = 0; row < h; ++row) {
      const uint8_t* s =
          sb.buffer.data() + ((size_t)(sy + row) * sb.width + sx) * bpp;
      uint8_t* d =
          dst.buffer.data() + ((size_t)(y + row) * dst.width + x) * bpp;
      bool opaque = bpp < 4;
      if (!opaque) {
        opaque = true;
        for (mrb_int col = 0; opaque && col < w; ++col)
          opaque = s[(size_t)col * bpp + 3] == 255;
      }
      if (opaque)
        std::memcpy(d, s, (size_t)w * bpp);
      else
        blt_row_pixels(dst, sb, x, y + row, sx, sy + row, w, opacity);
    }
    return;
  }
  for (mrb_int row = 0; row < h; ++row)
    blt_row_pixels(dst, sb, x, y + row, sx, sy + row, w, opacity);
}

bool deferred_record(Bitmap& dst,
                     const std::shared_ptr<Bitmap>& src,
                     mrb_int x,
                     mrb_int y,
                     const Rect& rc,
                     int opacity,
                     bool copy);

mrb_value bmp_blt(mrb_state* M, V self) {
  mrb_int x, y;
  V src;
  V srect;
  mrb_int opacity = 255;
  mrb_get_args(M, "iioo|i", &x, &y, &src, &srect, &opacity);
  return rgss::bitmap_blt_direct(
      M, self, mrb_int_value(M, x), mrb_int_value(M, y), src, srect,
      mrb_int_value(M, opacity), mrb_get_argc(M) == 5);
}

// Bitmap#blt_quads(x, y, src, quads) -- #blt for a batch of source rects in
// one dispatch. Each element of `quads` is [qdx, qdy, sx, sy, w, h]: the
// rect src[sx,sy,w,h] composited at (x+qdx, y+qdy) with full opacity,
// exactly as an individual #blt call would draw it.
//
// It exists because that batching shape is the map renderer's tile hot
// path. Drawing one chip means several #blt calls (ChipsetLayout#quads),
// and every animation step re-draws every animated cell on the map -- on
// the RPG2000 testbed's water-heavy overworld that is hundreds of mruby
// dispatches plus a Rect allocation apiece, which measured as ~45-60ms
// spikes once per animation step. One dispatch and no Rect objects turns
// the spike back into the per-pixel work itself.
mrb_value bmp_blt_quads(mrb_state* M, V self) {
  mrb_int x, y;
  void* src;
  V quads_v;
  // "A" both fetches the batch and enforces that it is an Array.
  mrb_get_args(M, "iidA", &x, &y, &src, &DataType<Bitmap>::data_type, &quads_v);
  Bitmap& dst = bmp_raw(M, self);
  const std::shared_ptr<Bitmap>& shared = bmp_require_shared(M, src);
  Bitmap& sb = *shared;
  Rect rc;
  const mrb_int n = ary_size(quads_v);
  for (mrb_int i = 0; i < n; ++i) {
    V qv = mrb_ary_ref(M, quads_v, i);
    if (!mrb_array_p(qv) || ary_size(qv) != 6)
      mrb_raisef(M,
                 mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                                        MRB_SYM(RGSSError)),
                 "blt_quads: each quad must be [qdx, qdy, sx, sy, w, h] (%S)",
                 qv);
    V nums[6];
    for (int j = 0; j < 6; ++j) {
      nums[j] = mrb_ary_ref(M, qv, j);
      if (!mrb_integer_p(nums[j]))
        mrb_raisef(
            M,
            mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                                   MRB_SYM(RGSSError)),
            "blt_quads: each quad element must be an Integer (%S)", qv);
    }
    rc.x = mrb_integer(nums[2]);
    rc.y = mrb_integer(nums[3]);
    rc.width = mrb_integer(nums[4]);
    rc.height = mrb_integer(nums[5]);
    const mrb_int qx = x + mrb_integer(nums[0]), qy = y + mrb_integer(nums[1]);
    if (dst.deferred && deferred_record(dst, shared, qx, qy, rc, 255, false))
      continue;
    settle_for_access(sb);
    blt_pixels(dst, sb, qx, qy, rc, 255);
  }
  dst.dirty = true;
  return self;
}

// Bitmap#copy_blt(x, y, src, src_rect) -- put src_rect down at (x, y),
// *replacing* the destination pixels (alpha included) instead of compositing
// over them the way #blt does.
//
// This is not a new blending rule, it is the one case where blending is
// provably a no-op: blend_over() against a fully transparent destination
// returns the source pixel unchanged (dw = 0, out_a = sa), and #blt's own
// alpha>=255 path is already a plain overwrite. So onto a *cleared*
// destination the two show the same picture -- identical alpha everywhere and
// identical colour on every pixel that is visible at all.
//
// They part company on exactly one thing, and it is not observable: for a
// fully transparent source pixel #blt bails out and leaves the cleared black,
// while this copies the source's colour channels over. Nothing can see the
// difference -- blend_over weights the destination by its own alpha, so a
// da == 0 pixel contributes nothing to any later composite, and a fully
// transparent pixel does not render. The mruby-rgss tests assert both halves
// of this over every alpha.
//
// It exists because that case is the map renderer's hot path. Scene::Map#
// draw_layers copies its whole cached tile grid into the frame buffer every
// frame, 336x256 pixels twice, and through #blt's per-pixel read/blend/write
// that measured ~5ms per frame -- a third of the engine's entire 16.67ms
// budget spent blending pixels onto transparency. Row-wise, it is a memcpy.
// #copy_blt's pixel work on an already-resolved pair of bitmaps.
static void copy_pixels(Bitmap& dst,
                        const Bitmap& sb,
                        mrb_int x,
                        mrb_int y,
                        const Rect& rc) {
  // Before the format test below: `sb` may be this same bitmap.
  promote_to_direct(dst);

  mrb_int sx = rc.x, sy = rc.y, w = rc.width, h = rc.height;
  // Clip against the source's origin, carrying the destination along so the
  // two stay in step, then against the destination's, then both extents.
  clip_blit(dst, sb, x, y, sx, sy, w, h);
  if (w <= 0 || h <= 0)
    return;

  if (dst.format == sb.format) {
    const unsigned bpp = pixel_size(dst.format);
    for (mrb_int row = 0; row < h; ++row) {
      const uint8_t* s =
          sb.buffer.data() + ((size_t)(sy + row) * sb.width + sx) * bpp;
      uint8_t* d =
          dst.buffer.data() + ((size_t)(y + row) * dst.width + x) * bpp;
      std::memcpy(d, s, (size_t)w * bpp);
    }
  } else if (sb.indexed()) {
    const unsigned bpp = pixel_size(dst.format);
    for (mrb_int row = 0; row < h; ++row) {
      const uint8_t* s = sb.px() + (size_t)(sy + row) * sb.width + sx;
      uint8_t* d =
          dst.buffer.data() + ((size_t)(y + row) * dst.width + x) * bpp;
      const uint8_t* pal = sb.pal();
      if (bpp == 4) {
        for (mrb_int col = 0; col < w; ++col)
          std::memcpy(d + col * 4, pal + s[col] * 4u, 4);
      } else {
        for (mrb_int col = 0; col < w; ++col)
          std::memcpy(d + col * 3, pal + s[col] * 4u, 3);
      }
    }
  } else {
    // Different pixel formats have no shared byte layout to copy, so go
    // through the accessors -- still a replace, just not a memcpy.
    for (mrb_int row = 0; row < h; ++row) {
      for (mrb_int col = 0; col < w; ++col) {
        int r, g, bl, a;
        bmp_read(sb, sx + col, sy + row, r, g, bl, a);
        bmp_put(dst, x + col, y + row, r, g, bl, a);
      }
    }
  }
}

// `rc_fields` non-null stands in for `srect` (STACK_RECT).
static mrb_value copy_blt_rect(mrb_state* M,
                               V self,
                               mrb_int x,
                               mrb_int y,
                               void* src,
                               V srect,
                               const Rect* rc_fields) {
  Bitmap& dst = bmp_raw(M, self);
  const Rect& rc = rc_fields ? *rc_fields : DataType<Rect>::get(M, srect);
  if (!dst.deferred ||
      !deferred_record(dst, bmp_require_shared(M, src), x, y, rc, 255, true))
    copy_pixels(bmp_self(M, self), bmp_require(M, src), x, y, rc);
  dst.dirty = true;
  return self;
}

mrb_value bmp_copy_blt_body(mrb_state* M,
                            V self,
                            mrb_int x,
                            mrb_int y,
                            void* src,
                            V srect) {
  return copy_blt_rect(M, self, x, y, src, srect, nullptr);
}

mrb_value bmp_copy_blt(mrb_state* M, V self) {
  mrb_int x, y;
  void* src;
  V srect;
  mrb_get_args(M, "iido", &x, &y, &src, &DataType<Bitmap>::data_type, &srect);
  return bmp_copy_blt_body(M, self, x, y, src, srect);
}

// DEFERRED_BITMAP: Bitmap#_defer turns a canvas into a list of the draws made
// on it (clear, fill_rect, blt, blt_quads, copy_blt, stretch_blt, tile_grid,
// and the shinonome draw_text and blend_text), evaluated a few rows at a time
// when a sprite shows it (see DRAW_TIME_SPRITE) instead of being held as
// pixels. Each recorded draw runs later through the very function the immediate
// draw uses (blt_pixels, copy_pixels, fill_pixels, text_stamp, grid_rows) on a
// window of rows, so a row comes out byte for byte as the canvas would have
// held it. Anything else that touches the bitmap materializes it first:
// DataType::get, bmp_require and promote_to_direct all do, and only bmp_raw
// sees the list. Sources stay as they were when drawn: a decoded image is held
// (nothing draws into a loaded asset), a deferred one by a snapshot of its list
// (copy on write), and any other bitmap by a copy of the rect drawn from it.
// RGSS_DEFERRED_BITMAPS=0 (environment or build define) makes _defer a clear.
#ifndef RGSS_DEFERRED_BITMAPS
#define RGSS_DEFERRED_BITMAPS 1
#endif
static bool draw_time_sprites_enabled();
static bool deferred_bitmaps_enabled() {
#if RGSS_DEFERRED_BITMAPS
  static const bool on = [] {
    const char* e = std::getenv("RGSS_DEFERRED_BITMAPS");
    return !(e && std::strcmp(e, "0") == 0);
  }();
  return on && draw_time_sprites_enabled();
#else
  return false;
#endif
}

enum : uint8_t {
  kDeferredBlt,
  kDeferredCopy,
  kDeferredFill,
  kDeferredStretch,
  kDeferredText,
  kDeferredGrid,
  kDeferredDead
};

// One recorded draw, already clipped to its source and destination.
struct DeferredOp {
  int16_t dx, dy;
  // A fill keeps its R, G, B, A bytes in sx and sy, a stretch the index of its
  // rects in sx, a text run that of its glyphs and a tile grid that of its
  // cells; all keep the rows and columns they reach in dx, dy, w, h.
  uint16_t sx, sy, w, h;
  uint16_t src;
  uint8_t opacity, kind;
};

struct DeferredSrc {
  std::shared_ptr<Bitmap> bmp;
  // bmp's draws when it was recorded, if it was deferred; their own sources
  // are never deferred (see deferred_source), so evaluation nests one deep.
  std::shared_ptr<const DeferredList> list;
  // A tone view drawn from: bmp is its base, read under this palette.
  std::shared_ptr<ToneView> view;
};

// The bitmap a recorded draw reads: `s.bmp`, or for a tone view one built in
// `tmp` over the base's indices and the view's palette (no allocation).
static const Bitmap& deferred_src_pixels(const DeferredSrc& s, Bitmap& tmp) {
  if (!s.view)
    return *s.bmp;
  tmp.width = s.bmp->width;
  tmp.height = s.bmp->height;
  tmp.format = kPixelI8;
  tmp.direct_format = s.bmp->direct_format;
  tmp.rom_px = s.bmp->px();
  tmp.rom_pal = s.view->pal.data();
  return tmp;
}

// Rows per band of the index that lets a window of rows visit only the draws
// that reach it.
constexpr int kDeferredBand = 16;
// A list of at most this many draws keeps no index: scanning them all costs
// less than the index's allocations.
constexpr size_t kDeferredIndexMin = 32;
// A list that still holds this many draws after compaction is materialized.
constexpr size_t kDeferredMaxOps = 8192;

// The B, G, R, A bytes each row of the 12px glyph cell stores.
using TextRows = std::array<uint8_t, shinonome::HEIGHT * 4>;

// A shinonome text run: where its UTF-8 bytes start in the list's `masks` (a
// byte pool), the x its first glyph's cell starts at, and its cell rows in
// `text_rows`. The glyphs are laid out again when rows are drawn
// (text_stamp_rows), as a mask of the pixels they set would take several times
// the string's bytes; blend_text's shadow and glyph runs share one string (see
// deferred_text_mask).
struct DeferredText {
  uint32_t str;
  uint16_t rows;
  int16_t top;  // the cell's top row
  int16_t x;
  uint16_t len;
};

static void text_stamp_rows(Bitmap& win,
                            int y0,
                            const DeferredOp& o,
                            const DeferredText& t,
                            const uint8_t* str,
                            const uint8_t* rows,
                            int a,
                            int e);

// A list's draws in blocks of kDeferredChunk rather than one array, so a
// layer of thousands of draws never needs one large block, nor the old and the
// new array at once while it grows. The first block grows as a vector does, so
// a list of a few draws stays small.
constexpr size_t kDeferredChunk = 256;
class DeferredOps {
 public:
  size_t size() const { return size_; }
  bool empty() const { return size_ == 0; }
  DeferredOp& operator[](size_t i) {
    return chunks_[i / kDeferredChunk][i % kDeferredChunk];
  }
  const DeferredOp& operator[](size_t i) const {
    return chunks_[i / kDeferredChunk][i % kDeferredChunk];
  }
  void push_back(const DeferredOp& o) {
    if (chunks_.empty() || chunks_.back().size() == kDeferredChunk)
      chunks_.emplace_back();
    std::vector<DeferredOp>& c = chunks_.back();
    // A later block (or a copied one) takes its whole size at once.
    if (chunks_.size() > 1 && c.capacity() < kDeferredChunk)
      c.reserve(kDeferredChunk);
    c.push_back(o);
    ++size_;
  }
  void swap(DeferredOps& o) {
    chunks_.swap(o.chunks_);
    std::swap(size_, o.size_);
  }
  void shrink() {
    for (std::vector<DeferredOp>& c : chunks_)
      c.shrink_to_fit();
    chunks_.shrink_to_fit();
  }

 private:
  std::vector<std::vector<DeferredOp>> chunks_;
  size_t size_ = 0;
};

// RPG2000 chip geometry for Bitmap#tile_grid: Game::ChipsetLayout.quads
// (mruby-rpg2k/mrblib/game.rb) for one tile id, as up to four squares.
// mruby-rpg2k/test/test.rb holds the two to the same rects for every id.
struct ChipQuad {
  int16_t dx, dy, sx, sy, size;
};
constexpr int kChip = 16;
constexpr int kHalfChip = 8;
constexpr int16_t kTileNone = INT16_MIN;

// ChipsetLayout::BLOCK_A_SUBTILES and BLOCK_D_SUBTILES.
static const int8_t kChipBlockA[47 * 4] = {
    -1, -1, -1, -1, 3, -1, -1, -1, -1, 3,  -1, -1, 3, 3,  -1, -1, -1, -1, -1,
    3,  3,  -1, -1, 3, -1, 3,  -1, 3,  3,  3,  -1, 3, -1, -1, 3,  -1, 3,  -1,
    3,  -1, -1, 3,  3, -1, 3,  3,  3,  -1, -1, -1, 3, 3,  3,  -1, 3,  3,  -1,
    3,  3,  3,  3,  3, 3,  3,  1,  -1, 1,  -1, 1,  3, 1,  -1, 1,  -1, 1,  3,
    1,  3,  1,  3,  2, 2,  -1, -1, 2,  2,  -1, 3,  2, 2,  3,  -1, 2,  2,  3,
    3,  -1, 1,  -1, 1, -1, 1,  3,  1,  3,  1,  -1, 1, 3,  1,  3,  1,  -1, -1,
    2,  2,  3,  -1, 2, 2,  -1, 3,  2,  2,  3,  3,  2, 2,  1,  1,  1,  1,  2,
    2,  2,  2,  0,  2, 1,  -1, 0,  2,  1,  3,  2,  0, -1, 1,  2,  0,  3,  1,
    -1, 1,  2,  0,  3, 1,  2,  0,  1,  -1, 0,  2,  1, 3,  0,  2,  0,  0,  1,
    1,  0,  2,  0,  2, 1,  1,  0,  0,  2,  0,  2,  0, 0,  0,  0,  0,
};
static const int8_t kChipBlockD[50 * 8] = {
    1, 2, 1, 2, 1, 2, 1, 2, 2, 0, 1, 2, 1, 2, 1, 2, 1, 2, 2, 0, 1, 2, 1, 2, 2,
    0, 2, 0, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 2, 0, 2, 0, 1, 2, 1, 2, 2, 0, 1, 2,
    2, 0, 1, 2, 2, 0, 2, 0, 2, 0, 1, 2, 2, 0, 1, 2, 1, 2, 2, 0, 1, 2, 2, 0, 1,
    2, 2, 0, 1, 2, 1, 2, 2, 0, 2, 0, 1, 2, 2, 0, 2, 0, 2, 0, 1, 2, 1, 2, 1, 2,
    2, 0, 2, 0, 2, 0, 1, 2, 2, 0, 2, 0, 1, 2, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2,
    0, 2, 0, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2, 2, 0, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2,
    2, 0, 0, 2, 2, 0, 0, 2, 2, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2,
    0, 1, 1, 1, 1, 2, 0, 1, 1, 1, 1, 1, 1, 2, 0, 2, 0, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 0, 2, 2, 2, 0, 2, 2, 2, 2, 2, 2, 2, 0, 2, 2, 2, 0, 2, 2, 1,
    3, 1, 3, 1, 3, 1, 3, 2, 0, 1, 3, 1, 3, 1, 3, 1, 3, 2, 0, 1, 3, 1, 3, 2, 0,
    2, 0, 1, 3, 1, 3, 0, 2, 2, 2, 0, 2, 2, 2, 1, 1, 1, 1, 1, 3, 1, 3, 0, 1, 0,
    1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 2, 0, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1,
    2, 0, 2, 1, 2, 3, 2, 3, 2, 3, 2, 3, 2, 0, 2, 3, 2, 3, 2, 3, 0, 3, 0, 3, 0,
    3, 0, 3, 0, 3, 2, 0, 0, 3, 0, 3, 0, 1, 2, 1, 0, 1, 2, 1, 0, 1, 0, 1, 0, 3,
    0, 3, 0, 3, 2, 3, 0, 3, 2, 3, 2, 1, 2, 1, 2, 3, 2, 3, 0, 1, 2, 1, 0, 3, 2,
    3, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0,
};

static int chip_full(int col, int row, ChipQuad* q) {
  q[0] = ChipQuad{0, 0, static_cast<int16_t>(col * kChip),
                  static_cast<int16_t>(row * kChip), kChip};
  return 1;
}

// Quarter k (row k / 2, column k % 2) from that quarter of chip (c[k], r[k]).
static int chip_quarters(const int* c, const int* r, ChipQuad* q) {
  for (int k = 0; k < 4; ++k) {
    const int i = k % 2, j = k / 2;
    q[k] =
        ChipQuad{static_cast<int16_t>(i * kHalfChip),
                 static_cast<int16_t>(j * kHalfChip),
                 static_cast<int16_t>(c[k] * kChip + i * kHalfChip),
                 static_cast<int16_t>(r[k] * kChip + j * kHalfChip), kHalfChip};
  }
  return 4;
}

static int chip_water(int id, int anim, ChipQuad* q) {
  const int set = id / 1000, b = (id % 1000) / 50, a = id % 50;
  if (a >= 47 || b >= 16)
    return 0;
  int c[4], r[4];
  for (int k = 0; k < 4; ++k) {
    const int row = kChipBlockA[a * 4 + k];
    if (row < 0) {
      int t = (b >> k) & 1;
      if (set == 2)
        t ^= 3;
      c[k] = anim;
      r[k] = 4 + t;
    } else {
      c[k] = anim + (set == 1 ? 3 : 0);
      r[k] = row;
    }
  }
  // When both a border and a corner are set, the border quarters win.
  if (b != 0 && a != 0) {
    for (int k = 0; k < 4; ++k) {
      int t = (b >> k) & 1;
      if (set == 2)
        t *= 2;
      if (t != 0) {
        c[k] = anim;
        r[k] = 4 + t;
      }
    }
  }
  return chip_quarters(c, r, q);
}

static int chip_terrain(int id, ChipQuad* q) {
  const int blk = (id - 4000) / 50, sub = (id - 4000) % 50;
  if (blk >= 12)
    return 0;
  const int col = blk < 4 ? (blk % 2) * 3 : 6 + (blk % 2) * 3;
  const int row = blk < 4 ? 8 + (blk / 2) * 4 : ((blk - 4) / 2) * 4;
  int c[4], r[4];
  for (int k = 0; k < 4; ++k) {
    c[k] = col + kChipBlockD[sub * 8 + k * 2];
    r[k] = row + kChipBlockD[sub * 8 + k * 2 + 1];
  }
  return chip_quarters(c, r, q);
}

static int chip_quads(int id, int abf, int cf, ChipQuad* q) {
  if (id < 0)
    return 0;
  if (id >= 10000) {
    const int i = id - 10000;
    if (i >= 144)
      return 0;
    return i < 48 ? chip_full(18 + i % 6, 8 + i / 6, q)
                  : chip_full(24 + (i - 48) % 6, (i - 48) / 6, q);
  }
  if (id >= 5000) {
    const int i = id - 5000;
    if (i >= 144)
      return 0;
    return i < 96 ? chip_full(12 + i % 6, i / 6, q)
                  : chip_full(18 + (i - 96) % 6, (i - 96) / 6, q);
  }
  if (id >= 4000)
    return chip_terrain(id, q);
  if (id >= 3000)
    return chip_full(3 + (id - 3000) / 50, 4 + cf, q);
  return chip_water(id, abf, q);
}

// A Bitmap#tile_grid draw: its chipset, the planes it draws (cols * rows tile
// ids each, in draw order), and the scroll and animation they are drawn at.
// The frame of the chipset's animation that chip_quads reads for `id`.
static int chip_frame(int id, int abf, int cf) {
  return id < 0 || id >= 4000 ? 0 : id >= 3000 ? cf : abf;
}

struct DeferredGrid {
  std::shared_ptr<Bitmap> chipset;
  std::vector<int16_t> ids;
  int cols, rows, ox, oy, abf, cf, planes;
};

// Draw rows [a, e) of the grid into `win`, whose first row is row y0.
static void grid_rows(Bitmap& win,
                      int y0,
                      const DeferredGrid& g,
                      int a,
                      int e) {
  const size_t n = static_cast<size_t>(g.cols) * g.rows;
  // Integer division rounds toward zero, so these bound the rows from outside.
  const int ry0 = std::max(0, (a + g.oy) / kChip);
  const int ry1 = std::min(g.rows - 1, (e - 1 + g.oy) / kChip);
  ChipQuad q[4];
  // GRID_FAST: a quarter tile is 8 pixels a row, so blt_pixels' promote, clip
  // and dispatch per call cost more than its pixels; with an indexed chipset
  // and direct pixels to draw on, clip here and go straight to the rows.
  const Bitmap& cs = *g.chipset;
  const bool fast =
      cs.indexed() && !win.indexed() && !win.deferred && !win.lazy;
  for (int ry = ry0; ry <= ry1; ++ry) {
    const int cy = ry * kChip - g.oy;
    for (int rx = 0; rx < g.cols; ++rx) {
      const int cx = rx * kChip - g.ox;
      if (cx + kChip <= 0 || cx >= win.width)
        continue;
      for (int p = 0; p < g.planes; ++p) {
        const int k =
            chip_quads(g.ids[p * n + ry * g.cols + rx], g.abf, g.cf, q);
        for (int i = 0; i < k; ++i) {
          const int qy = cy + q[i].dy;
          const int ya = std::max(qy, a), yb = std::min(qy + q[i].size, e);
          if (ya >= yb)
            continue;
          mrb_int x = cx + q[i].dx, sx = q[i].sx, w = q[i].size;
          const mrb_int sy = q[i].sy + (ya - qy);
          if (x < 0) {
            sx -= x;
            w += x;
            x = 0;
          }
          w = std::min<mrb_int>(w, win.width - x);
          if (w <= 0)
            continue;
          if (!fast || sx < 0 || sx + w > cs.width || sy < 0 ||
              sy + (yb - ya) > cs.height || ya - y0 < 0 ||
              yb - y0 > win.height) {
            blt_pixels(win, cs, cx + q[i].dx, ya - y0,
                       Rect{q[i].sx, sy, q[i].size, yb - ya}, 255);
            continue;
          }
          for (int yy = ya; yy < yb; ++yy)
            blt_row_indexed(win, cs, x, yy - y0, sx, sy + (yy - ya), w);
        }
      }
    }
  }
}

constexpr uint16_t kNoLink = 0xFFFF;

struct BandEnds {
  uint16_t head = kNoLink, tail = kNoLink;
};

struct BandLink {
  uint16_t op, next;
};

struct DeferredList {
  DeferredOps ops;
  std::vector<DeferredSrc> srcs;
  // BAND_INDEX: the ops that reach each band, as links in append order. Held
  // only by lists past kDeferredIndexMin ops (a shorter one is scanned whole),
  // and dropped for good when its links outgrow a uint16_t.
  std::vector<BandEnds> band_ends;
  std::vector<BandLink> band_links;
  bool index_off = false;
  std::vector<std::array<int16_t, 8>> stretches;  // destination, source rects
  std::vector<DeferredText> texts;
  std::vector<uint8_t> masks;
  std::vector<TextRows> text_rows;
  uint32_t last_mask = UINT32_MAX;  // the last run's mask and its bytes
  size_t last_mask_n = 0;
  std::vector<std::shared_ptr<const DeferredGrid>> grids;
  size_t dead = 0;
  // DIRECT_565: per band, (frame << 1) | whether its draws can go straight to
  // 565. Draws change only between frames, so a verdict holds for its frame.
  mutable std::vector<uint32_t> direct_565;
  // FRAME_565: per draw, the picture blt_frame found for it, under the frame
  // and the state of that cache they were looked up in.
  mutable std::vector<const rgss::gfx::Frame565*> frames;
  mutable uint32_t frames_epoch = 0, frames_drops = 0;

  // PACK_LIST: gives back the capacity the vectors grew past their sizes.
  void shrink() {
    ops.shrink();
    srcs.shrink_to_fit();
    band_ends.shrink_to_fit();
    band_links.shrink_to_fit();
    stretches.shrink_to_fit();
    texts.shrink_to_fit();
    masks.shrink_to_fit();
    text_rows.shrink_to_fit();
    grids.shrink_to_fit();
    direct_565.shrink_to_fit();
    frames.shrink_to_fit();
  }
};

// Where the `n` bytes at `mask` are in L.masks: the last run's when it has the
// same bytes (the shadow of blend_text and its glyph), else appended.
static uint32_t deferred_text_mask(std::vector<uint8_t>& masks,
                                   const uint8_t* mask,
                                   size_t n,
                                   uint32_t last,
                                   size_t last_n) {
  if (last != UINT32_MAX && last_n == n &&
      std::memcmp(masks.data() + last, mask, n) == 0)
    return last;
  const uint32_t at = static_cast<uint32_t>(masks.size());
  masks.insert(masks.end(), mask, mask + n);
  return at;
}

// Drop b's pixels for an empty draw list, when deferring is on and b asked
// for it.
bool deferred_begin(Bitmap& b) {
  if (!deferred_bitmaps_enabled() || !b.wants_defer)
    return false;
  b.counter() -= b.bytes();
  std::vector<uint8_t>().swap(b.buffer);
  std::vector<uint8_t>().swap(b.palette);
  b.rom_px = b.rom_pal = nullptr;
  b.release_rom();
  b.lazy = false;
  b.format = b.direct_format = kPixelARGB8888;
  b.counter() += b.bytes();
  b.deferred = std::make_shared<DeferredList>();
  return true;
}

// Visits, in ascending order, the draws of L that reach band `b`: those linked
// to it, or every draw that does when L keeps no index.
class BandIter {
 public:
  BandIter(const DeferredList& L, int b) : L_(L), b_(b) {
    indexed_ = !L.band_ends.empty();
    if (indexed_)
      k_ = L.band_ends[b].head;
  }
  bool next(uint16_t& i) {
    if (indexed_) {
      if (k_ == kNoLink)
        return false;
      i = L_.band_links[k_].op;
      k_ = L_.band_links[k_].next;
      return true;
    }
    for (; n_ < L_.ops.size(); ++n_) {
      const DeferredOp& o = L_.ops[n_];
      if (o.dy / kDeferredBand <= b_ &&
          b_ <= (o.dy + o.h - 1) / kDeferredBand) {
        i = static_cast<uint16_t>(n_++);
        return true;
      }
    }
    return false;
  }

 private:
  const DeferredList& L_;
  int b_;
  bool indexed_;
  uint16_t k_ = kNoLink;
  size_t n_ = 0;
};

// BAND_SIG: a hash of everything the rows of one band are drawn from, so a
// bitmap redrawn with what it already held (a window cleared and filled in
// again each frame) invalidates nothing, and one changed line only its bands.
// Sound because a recorded source never changes: a loaded asset or a private
// copy (its stamp), a snapshot of a list (its draws), a tone view (its
// palette).
struct SigHash {
  uint64_t h = 0x9E3779B97F4A7C15ull;
  void add(uint64_t v) {
    h = (h ^ v) * 0xFF51AFD7ED558CCDull;
    h ^= h >> 32;
  }
  void bytes(const void* p, size_t n) {
    const uint8_t* b = static_cast<const uint8_t*>(p);
    add(n);
    for (; n >= 8; b += 8, n -= 8) {
      uint64_t v;
      std::memcpy(&v, b, 8);
      add(v);
    }
    uint64_t v = 0;
    std::memcpy(&v, b, n);
    add(v);
  }
};

static void deferred_op_sig(SigHash& h,
                            const DeferredList& L,
                            const DeferredOp& o,
                            int band);

static uint64_t deferred_src_sig(const DeferredSrc& s) {
  SigHash h;
  if (s.view)
    h.bytes(s.view->pal.data(), s.view->pal.size());
  if (!s.list) {
    h.add(s.bmp->dirty.gen);
  } else {
    // (the bitmap itself may have been drawn into since: only its size is read)
    h.add(static_cast<uint64_t>(static_cast<uint32_t>(s.bmp->width)) |
          static_cast<uint64_t>(static_cast<uint32_t>(s.bmp->height)) << 32);
    const DeferredList& L = *s.list;
    for (size_t i = 0; i < L.ops.size(); ++i)
      if (L.ops[i].kind != kDeferredDead)
        deferred_op_sig(h, L, L.ops[i], -1);
  }
  return h.h;
}

// Adds what draw `o` of L puts in band `band` (every band it reaches when
// -1): the draw as recorded, and what it reads.
static void deferred_op_sig(SigHash& h,
                            const DeferredList& L,
                            const DeferredOp& o,
                            int band) {
  h.add(static_cast<uint64_t>(static_cast<uint16_t>(o.dx)) |
        static_cast<uint64_t>(static_cast<uint16_t>(o.dy)) << 16 |
        static_cast<uint64_t>(o.sx) << 32 | static_cast<uint64_t>(o.sy) << 48);
  h.add(static_cast<uint64_t>(o.w) | static_cast<uint64_t>(o.h) << 16 |
        static_cast<uint64_t>(o.src) << 32 |
        static_cast<uint64_t>(o.opacity) << 48 |
        static_cast<uint64_t>(o.kind) << 56);
  switch (o.kind) {
    case kDeferredFill:
      return;
    case kDeferredText: {
      const DeferredText& t = L.texts[o.sx];
      h.add(static_cast<uint64_t>(static_cast<uint16_t>(t.top)) |
            static_cast<uint64_t>(static_cast<uint16_t>(t.x)) << 16);
      h.bytes(L.masks.data() + t.str, t.len);
      h.bytes(L.text_rows[t.rows].data(), sizeof(TextRows));
      return;
    }
    case kDeferredGrid: {
      const DeferredGrid& g = *L.grids[o.sx];
      h.add(g.chipset ? g.chipset->dirty.gen : 0);
      h.add(static_cast<uint64_t>(static_cast<uint32_t>(g.ox)) |
            static_cast<uint64_t>(static_cast<uint32_t>(g.oy)) << 32);
      h.add(static_cast<uint64_t>(static_cast<uint32_t>(g.cols)) |
            static_cast<uint64_t>(static_cast<uint32_t>(g.planes)) << 32);
      // the chip rows the band's rows fall in, as grid_rows bounds them
      const int a = band < 0 ? o.dy : band * kDeferredBand;
      const int e = band < 0 ? o.dy + o.h : a + kDeferredBand;
      const int ry0 = std::max(0, (a + g.oy) / kChip);
      const int ry1 = std::min(g.rows - 1, (e - 1 + g.oy) / kChip);
      const size_t n = static_cast<size_t>(g.cols) * g.rows;
      for (int p = 0; p < g.planes; ++p)
        for (int ry = ry0; ry <= ry1; ++ry)
          for (int rx = 0; rx < g.cols; ++rx) {
            // CHIP_ANIM: only the animated ids read a frame (chip_quads)
            const int id = g.ids[p * n + ry * g.cols + rx];
            const int frame = chip_frame(id, g.abf, g.cf);
            h.add(static_cast<uint64_t>(static_cast<uint32_t>(id)) |
                  static_cast<uint64_t>(static_cast<uint32_t>(frame)) << 32);
          }
      return;
    }
    case kDeferredStretch:
      h.bytes(L.stretches[o.sx].data(), sizeof(L.stretches[o.sx]));
      break;
    default:
      break;
  }
  h.add(deferred_src_sig(L.srcs[o.src]));
}

void sprite_invalidate_rows(gfx::Node* obj, const Bitmap& b);

// Sets b's chg_y0 and chg_y1 to the rows whose bands differ from the last
// call's, all of them for a bitmap with pixels of its own.
static void bitmap_changed_rows(Bitmap& b) {
  b.chg_known = true;
  b.chg_y0 = 0;
  b.chg_y1 = b.height;
  if (!b.deferred) {
    std::vector<uint64_t>().swap(b.band_sig);
    return;
  }
  const DeferredList& L = *b.deferred;
  const size_t nbands = (b.height + kDeferredBand - 1) / kDeferredBand;
  const bool had = b.band_sig.size() == nbands;
  if (!had)
    b.band_sig.assign(nbands, 0);
  int lo = static_cast<int>(nbands), hi = -1;
  for (size_t band = 0; band < nbands; ++band) {
    SigHash h;
    uint16_t i;
    for (BandIter it(L, static_cast<int>(band)); it.next(i);)
      if (L.ops[i].kind != kDeferredDead)
        deferred_op_sig(h, L, L.ops[i], static_cast<int>(band));
    if (had && b.band_sig[band] == h.h)
      continue;
    b.band_sig[band] = h.h;
    lo = std::min(lo, static_cast<int>(band));
    hi = static_cast<int>(band);
  }
  if (!had)
    return;
  b.chg_y0 = hi < 0 ? 0 : lo * kDeferredBand;
  b.chg_y1 = hi < 0 ? 0 : std::min<int>(b.height, (hi + 1) * kDeferredBand);
}

static bool deferred_link(DeferredList& L, uint16_t i) {
  const DeferredOp& o = L.ops[i];
  for (int b = o.dy / kDeferredBand; b <= (o.dy + o.h - 1) / kDeferredBand;
       ++b) {
    if (L.band_links.size() >= kNoLink - 1)
      return false;
    const uint16_t k = static_cast<uint16_t>(L.band_links.size());
    L.band_links.push_back({i, kNoLink});
    BandEnds& e = L.band_ends[b];
    if (e.tail == kNoLink)
      e.head = k;
    else
      L.band_links[e.tail].next = k;
    e.tail = k;
  }
  return true;
}

// Index op `i`, just appended (or every op, from a fresh start).
static void deferred_index(DeferredList& L, uint16_t i, int height) {
  if (L.index_off)
    return;
  bool ok = true;
  if (L.band_ends.empty()) {
    if (L.ops.size() <= kDeferredIndexMin)
      return;
    L.band_ends.resize((height + kDeferredBand - 1) / kDeferredBand);
    for (size_t j = 0; ok && j < L.ops.size(); ++j)
      ok = deferred_link(L, static_cast<uint16_t>(j));
  } else {
    ok = deferred_link(L, i);
  }
  if (!ok) {
    L.index_off = true;
    std::vector<BandEnds>().swap(L.band_ends);
    std::vector<BandLink>().swap(L.band_links);
  }
}

// The list b's draws may be appended to: b's own, or a copy when a snapshot
// elsewhere still shares it.
static DeferredList& deferred_edit(Bitmap& b) {
  if (b.deferred.use_count() > 1)
    b.deferred = std::make_shared<DeferredList>(*b.deferred);
  return *b.deferred;
}

void deferred_clear(Bitmap& b) {
  if (b.deferred.use_count() > 1)
    b.deferred = std::make_shared<DeferredList>();
  else
    *b.deferred = DeferredList{};
}

// #fill_rect's pixel work.
static void fill_put(Bitmap& b,
                     mrb_int x,
                     mrb_int y,
                     mrb_int w,
                     mrb_int h,
                     const Color& c) {
  for (mrb_int j = y; j < y + h; ++j)
    for (mrb_int i = x; i < x + w; ++i)
      bmp_put(b, i, j, c.red, c.green, c.blue, c.alpha);
}

static void stretch_pixels(Bitmap& dst,
                           mrb_int dst_h,
                           mrb_int y_off,
                           const Bitmap& sb,
                           const Rect& dr,
                           const Rect& sr,
                           int opacity);

// ROW_SCRATCH: the windows a deferred bitmap's rows are composed in while a
// sprite draws (view_rows) or a deferred source is read (deferred_rows), one
// per nesting level, kept at the largest size each has needed, so a draw
// allocates nothing once they have grown. Not a Ruby bitmap: its bytes count in
// neither pixel counter and never go through pixel_alloc (no GC mid-draw).
struct RowScratch {
  Bitmap win{0, 0, kPixelARGB8888, LazyPixels{}};
  std::vector<uint16_t> order;
  RowScratch() = default;
  RowScratch(const RowScratch&) = delete;
  // `win` never added its bytes to a counter, so it must not take them off.
  ~RowScratch() { std::vector<uint8_t>().swap(win.buffer); }
};
// DIRECT_565: counts frames, so a cached 565 palette is checked against its
// source at most once a frame (see pal565_of).
static uint32_t g_pal565_epoch = 1;

// view_rows, deferred_rows, and the one level of deferred source under it
// (see DeferredSrc).
constexpr int kRowScratchLevels = 3;
static RowScratch g_row_scratch[kRowScratchLevels];
static int g_row_scratch_level = 0;

// The next level's scratch for this scope; past the last, a heap one.
class RowScratchUse {
 public:
  RowScratchUse() {
    if (g_row_scratch_level < kRowScratchLevels) {
      s_ = &g_row_scratch[g_row_scratch_level];
    } else {
      own_ = std::make_unique<RowScratch>();
      s_ = own_.get();
    }
    ++g_row_scratch_level;
  }
  ~RowScratchUse() { --g_row_scratch_level; }
  RowScratchUse(const RowScratchUse&) = delete;

  // A transparent ARGB8888 window `w` x `rows`, as a new Bitmap would be.
  Bitmap& window(int32_t w, int32_t rows) {
    Bitmap& b = s_->win;
    const size_t n = static_cast<size_t>(w) * rows * 4;
    if (b.buffer.capacity() < n)
      b.buffer.reserve(std::max<size_t>(n, kSpriteViewChunkBytes));
    b.buffer.assign(n, 0);
    b.width = w;
    b.height = rows;
    b.format = b.direct_format = kPixelARGB8888;
    return b;
  }
  std::vector<uint16_t>& order() {
    s_->order.clear();
    return s_->order;
  }
  // Whether the window outlives this scope (a static level, not a heap one).
  bool kept() const { return !own_; }

 private:
  RowScratch* s_;
  std::unique_ptr<RowScratch> own_;
};

// Composite rows [y0, y0 + win.height) of a deferred bitmap `height` rows tall
// into `win` (transparent, the bitmap's width).
static void deferred_rows(const DeferredList& L,
                          int height,
                          int y0,
                          Bitmap& win) {
  const int y1 = y0 + win.height;
  const int b0 = std::max(0, y0) / kDeferredBand;
  const int b1 = (std::min(y1, height) - 1) / kDeferredBand;
  if (y1 <= 0 || y0 >= height || b0 > b1 || L.ops.empty())
    return;
  RowScratchUse scratch;
  // Without an index every draw is visited, in order; the loop skips those
  // that miss the rows.
  std::vector<uint16_t>* merged = nullptr;
  if (!L.band_ends.empty()) {
    merged = &scratch.order();
    for (int b = b0; b <= b1; ++b) {
      uint16_t i;
      for (BandIter it(L, b); it.next(i);)
        merged->push_back(i);
    }
    if (b1 > b0) {
      std::sort(merged->begin(), merged->end());
      merged->erase(std::unique(merged->begin(), merged->end()), merged->end());
    }
  }
  const size_t n_order = merged ? merged->size() : L.ops.size();
  for (size_t k = 0; k < n_order; ++k) {
    const uint16_t i = merged ? (*merged)[k] : static_cast<uint16_t>(k);
    const DeferredOp& o = L.ops[i];
    const int a = std::max<int>(o.dy, y0);
    const int e = std::min<int>(o.dy + o.h, y1);
    if (o.kind == kDeferredDead || a >= e)
      continue;
    if (o.kind == kDeferredFill) {
      const Color c{static_cast<rgss::Real>(o.sx >> 8),
                    static_cast<rgss::Real>(o.sx & 0xff),
                    static_cast<rgss::Real>(o.sy >> 8),
                    static_cast<rgss::Real>(o.sy & 0xff)};
      fill_put(win, o.dx, a - y0, o.w, e - a, c);
      continue;
    }
    if (o.kind == kDeferredText) {
      const DeferredText& t = L.texts[o.sx];
      text_stamp_rows(win, y0, o, t, L.masks.data() + t.str,
                      L.text_rows[t.rows].data(), a, e);
      continue;
    }
    if (o.kind == kDeferredGrid) {
      grid_rows(win, y0, *L.grids[o.sx], a, e);
      continue;
    }
    const DeferredSrc& s = L.srcs[o.src];
    Bitmap view_tmp{0, 0, kPixelI8, LazyPixels{}};
    const Bitmap& src = deferred_src_pixels(s, view_tmp);
    if (o.kind == kDeferredStretch) {
      const std::array<int16_t, 8>& r = L.stretches[o.sx];
      stretch_pixels(win, height, y0, src, Rect{r[0], r[1], r[2], r[3]},
                     Rect{r[4], r[5], r[6], r[7]}, o.opacity);
      continue;
    }
    Rect rc{o.sx, o.sy + (a - o.dy), o.w, e - a};
    const Bitmap* sb = &src;
    if (s.list) {
      Bitmap& part = scratch.window(sb->width, e - a);
      deferred_rows(*s.list, sb->height, rc.y, part);
      rc.y = 0;
      sb = &part;
    }
    if (o.kind == kDeferredCopy)
      copy_pixels(win, *sb, o.dx, a - y0, rc);
    else
      blt_pixels(win, *sb, o.dx, a - y0, rc, o.opacity);
  }
}

void deferred_materialize(Bitmap& b) {
  // Allocated first: a NoMemoryError leaves `b` deferred.
  std::vector<uint8_t> px;
  const size_t n = static_cast<size_t>(b.width) * b.height * 4;
  pixel_alloc(n, [&] { px.assign(n, 0); });
  std::shared_ptr<DeferredList> L = std::move(b.deferred);
  b.deferred = nullptr;
  b.counter() -= b.bytes();
  b.buffer.swap(px);
  b.counter() += b.bytes();
  if (L && !L->ops.empty())
    deferred_rows(*L, b.height, 0, b);
}

// Whether every pixel of the rect is opaque, so a full-opacity blt of it
// replaces what lies beneath.
static bool rect_opaque(const Bitmap& s, int sx, int sy, int w, int h) {
  if (s.deferred)
    return false;
  if (s.indexed()) {
    for (int y = sy; y < sy + h; ++y)
      for (int x = sx; x < sx + w; ++x)
        if (s.pal()[s.px()[static_cast<size_t>(y) * s.width + x] * 4u + 3] !=
            255)
          return false;
    return true;
  }
  if (pixel_size(s.format) < 4)
    return true;
  for (int y = sy; y < sy + h; ++y)
    for (int x = sx; x < sx + w; ++x)
      if (s.buffer[(static_cast<size_t>(y) * s.width + x) * 4 + 3] != 255)
        return false;
  return true;
}

// The alpha of source pixel (x, y); a deferred source's is unknown, so it
// answers `unknown`.
static int src_alpha(const Bitmap& s, int x, int y, int unknown) {
  if (s.deferred)
    return unknown;
  if (s.indexed())
    return s.pal()[s.px()[static_cast<size_t>(y) * s.width + x] * 4u + 3];
  if (pixel_size(s.format) < 4)
    return 255;
  return s.buffer[(static_cast<size_t>(y) * s.width + x) * 4 + 3];
}

// Whether earlier blt `e`, inside full-opacity blt `o`, has no pixel left that
// `o` does not overwrite: every pixel e changes is opaque in o.
static bool blt_hidden(const DeferredList& L,
                       const DeferredOp& e,
                       const DeferredOp& o) {
  // A tone view's alphas are its base's: a tone keeps alpha.
  const Bitmap& es = *L.srcs[e.src].bmp;
  const Bitmap& os = *L.srcs[o.src].bmp;
  for (int y = 0; y < e.h; ++y) {
    for (int x = 0; x < e.w; ++x) {
      if (src_alpha(es, e.sx + x, e.sy + y, 255) * e.opacity / 255 <= 0)
        continue;
      if (src_alpha(os, o.sx + (e.dx - o.dx) + x, o.sy + (e.dy - o.dy) + y,
                    0) != 255)
        return false;
    }
  }
  return true;
}

// Drop the earlier draws inside a new one that it replaces: all of them for a
// copy, a fill or an opaque blt, and for any other full-opacity blt those
// whose every changed pixel it overwrites.
static void deferred_cover(DeferredList& L,
                           const DeferredOp& o,
                           bool opaque,
                           int height) {
  if (L.ops.empty() || o.kind == kDeferredStretch || o.kind == kDeferredText ||
      o.kind == kDeferredGrid || (o.kind == kDeferredBlt && o.opacity < 255))
    return;
  const auto cover = [&](uint16_t i) {
    DeferredOp& e = L.ops[i];
    if (e.kind != kDeferredDead && e.dx >= o.dx && e.dy >= o.dy &&
        e.dx + e.w <= o.dx + o.w && e.dy + e.h <= o.dy + o.h &&
        (opaque || (e.kind == kDeferredBlt && blt_hidden(L, e, o)))) {
      e.kind = kDeferredDead;
      ++L.dead;
    }
  };
  if (L.band_ends.empty()) {
    for (size_t i = 0; i < L.ops.size(); ++i)
      cover(static_cast<uint16_t>(i));
    return;
  }
  for (int b = o.dy / kDeferredBand; b <= (o.dy + o.h - 1) / kDeferredBand;
       ++b) {
    uint16_t i;
    for (BandIter it(L, b); it.next(i);)
      cover(i);
  }
}

// Rebuild the list without its dropped draws once they are the majority.
static void deferred_compact(DeferredList& L, int height, bool full = false) {
  if (full ? L.dead == 0 : (L.dead < 8 || L.dead * 2 < L.ops.size()))
    return;
  DeferredOps live;
  std::vector<int> remap(L.srcs.size(), -1);
  std::vector<DeferredSrc> srcs;
  std::vector<std::array<int16_t, 8>> stretches;
  std::vector<DeferredText> texts;
  std::vector<uint8_t> masks;
  uint32_t last_mask = UINT32_MAX;
  size_t last_n = 0;
  std::vector<std::shared_ptr<const DeferredGrid>> grids;
  for (size_t k = 0; k < L.ops.size(); ++k) {
    DeferredOp e = L.ops[k];
    if (e.kind == kDeferredDead)
      continue;
    if (e.kind == kDeferredStretch) {
      stretches.push_back(L.stretches[e.sx]);
      e.sx = static_cast<uint16_t>(stretches.size() - 1);
    }
    if (e.kind == kDeferredText) {
      DeferredText t = L.texts[e.sx];
      t.str = deferred_text_mask(masks, L.masks.data() + t.str, t.len,
                                 last_mask, last_n);
      last_mask = t.str;
      last_n = t.len;
      texts.push_back(t);
      e.sx = static_cast<uint16_t>(texts.size() - 1);
    }
    if (e.kind == kDeferredGrid) {
      grids.push_back(std::move(L.grids[e.sx]));
      e.sx = static_cast<uint16_t>(grids.size() - 1);
    }
    if (e.kind != kDeferredFill && e.kind != kDeferredText &&
        e.kind != kDeferredGrid) {
      if (remap[e.src] < 0) {
        remap[e.src] = static_cast<int>(srcs.size());
        srcs.push_back(L.srcs[e.src]);
      }
      e.src = static_cast<uint16_t>(remap[e.src]);
    }
    live.push_back(e);
  }
  L.ops.swap(live);
  L.srcs.swap(srcs);
  L.stretches.swap(stretches);
  L.texts.swap(texts);
  L.masks.swap(masks);
  L.last_mask = last_mask;
  L.last_mask_n = last_n;
  L.grids.swap(grids);
  L.dead = 0;
  std::vector<BandEnds>().swap(L.band_ends);
  std::vector<BandLink>().swap(L.band_links);
  L.index_off = false;
  if (!L.ops.empty())
    deferred_index(L, 0, height);
}

// Append a recorded draw; a list that stays full afterwards is materialized,
// draw included.
static bool deferred_push(Bitmap& b, DeferredOp o, bool opaque) {
  DeferredList& L = deferred_edit(b);
  deferred_cover(L, o, opaque, b.height);
  L.ops.push_back(o);
  deferred_index(L, static_cast<uint16_t>(L.ops.size() - 1), b.height);
  deferred_compact(L, b.height);
  if (L.ops.size() >= kDeferredMaxOps)
    deferred_compact(L, b.height, /* full = */ true);
  if (L.ops.size() >= kDeferredMaxOps) {
    std::fprintf(stderr,
                 "[RGSS] deferred %dx%d bitmap reached %zu draws; keeping its "
                 "pixels until it is next cleared\n",
                 static_cast<int>(b.width), static_cast<int>(b.height),
                 L.ops.size());
    deferred_materialize(b);
  }
  return true;
}

// The source slot for a draw from `s` of the clipped rect (sx, sy, w, h); a
// copied source moves the rect to its own origin.
static uint16_t deferred_source(DeferredList& L,
                                const std::shared_ptr<Bitmap>& s,
                                mrb_int& sx,
                                mrb_int& sy,
                                mrb_int w,
                                mrb_int h) {
  const std::shared_ptr<ToneView>* view = s->tone_view();
  if (s->deferred || s->decoded_from_source || view) {
    const DeferredSrc want = view ? DeferredSrc{(*view)->base, nullptr, *view}
                                  : DeferredSrc{s, s->deferred, nullptr};
    for (size_t i = L.srcs.size(); i-- > 0;)
      if (L.srcs[i].bmp == want.bmp && L.srcs[i].list == want.list &&
          L.srcs[i].view == want.view)
        return static_cast<uint16_t>(i);
    L.srcs.push_back(want);
    return static_cast<uint16_t>(L.srcs.size() - 1);
  }
  auto part = std::make_shared<Bitmap>(w, h, s->format);
  if (s->indexed())
    part->palette.assign(s->pal(), s->pal() + 256 * 4);
  part->direct_format = s->direct_format;
  part->counter() += part->palette.size();
  const unsigned bpp = pixel_size(s->format);
  for (mrb_int y = 0; y < h; ++y)
    std::memcpy(part->buffer.data() + static_cast<size_t>(y) * w * bpp,
                s->px() + (static_cast<size_t>(sy + y) * s->width + sx) * bpp,
                static_cast<size_t>(w) * bpp);
  sx = 0;
  sy = 0;
  L.srcs.push_back(DeferredSrc{std::move(part), nullptr, nullptr});
  return static_cast<uint16_t>(L.srcs.size() - 1);
}

// Record a blt (or, with `copy`, a copy_blt) of src's `rc` at (x, y) into the
// deferred `dst`. Returns false when the draw has to be made on the pixels
// instead: a bitmap drawn into itself.
bool deferred_record(Bitmap& dst,
                     const std::shared_ptr<Bitmap>& src,
                     mrb_int x,
                     mrb_int y,
                     const Rect& rc,
                     int opacity,
                     bool copy) {
  if (src.get() == &dst)
    return false;
  mrb_int sx = rc.x, sy = rc.y, w = rc.width, h = rc.height;
  if (w <= 0 || h <= 0)
    return true;
  clip_blit(dst, *src, x, y, sx, sy, w, h);
  if (w <= 0 || h <= 0 || (!copy && opacity <= 0))
    return true;
  // A deferred source must not draw from another deferred bitmap itself.
  if (src->deferred) {
    for (const DeferredSrc& d : src->deferred->srcs)
      if (d.list) {
        deferred_materialize(*src);
        break;
      }
  }
  const bool opaque =
      copy || (opacity >= 255 && rect_opaque(*src, sx, sy, w, h));
  DeferredList& L = deferred_edit(dst);
  const uint16_t slot = deferred_source(L, src, sx, sy, w, h);
  DeferredOp o{static_cast<int16_t>(x),
               static_cast<int16_t>(y),
               static_cast<uint16_t>(sx),
               static_cast<uint16_t>(sy),
               static_cast<uint16_t>(w),
               static_cast<uint16_t>(h),
               slot,
               static_cast<uint8_t>(opacity),
               copy ? kDeferredCopy : kDeferredBlt};
  return deferred_push(dst, o, opaque);
}

void fill_pixels(Bitmap& b,
                 mrb_int x,
                 mrb_int y,
                 mrb_int w,
                 mrb_int h,
                 const Color& c) {
  if (!b.deferred && x <= 0 && y <= 0 && x + w >= b.width && y + h >= b.height)
    deferred_begin(b);
  if (b.deferred) {
    // bmp_put's own clip, applied up front.
    const mrb_int x0 = std::max<mrb_int>(x, 0), y0 = std::max<mrb_int>(y, 0);
    const mrb_int x1 = std::min<mrb_int>(x + w, b.width);
    const mrb_int y1 = std::min<mrb_int>(y + h, b.height);
    if (x0 >= x1 || y0 >= y1)
      return;
    // The bytes bmp_put stores.
    const uint16_t bg = static_cast<uint16_t>(static_cast<uint8_t>(c.red) << 8 |
                                              static_cast<uint8_t>(c.green));
    const uint16_t ba = static_cast<uint16_t>(
        static_cast<uint8_t>(c.blue) << 8 | static_cast<uint8_t>(c.alpha));
    DeferredOp o{static_cast<int16_t>(x0),
                 static_cast<int16_t>(y0),
                 bg,
                 ba,
                 static_cast<uint16_t>(x1 - x0),
                 static_cast<uint16_t>(y1 - y0),
                 0,
                 0,
                 kDeferredFill};
    deferred_push(b, o, true);
    return;
  }
  fill_put(b, x, y, w, h, c);
}

// Record a stretch_blt of src's `sr` over `dr` into the deferred `dst`, as
// deferred_record does a blt.
bool deferred_stretch(Bitmap& dst,
                      const std::shared_ptr<Bitmap>& src,
                      const Rect& dr,
                      const Rect& sr,
                      int opacity) {
  if (src.get() == &dst)
    return false;
  const mrb_int x0 = std::max<mrb_int>(dr.x, 0),
                y0 = std::max<mrb_int>(dr.y, 0);
  const mrb_int x1 = std::min<mrb_int>(dr.x + dr.width, dst.width);
  const mrb_int y1 = std::min<mrb_int>(dr.y + dr.height, dst.height);
  if (opacity <= 0 || x0 >= x1 || y0 >= y1)
    return true;
  settle_for_access(*src);
  std::array<int32_t, 8> r{
      static_cast<int32_t>(dr.x),     static_cast<int32_t>(dr.y),
      static_cast<int32_t>(dr.width), static_cast<int32_t>(dr.height),
      static_cast<int32_t>(sr.x),     static_cast<int32_t>(sr.y),
      static_cast<int32_t>(sr.width), static_cast<int32_t>(sr.height)};
  for (const int32_t v : r)
    if (v < INT16_MIN || v > INT16_MAX)
      return false;
  DeferredList& L = deferred_edit(dst);
  uint16_t slot;
  if (src->decoded_from_source || src->tone_view()) {
    mrb_int sx = 0, sy = 0;
    slot = deferred_source(L, src, sx, sy, 0, 0);
  } else {
    // Only the part of `sr` inside the source is ever read.
    mrb_int ix = std::max<mrb_int>(sr.x, 0), iy = std::max<mrb_int>(sr.y, 0);
    const mrb_int iw = std::min<mrb_int>(sr.x + sr.width, src->width) - ix;
    const mrb_int ih = std::min<mrb_int>(sr.y + sr.height, src->height) - iy;
    if (iw <= 0 || ih <= 0)
      return true;
    r[4] -= static_cast<int32_t>(ix);
    r[5] -= static_cast<int32_t>(iy);
    slot = deferred_source(L, src, ix, iy, iw, ih);
  }
  std::array<int16_t, 8> r16;
  std::copy(r.begin(), r.end(), r16.begin());
  L.stretches.push_back(r16);
  DeferredOp o{static_cast<int16_t>(x0),
               static_cast<int16_t>(y0),
               static_cast<uint16_t>(L.stretches.size() - 1),
               0,
               static_cast<uint16_t>(x1 - x0),
               static_cast<uint16_t>(y1 - y0),
               slot,
               static_cast<uint8_t>(opacity),
               kDeferredStretch};
  return deferred_push(dst, o, false);
}

// The chipset a recorded grid reads: a decoded image as it is, anything else
// as a copy, as deferred_source keeps a blt's source.
static std::shared_ptr<Bitmap> grid_chipset(const std::shared_ptr<Bitmap>& s) {
  if (s->decoded_from_source && !s->deferred)
    return s;
  settle_for_access(*s);
  auto c = std::make_shared<Bitmap>(s->width, s->height, s->format);
  if (s->indexed())
    c->palette.assign(s->pal(), s->pal() + 256 * 4);
  c->direct_format = s->direct_format;
  c->counter() += c->palette.size();
  std::memcpy(
      c->buffer.data(), s->px(),
      static_cast<size_t>(s->width) * s->height * pixel_size(s->format));
  return c;
}

// Bitmap#tile_grid(chipset, cells, ox, oy, abf, cf, upper) -- an RPG2000 map
// layer in one draw. `cells` is a cols x rows x 3 Table of tile ids: cell
// (x, y) is drawn at (x * 16 - ox, y * 16 - oy) from `chipset`, as
// Game::ChipsetLayout.quads(id, abf, cf) lays it out, planes 0 then 1 unless
// `upper`, plane 2 if it is. -32768 draws nothing. A deferred bitmap records
// it as one draw over a copy of those planes instead of a draw per chip.
mrb_value bmp_tile_grid(mrb_state* M, V self) {
  void* src;
  V cells_v;
  mrb_int ox, oy, abf, cf;
  mrb_bool upper;
  mrb_get_args(M, "doiiiib", &src, &DataType<Bitmap>::data_type, &cells_v, &ox,
               &oy, &abf, &cf, &upper);
  Bitmap& dst = bmp_raw(M, self);
  const std::shared_ptr<Bitmap>& sb = bmp_require_shared(M, src);
  const Table& t = DataType<Table>::get(M, cells_v);
  if (t.zsize != 3)
    mrb_raise(M,
              mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                                     MRB_SYM(RGSSError)),
              "tile_grid: cells must be a Table of 3 planes");
  auto g = std::make_shared<DeferredGrid>();
  g->cols = t.xsize;
  g->rows = t.ysize;
  g->ox = static_cast<int>(ox);
  g->oy = static_cast<int>(oy);
  g->abf = static_cast<int>(abf);
  g->cf = static_cast<int>(cf);
  g->planes = upper ? 1 : 2;
  const size_t n = static_cast<size_t>(t.xsize) * t.ysize;
  const auto first = t.data.begin() + (upper ? 2 * n : 0);
  g->ids.assign(first, first + g->planes * n);
  dst.dirty = true;
  const mrb_int x0 = std::max<mrb_int>(-ox, 0), y0 = std::max<mrb_int>(-oy, 0);
  const mrb_int x1 = std::min<mrb_int>(g->cols * kChip - ox, dst.width);
  const mrb_int y1 = std::min<mrb_int>(g->rows * kChip - oy, dst.height);
  if (x0 >= x1 || y0 >= y1 ||
      std::all_of(g->ids.begin(), g->ids.end(),
                  [](int16_t id) { return id == kTileNone; }))
    return self;
  if (dst.deferred && sb.get() != &dst) {
    g->chipset = grid_chipset(sb);
    DeferredList& L = deferred_edit(dst);
    L.grids.push_back(std::move(g));
    DeferredOp o{static_cast<int16_t>(x0),
                 static_cast<int16_t>(y0),
                 static_cast<uint16_t>(L.grids.size() - 1),
                 0,
                 static_cast<uint16_t>(x1 - x0),
                 static_cast<uint16_t>(y1 - y0),
                 0,
                 255,
                 kDeferredGrid};
    deferred_push(dst, o, false);
    return self;
  }
  Bitmap& d = bmp_self(M, self);
  settle_for_access(*sb);
  g->chipset = sb;
  grid_rows(d, 0, *g, static_cast<int>(y0), static_cast<int>(y1));
  return self;
}

// Bitmap#_defer(on = true): drop the pixels and record later draws (see
// DEFERRED_BITMAP); _defer(false) turns a deferred bitmap back into the pixels
// it shows.
mrb_value bmp_defer(mrb_state* M, V self) {
  mrb_bool on = true;
  mrb_get_args(M, "|b", &on);
  Bitmap& b = bmp_raw(M, self);
  b.wants_defer = on;
  if (!on) {
    settle_for_access(b);
    return self;
  }
  if (!deferred_begin(b) && !b.lazy) {
    promote_to_direct(b, /* keep = */ false);
    std::fill(b.buffer.begin(), b.buffer.end(), 0);
  }
  b.dirty = true;
  return self;
}

// Bitmap#_changed_rows: [y0, y1), the rows Graphics.update would redraw now
// (BAND_SIG); it takes the look, as that sweep does. For tests.
mrb_value bmp_changed_rows(mrb_state* M, V self) {
  Bitmap& b = bmp_raw(M, self);
  bitmap_changed_rows(b);
  b.chg_known = false;
  mrb_value out = mrb_ary_new_capa(M, 2);
  mrb_ary_push(M, out, mrb_int_value(M, b.chg_y0));
  mrb_ary_push(M, out, mrb_int_value(M, b.chg_y1));
  return out;
}

// Bitmap#_pack: a deferred bitmap whose draws are done (a window's skin or
// contents) gives back the slack its lists grew (PACK_LIST). Later draws grow
// them again.
mrb_value bmp_pack(mrb_state* M, V self) {
  Bitmap& b = bmp_raw(M, self);
  if (b.deferred && b.deferred.use_count() == 1)
    b.deferred->shrink();
  return self;
}

// Copy src_rect from `src` into dest_rect of self, scaling with nearest
// neighbour sampling. Mirrors RGSS's Bitmap#stretch_blt and is used to stretch
// the small windowskin pieces (32x32 background, 16x8/8x16 border edges) over
// an arbitrarily sized window.
mrb_value bmp_stretch_blt_body(mrb_state* M,
                               mrb_value self,
                               mrb_value drect_v,
                               void* src,
                               mrb_value srect_v,
                               mrb_value opacity_value,
                               mrb_bool opacity_given);

mrb_value bmp_stretch_blt(mrb_state* M, V self) {
  V drect_v, srect_v;
  void* src;
  mrb_int opacity = 255;
  mrb_get_args(M, "odo|i", &drect_v, &src, &DataType<Bitmap>::data_type,
               &srect_v, &opacity);
  return bmp_stretch_blt_body(M, self, drect_v, src, srect_v,
                              mrb_int_value(M, opacity), mrb_get_argc(M) == 4);
}

// stretch_pixels onto a bitmap that already holds direct pixels
// (stretch_blt.hxx).
static void stretch_pixels_direct(Bitmap& dst,
                                  mrb_int dst_h,
                                  mrb_int y_off,
                                  const Bitmap& sb,
                                  const Rect& dr,
                                  const Rect& sr,
                                  int opacity) {
  const bool indexed = sb.indexed();
  const rgss::stretch::Source src{
      indexed ? sb.px() : sb.buffer.data(), indexed ? sb.pal() : nullptr,
      sb.width, sb.height, indexed ? 1u : pixel_size(sb.format)};
  const rgss::stretch::Target out{dst.buffer.data(), dst.width, dst.height,
                                  pixel_size(dst.format)};
  // In range: stretch_pixels checked (rgss::stretch::fits).
  const auto n = [](mrb_int v) { return static_cast<int32_t>(v); };
  rgss::stretch::stretch_direct(out, n(dst_h), n(y_off), src, n(dr.x), n(dr.y),
                                n(dr.width), n(dr.height), n(sr.x), n(sr.y),
                                n(sr.width), n(sr.height), opacity);
}

// #stretch_blt's pixel work for the rows of `dr` that land on rows
// [y_off, y_off + dst.height) of a bitmap `dst_h` rows tall: the whole of
// `dst` when y_off is 0 and dst_h is its height.
static void stretch_pixels(Bitmap& dst,
                           mrb_int dst_h,
                           mrb_int y_off,
                           const Bitmap& sb,
                           const Rect& dr,
                           const Rect& sr,
                           int opacity) {
  // STRETCH_FAST: a deferred picture replays this on every Graphics.update,
  // and per pixel bmp_put's checks and its double arithmetic (soft-float on
  // the Wio) cost more than the copy. Same pixels as the loop below.
  if (!dst.deferred && !dst.lazy && !dst.indexed() &&
      rgss::stretch::fits({dst_h, y_off, dr.x, dr.y, dr.width, dr.height, sr.x,
                           sr.y, sr.width, sr.height})) {
    stretch_pixels_direct(dst, dst_h, y_off, sb, dr, sr, opacity);
    return;
  }
  for (mrb_int j = 0; j < dr.height; ++j) {
    const mrb_int dy_full = dr.y + j;
    if (dy_full < 0 || dy_full >= dst_h)
      continue;
    const mrb_int dy = dy_full - y_off;
    if (dy < 0 || dy >= dst.height)
      continue;
    const mrb_int sy = sr.y + j * sr.height / dr.height;
    for (mrb_int i = 0; i < dr.width; ++i) {
      const mrb_int dx = dr.x + i;
      if (dx < 0 || dx >= dst.width)
        continue;
      const mrb_int sx = sr.x + i * sr.width / dr.width;
      if (sx < 0 || sy < 0 || sx >= sb.width || sy >= sb.height)
        continue;
      int r, g, bl, a;
      bmp_read(sb, sx, sy, r, g, bl, a);
      const int alpha = a * opacity / 255;
      if (alpha <= 0)
        continue;
      if (alpha >= 255) {
        bmp_put(dst, dx, dy, r, g, bl, 255);
        continue;
      }
      int dr2, dg, db, da;
      bmp_read(dst, dx, dy, dr2, dg, db, da);
      blend_over(dst, dx, dy, r, g, bl, alpha, dr2, dg, db, da);
    }
  }
}

bool deferred_stretch(Bitmap& dst,
                      const std::shared_ptr<Bitmap>& src,
                      const Rect& dr,
                      const Rect& sr,
                      int opacity);

// A non-null `dr_fields` / `sr_fields` stands in for that Rect argument
// (STACK_RECT, bitmap_stretch_blt_rects_direct).
static mrb_value stretch_blt_rects(mrb_state* M,
                                   mrb_value self,
                                   mrb_value drect_v,
                                   const Rect* dr_fields,
                                   void* src,
                                   mrb_value srect_v,
                                   const Rect* sr_fields,
                                   mrb_value opacity_value,
                                   mrb_bool opacity_given) {
  mrb_int opacity = opacity_given ? mrb_as_int(M, opacity_value) : 255;
  Bitmap& dst = bmp_raw(M, self);
  const Rect& dr = dr_fields ? *dr_fields : DataType<Rect>::get(M, drect_v);
  const Rect& sr = sr_fields ? *sr_fields : DataType<Rect>::get(M, srect_v);
  if (opacity < 0)
    opacity = 0;
  if (opacity > 255)
    opacity = 255;
  if (dr.width <= 0 || dr.height <= 0 || sr.width <= 0 || sr.height <= 0)
    return self;
  if (!dst.deferred || !deferred_stretch(dst, bmp_require_shared(M, src), dr,
                                         sr, static_cast<int>(opacity))) {
    Bitmap& d = bmp_self(M, self);
    stretch_pixels(d, d.height, 0, bmp_require(M, src), dr, sr,
                   static_cast<int>(opacity));
  }
  dst.dirty = true;
  return self;
}

mrb_value bmp_stretch_blt_body(mrb_state* M,
                               mrb_value self,
                               mrb_value drect_v,
                               void* src,
                               mrb_value srect_v,
                               mrb_value opacity_value,
                               mrb_bool opacity_given) {
  return stretch_blt_rects(M, self, drect_v, nullptr, src, srect_v, nullptr,
                           opacity_value, opacity_given);
}

// RGSS-adjacent Bitmap#mosaic_blt(src, block_size): copy `src` into this
// bitmap, same size, resampled into `block_size`x`block_size` pixel blocks
// (nearest-neighbour, one sample per block) -- the Erase/Show Screen Mosaic
// styles' per-frame resample.
//
// This is a native pass, not a Ruby one, because RPG2000's own Mosaic
// dissolves the *whole* screen every frame: a get_pixel/set_pixel loop over
// 76800 pixels in Ruby is far too slow to run once per frame, let alone once
// per block-size step across a 41-frame transition (see docs/TODO.md's
// "Screen effects" entry).
//
// Ported from a reference implementation's mosaic-transition case, not
// independently confirmed against genuine RPG_RT under wine: each output
// pixel samples the pixel nearest the centre of its `block_size`x`block_size`
// block -- `off = block_size / 2`, `src = clamp(((pos + off) / block_size) *
// block_size - off, 0, len - 1)` on each axis -- rather than a block average,
// which is why a 1px block is the identity (`off` is 0, `src == pos`). RPG_RT
// also nudges the sampling window by a small per-frame random offset (its own
// `mosaic_random_offset`, resized and filled once per transition from
// `Rand::GetRandomNumber(0, i)`); this port omits that jitter, sampling the
// same block centre deterministically every time, which keeps the geometry
// (`Game::Transition#mosaic_block_size`, mruby-rpg2k/mrblib/game.rb) pure and
// unit-testable without threading RNG state through it -- the same kind of
// reasoned simplification the random-blocks Down/Up bias and the cross
// combine/division quadrant motion already are elsewhere in that class.
mrb_value bmp_mosaic_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_self(M, self);
  V src_v;
  mrb_int size;
  mrb_get_args(M, "oi", &src_v, &size);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);

  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "mosaic_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }
  const int32_t blk = size < 1 ? 1 : static_cast<int32_t>(size);
  const int32_t off = blk / 2;
  // The pixel nearest the centre of the block `pos` falls in, clamped onto
  // the bitmap -- see the port note above for the RPG_RT jitter this omits.
  auto block_centre = [&](int32_t pos, int32_t len) {
    return std::clamp<int32_t>(((pos + off) / blk) * blk - off, 0, len - 1);
  };
  for (int32_t y = 0; y < src.height; ++y) {
    const int32_t sy = block_centre(y, src.height);
    for (int32_t x = 0; x < src.width; ++x) {
      const int32_t sx = block_centre(x, src.width);
      int r, g, bl, a;
      bmp_read(src, sx, sy, r, g, bl, a);
      bmp_put(dst, x, y, r, g, bl, a);
    }
  }
  dst.dirty = true;
  return self;
}

// RGSS-adjacent Bitmap#wave_blt(src, depth, phase): blit `src` into this
// bitmap, same size, each scanline displaced horizontally by a sine wave --
// the Erase/Show Screen Wave styles' per-frame resample. Pixels a shifted row
// no longer covers are left as whatever is already in `self` (the caller
// fills black first, matching RPG_RT drawing the wave over a cleared frame).
//
// Ported from a reference implementation's wave-blit routine, not
// independently confirmed against genuine RPG_RT under wine, as called from
// its wave-transition case with no scale (`zoom_x = zoom_y = 1`): row `y`'s
// offset is `trunc(2 * depth * sin(phase + y * 2*pi / 32))`, `depth`/`phase`
// supplied per frame by `Game::Transition#wave_params`
// (mruby-rpg2k/mrblib/game.rb), itself the same `p * 5 * pi / tf_off + pi`
// ramp that reference implementation's own transition code computes.
mrb_value bmp_wave_blt(mrb_state* M, V self) {
  Bitmap& dst = bmp_self(M, self);
  V src_v;
  mrb_int depth;
  mrb_value phase_v;
  mrb_get_args(M, "oio", &src_v, &depth, &phase_v);
  const double phase = rgss::fraction_arg(M, phase_v);
  Bitmap& src = DataType<Bitmap>::get(M, src_v);

  if (src.width != dst.width || src.height != dst.height) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    RClass* err = mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError));
    mrb_raisef(M, err, "wave_blt: size mismatch (self %dx%d, src %dx%d)",
               dst.width, dst.height, src.width, src.height);
  }

  constexpr rgss::Real two_pi = static_cast<rgss::Real>(2) *
                                static_cast<rgss::Real>(3.14159265358979323846);
  for (int32_t y = 0; y < src.height; ++y) {
    const rgss::Real sy =
        static_cast<rgss::Real>(y) * two_pi / static_cast<rgss::Real>(32);
    const int32_t offset = static_cast<int32_t>(
        static_cast<rgss::Real>(2) * static_cast<rgss::Real>(depth) *
        std::sin(static_cast<rgss::Real>(phase) + sy));
    for (int32_t x = 0; x < src.width; ++x) {
      const int32_t dx = x + offset;
      if (dx < 0 || dx >= dst.width)
        continue;
      int r, g, bl, a;
      bmp_read(src, x, y, r, g, bl, a);
      if (a <= 0)
        continue;
      if (a >= 255) {
        bmp_put(dst, dx, y, r, g, bl, 255);
        continue;
      }
      int dr, dg, db, da;
      bmp_read(dst, dx, y, dr, dg, db, da);
      blend_over(dst, dx, y, r, g, bl, a, dr, dg, db, da);
    }
  }
  dst.dirty = true;
  return self;
}

auto find_char = [](char32_t c, const auto* g, unsigned g_len) -> const auto* {
  auto i = std::lower_bound(g, g + g_len, c, [](const auto& e, char32_t v) {
    return e.codepoint < v;
  });
  if (i == (g + g_len))
    return static_cast<decltype(i)>(nullptr);
  if (i->codepoint != c)
    return static_cast<decltype(i)>(nullptr);
  return i;
};

// The JIS0208 GOTHIC face is 165,624 bytes flash (real
// measurement) -- by far the single largest piece of static data
// mruby-rgss carries, and RGSS_SHINONOME_GOTHIC_SD_PATH (a no-op unless
// defined) moves it to the SD card instead: gen_shinonome_data.rb's own
// SHINONOME_GOTHIC_SD_FILE writes the same sorted (codepoint, bitmap) pairs
// find_char above already binary-searches, as flat packed binary, to a file
// this reads back with plain std::fopen/fseek/fread -- the same file API
// bmp_init_file already uses for every game asset, on every target
// including wio, so this needs no new HAL. Unlike mruby-rpg2k's compiled
// Ruby (an earlier attempt, abandoned once RAM-scaling made it
// impractical), a glyph bitmap is raw data with a fixed, tiny per-entry
// size -- no mrb_load_irep_buf, no interpreter IREP overhead, no cost that
// scales with how much of the face is "loaded": binary search touches
// O(log n) records, and a small fixed-size cache (shinonome_sd::Cache below)
// keeps every glyph a session actually draws resident after its first,
// one-time SD read, so a dialogue box that reuses the same few hundred
// kanji over and over reads the card once per glyph, not once per frame.
#ifdef RGSS_SHINONOME_GOTHIC_SD_PATH
namespace shinonome_sd {

using GothicChar = shinonome::Char<shinonome::HEIGHT>;
// Mirrors shinonome.hxx's own std::array<uint32_t, PIXELS/32 + ...> sizing
// for Char::data exactly, so a record here is byte-for-byte the same shape
// gen_shinonome_data.rb's SHINONOME_GOTHIC_SD_FILE writer emits.
constexpr unsigned GOTHIC_WORDS =
    GothicChar::PIXELS / 32 + ((GothicChar::PIXELS % 32) > 0 ? 1 : 0);

// Fixed-size, direct-mapped cache: CAPACITY slots, replaced round-robin as
// new glyphs are looked up. Not an LRU (no per-access bookkeeping) -- with
// a few dozen distinct kanji in an ordinary dialogue box, a round-robin
// still keeps the working set resident far more often than it evicts it,
// and costs nothing to maintain per lookup. 64, not a rounder-looking 256:
// each slot is sizeof(GothicChar) (24 bytes) of static BSS, and a real
// relink at 256 slots overflowed the
// board's 192 KB RAM budget by 248 bytes -- this board has none to spare
// for a cache size picked without checking.
struct Cache {
  static constexpr unsigned CAPACITY = 64;
  std::array<GothicChar, CAPACITY> slots{};
  unsigned next = 0;
  std::FILE* fp = nullptr;
  bool tried_open = false;
  uint32_t count = 0;

  Cache() {
    for (auto& s : slots)
      s.codepoint = 0xffffffffu;  // never a real Unicode codepoint
  }

  // A code point the face does not have, remembered: every half-width
  // character is looked up here before the built-in tables, so without this
  // each one drawn is a whole binary search on the card.
  static constexpr unsigned MISSES = 16;
  std::array<char32_t, MISSES> misses{};
  unsigned next_miss = 0;

  static bool read_u32le(std::FILE* f, uint32_t& out) {
    uint8_t b[4];
    if (std::fread(b, 1, 4, f) != 4)
      return false;
    out = static_cast<uint32_t>(b[0]) | (static_cast<uint32_t>(b[1]) << 8) |
          (static_cast<uint32_t>(b[2]) << 16) |
          (static_cast<uint32_t>(b[3]) << 24);
    return true;
  }

  // A failed read is not "the face lacks it": say so, and cache nothing.
  bool read_failed(long record) {
    std::fprintf(stderr, "[RGSS] %s: read failed at record %ld\n",
                 RGSS_SHINONOME_GOTHIC_SD_PATH, record);
    std::clearerr(fp);
    return false;
  }

  bool ensure_open() {
    if (tried_open)
      return fp != nullptr;
    tried_open = true;
    fp = std::fopen(RGSS_SHINONOME_GOTHIC_SD_PATH, "rb");
    if (!fp) {
      std::fprintf(stderr, "[RGSS] %s: cannot open; kanji are not drawn\n",
                   RGSS_SHINONOME_GOTHIC_SD_PATH);
      return false;
    }
    // Unbuffered: FatFs keeps the file's current sector already, and a stdio
    // buffer would refill 1 KB on every probe of the binary search below.
    std::setvbuf(fp, nullptr, _IONBF, 0);
    if (!read_u32le(fp, count))
      return read_failed(-1);
    misses.fill(0xffffffffu);
    return true;
  }

  const GothicChar* find(char32_t c) {
    for (const auto& s : slots)
      if (s.codepoint == c)
        return &s;

    if (!ensure_open())
      return nullptr;
    for (const char32_t m : misses)
      if (m == c)
        return nullptr;

    constexpr long kRecordSize = 4 + GOTHIC_WORDS * 4;
    long lo = 0, hi = static_cast<long>(count);
    while (lo < hi) {
      const long mid = lo + (hi - lo) / 2;
      uint32_t cp = 0;
      if (std::fseek(fp, 4 + mid * kRecordSize, SEEK_SET) != 0 ||
          !read_u32le(fp, cp)) {
        read_failed(mid);
        return nullptr;
      }
      if (cp == c) {
        uint8_t b[GOTHIC_WORDS * 4];
        if (std::fread(b, 1, sizeof(b), fp) != sizeof(b)) {
          read_failed(mid);
          return nullptr;
        }
        GothicChar glyph;
        glyph.codepoint = c;
        for (unsigned i = 0; i < GOTHIC_WORDS; ++i)
          glyph.data[i] = static_cast<uint32_t>(b[i * 4]) |
                          (static_cast<uint32_t>(b[i * 4 + 1]) << 8) |
                          (static_cast<uint32_t>(b[i * 4 + 2]) << 16) |
                          (static_cast<uint32_t>(b[i * 4 + 3]) << 24);
        GothicChar& slot = slots[next];
        next = (next + 1) % CAPACITY;
        slot = glyph;
        return &slot;
      }
      if (cp < c)
        lo = mid + 1;
      else
        hi = mid;
    }
    misses[next_miss] = c;
    next_miss = (next_miss + 1) % MISSES;
    return nullptr;
  }
};

Cache g_cache;

}  // namespace shinonome_sd
#endif  // RGSS_SHINONOME_GOTHIC_SD_PATH

// Every real call site already reads shinonome::GOTHIC through find_char
// directly; route them all through here instead so the SD fallback above is
// one place, not three. Checks the (possibly now-empty, see
// gen_shinonome_data.rb) compiled-in table first -- a build that never
// defined RGSS_SHINONOME_GOTHIC_SD_PATH behaves exactly as before, and one
// that did but shipped some glyphs in flash anyway (a partial
// SHINONOME_GLYPH_TEXT_FILE allow-list, say) never pays for an SD lookup on
// those.
// CP932_ALIAS: Shift_JIS text decoded as Windows' cp932 gives a few JIS X
// 0208 symbols other code points than the JIS mapping the face is keyed by
// (～ U+FF5E for 〜 U+301C, － U+FF0D for − U+2212, and so on); 0 for the rest.
char32_t jis_alias(char32_t c) {
  switch (c) {
    case 0xFF5E:
      return 0x301C;  // ～ WAVE DASH
    case 0xFF0D:
      return 0x2212;  // － MINUS SIGN
    case 0x2225:
      return 0x2016;  // ∥ DOUBLE VERTICAL LINE
    case 0xFF3C:
      return 0x005C;  // ＼ REVERSE SOLIDUS
    case 0xFFE0:
      return 0x00A2;  // ￠
    case 0xFFE1:
      return 0x00A3;  // ￡
    case 0xFFE2:
      return 0x00AC;  // ￢
    default:
      return 0;
  }
}

const shinonome::Char<shinonome::HEIGHT>* find_gothic_char(char32_t c) {
  auto* f = find_char(c, shinonome::GOTHIC, shinonome::GOTHIC_LEN);
#ifdef RGSS_SHINONOME_GOTHIC_SD_PATH
  if (!f)
    f = shinonome_sd::g_cache.find(c);
#endif
  if (!f)
    if (const char32_t a = jis_alias(c))
      return find_gothic_char(a);
  return f;
}

// A character no table has is drawn as nothing; say which, once each (up to
// a few dozen, so a stream of them cannot flood the log).
void report_missing_glyph(char32_t c) {
  static std::array<char32_t, 32> seen{};
  static unsigned n = 0;
  if (c < 0x20)
    return;  // control characters have no glyph on purpose
  for (unsigned i = 0; i < n; ++i)
    if (seen[i] == c)
      return;
  if (n < seen.size())
    seen[n++] = c;
  std::fprintf(stderr, "[RGSS] no glyph for U+%04lX\n",
               static_cast<unsigned long>(c));
}

// --- TrueType text rendering -------------------------------------------------
//
// RPG Maker XP/VX projects ship their UI font as a TrueType/OpenType file under
// the game's `Fonts/` folder and select it by family name through RGSS::Font.
// We rasterise those glyphs with stb_truetype so window/menu/title text honours
// the font's pixel size (plus bold/italic/outline/shadow), instead of the
// fixed-size shinonome bitmap font. When no usable font file is found we fall
// back to the shinonome path below, so text always draws.
//
// Compiled out on wio: it has no Fonts/ directory to scan (no
// dirent) and no maker that sets RGSS::Font.default_path, so every face
// lookup there fails and text is always shinonome.

#if !defined(WIO_TERMINAL)
struct TtfFont {
  std::vector<uint8_t> data;
  stbtt_fontinfo info{};
  bool ok = false;
  // Stands in for MS PGothic: narrow kana and signs (pgothic_sixteenths).
  bool pgothic = false;
};

// RGSS._pgothic_widths(on): the fallback font stands in for MS PGothic, which
// RPG Maker XP games draw with and measured their messages in.
static bool g_pgothic_widths = false;

mrb_value rgss_pgothic_widths(mrb_state* M, V) {
  mrb_bool on;
  mrb_get_args(M, "b", &on);
  g_pgothic_widths = on;
  return mrb_nil_value();
}

// Whether a family name asks for a face whose kana are all one em wide.
static bool fixed_width_family(const std::string& name) {
  for (const char* fixed : {"MS Gothic", "MS Mincho", "ＭＳ ゴシック",
                            "ＭＳ 明朝", "ＭＳゴシック", "ＭＳ明朝"})
    if (name == fixed)
      return true;
  return false;
}

// Lowercased, alphanumeric-only copy of a font name, so a family such as
// "VL Gothic" leniently matches a file like "VL-Gothic-Regular.ttf".
std::string font_key(std::string_view s) {
  std::string r;
  for (const unsigned char c : s)
    if (std::isalnum(c))
      r.push_back(static_cast<char>(std::tolower(c)));
  return r;
}

bool has_font_ext(const std::string& name) {
  if (name.size() < 4)
    return false;
  std::string ext = name.substr(name.size() - 4);
  for (char& c : ext)
    c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return ext == ".ttf" || ext == ".otf" || ext == ".ttc";
}

// Value of a String constant on Object (GAME_DIR / RTP_DIR), or "" when it is
// unset or not a String.
std::string object_const_str(mrb_state* M, const char* name) {
  const mrb_sym sym = mrb_intern_cstr(M, name);
  const V obj = mrb_obj_value(M->object_class);
  if (!mrb_const_defined(M, obj, sym))
    return std::string();
  const V v = mrb_const_get(M, obj, sym);
  if (!mrb_string_p(v))
    return std::string();
  return std::string(RSTRING_PTR(v), RSTRING_LEN(v));
}

std::shared_ptr<TtfFont> load_ttf(const std::string& path) {
  auto f = std::make_shared<TtfFont>();
  std::FILE* fp = std::fopen(path.c_str(), "rb");
  if (!fp)
    return f;
  std::fseek(fp, 0, SEEK_END);
  const long sz = std::ftell(fp);
  std::fseek(fp, 0, SEEK_SET);
  if (sz > 0) {
    f->data.resize(static_cast<size_t>(sz));
    if (std::fread(f->data.data(), 1, static_cast<size_t>(sz), fp) ==
        static_cast<size_t>(sz)) {
      const int off = stbtt_GetFontOffsetForIndex(f->data.data(), 0);
      if (off >= 0 && stbtt_InitFont(&f->info, f->data.data(), off))
        f->ok = true;
    }
  }
  std::fclose(fp);
  if (!f->ok) {
    const std::string msg = "[RGSS] failed to load font file: " + path;
    log_bridge_write_stderr(msg.c_str());
  }
  return f;
}

// First font file under the GAME_DIR/RTP_DIR `Fonts/` folders. With a `name`
// given, prefer an exact (lenient) family match, then a partial one, else the
// first font file found. Returns "" when no font file exists.
std::string find_font_path(mrb_state* M, const std::string& name) {
  const std::string roots[] = {object_const_str(M, "GAME_DIR"),
                               object_const_str(M, "RTP_DIR")};
  const std::string want = font_key(name);
  std::string first_any, partial;
  for (const std::string& root : roots) {
    if (root.empty())
      continue;
    const std::string dir = root + "/Fonts";
    DIR* d = opendir(dir.c_str());
    if (!d)
      continue;
    while (dirent* e = readdir(d)) {
      const std::string fn = e->d_name;
      if (!has_font_ext(fn))
        continue;
      const std::string full = dir + "/" + fn;
      if (first_any.empty())
        first_any = full;
      if (want.empty())
        continue;
      const std::string stem = font_key(fn.substr(0, fn.size() - 4));
      if (stem == want) {
        closedir(d);
        return full;
      }
      if (partial.empty() && stem.find(want) != std::string::npos)
        partial = full;
    }
    closedir(d);
  }
  return partial.empty() ? first_any : partial;
}
#endif  // !defined(WIO_TERMINAL)

// RGSS::Font.default_path, or "" when unset: the font to use for a project that
// ships none of its own. Opt-in per maker rather than automatic, because
// "wrong" differs by maker — RPG Maker XP/VX projects want a real TrueType face
// at the size they asked for (their boot points this at the bundled default
// font, see assets/fonts/README.md), while RPG2000 wants the shinonome bitmap
// font, whose metrics match RPG_RT's MS Gothic and which the render-parity
// comparisons are checked against. RPG2000 therefore leaves this nil.
std::string font_default_path(mrb_state* M) {
  const V rgss_mod = mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS)));
  const mrb_sym font_sym = MRB_SYM(Font);
  // Font is defined in this gem's mrblib, which is always loaded alongside the
  // native half -- but text must draw, not raise, for an embedder that loaded
  // only the C side.
  if (!mrb_const_defined(M, rgss_mod, font_sym))
    return std::string();
  const V font = mrb_const_get(M, rgss_mod, font_sym);
  // Font.default_path is a class-level attr_accessor (mrblib/lib.rb).
  V v = mrb_iv_get(M, font, MRB_IVSYM(default_path));
  if (!mrb_string_p(v))
    return std::string();
  return std::string(RSTRING_PTR(v), RSTRING_LEN(v));
}

// Loaded fonts cached by requested family name (the search roots are fixed for
// a run). A cached entry may hold an unloaded font (ok == false), i.e. "no
// usable font for this name"; that negative result is cached too, so the
// Fonts/ directory is scanned only once per name.
//
// The fallback path is part of the key, not just the name: a game's scripts may
// set Font.default_path (or the boot may set it after the first text has been
// drawn), and the entry cached before that must not outlive it.
#if !defined(WIO_TERMINAL)
std::shared_ptr<TtfFont> ttf_for_name(mrb_state* M, const std::string& name) {
  static std::map<std::string, std::shared_ptr<TtfFont>> cache;
  const std::string fallback = font_default_path(M);
  const bool pgothic = g_pgothic_widths && !fixed_width_family(name);
  const std::string key = name + '\n' + fallback + (pgothic ? "\nP" : "");
  const auto it = cache.find(key);
  if (it != cache.end())
    return it->second;
  std::string path = find_font_path(M, name);
  // Nothing under the project's own Fonts/ — fall back to the shared default.
  if (path.empty())
    path = fallback;
  std::shared_ptr<TtfFont> f =
      path.empty() ? std::make_shared<TtfFont>() : load_ttf(path);
  f->pgothic = pgothic && path == fallback;
  cache[key] = f;
  return f;
}
#endif  // !defined(WIO_TERMINAL)

// The subset of RGSS::Font a draw needs, read once from the bitmap's @font.
struct FontAttr {
#if !defined(WIO_TERMINAL)
  std::shared_ptr<TtfFont> ttf;
#endif
  rgss::Real size = 22;
  bool bold = false, italic = false, outline = true, shadow = false;
  uint8_t color[4] = {0, 0, 0, 255};      // r, g, b, a
  uint8_t out_color[4] = {0, 0, 0, 128};  // r, g, b, a
};

void color_rgba(mrb_state* M, V cv, uint8_t out[4]) {
  if (mrb_nil_p(cv))
    return;
  Color& c = DataType<Color>::get(M, cv);
  out[0] = static_cast<uint8_t>(c.red);
  out[1] = static_cast<uint8_t>(c.green);
  out[2] = static_cast<uint8_t>(c.blue);
  out[3] = static_cast<uint8_t>(c.alpha);
}

FontAttr read_font(mrb_state* M, V self) {
  FontAttr fa;
#if !defined(WIO_TERMINAL)
  std::string name;
#endif
  V fv = mrb_iv_get(M, self, MRB_IVSYM(font));
  // Nothing asked for the bitmap's font yet: Bitmap#font makes it, from
  // Font.default_*.
  if (mrb_nil_p(fv) && mrb_respond_to(M, self, MRB_SYM(font)))
    fv = mrb_funcall_id(M, self, MRB_SYM(font), 0);
  if (!mrb_nil_p(fv)) {
    // Font's attributes are read from their ivars (attr_accessor-backed): an
    // override of a reader is not consulted.
#if !defined(WIO_TERMINAL)
    V nv = mrb_iv_get(M, fv, MRB_IVSYM(name));
    if (mrb_string_p(nv)) {
      name.assign(RSTRING_PTR(nv), RSTRING_LEN(nv));
    } else if (mrb_array_p(nv) && ary_size(nv) > 0 &&
               mrb_string_p(mrb_ary_ref(M, nv, 0))) {
      // RGSS accepts an array of family names; use the first.
      const V n0 = mrb_ary_ref(M, nv, 0);
      name.assign(RSTRING_PTR(n0), RSTRING_LEN(n0));
    }
#endif
    V sv = mrb_iv_get(M, fv, MRB_IVSYM(size));
    if (mrb_fixnum_p(sv))
      fa.size = static_cast<rgss::Real>(mrb_fixnum(sv));
    else if (rgss::num_p(sv))
      fa.size = rgss::num_arg(M, sv);
    V bv = mrb_iv_get(M, fv, MRB_IVSYM(bold));
    fa.bold = mrb_bool(bv);
    V iv = mrb_iv_get(M, fv, MRB_IVSYM(italic));
    fa.italic = mrb_bool(iv);
    V ov = mrb_iv_get(M, fv, MRB_IVSYM(outline));
    fa.outline = mrb_bool(ov);
    V shv = mrb_iv_get(M, fv, MRB_IVSYM(shadow));
    fa.shadow = mrb_bool(shv);
    V cv = mrb_iv_get(M, fv, MRB_IVSYM(color));
    color_rgba(M, cv, fa.color);
    V ocv = mrb_iv_get(M, fv, MRB_IVSYM(out_color));
    color_rgba(M, ocv, fa.out_color);
  }
#if defined(WIO_TERMINAL)
  // A default face asks for the renderer this build left out; drawing it in
  // shinonome instead would hide that.
  if (!font_default_path(M).empty())
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NotImplementedError)),
              "RGSS::Font.default_path: TrueType text is not compiled into "
              "the Wio Terminal build (ADR 0220)");
#else
  fa.ttf = ttf_for_name(M, name);
#endif
  return fa;
}

#if !defined(WIO_TERMINAL)
// The advance of `c` in MS PGothic in sixteenths of an em, or 0 where the
// stand-in font keeps its own (Latin, and kanji, which are one em in both). The
// widths are those of the Mona font, which was made to match MS PGothic's.
static int pgothic_sixteenths(char32_t c) {
  static const char kana[] =  // U+3000..U+30FF
      "bbbggggg8888888888gg88gggggggggggggggggggggggggg"
      "gggggggggggggggggcfdfabcedfggee9dfgdececcfgggfff"
      "feedffeeceefggggggfffgggggggggegggdegegcedcegeeg"
      "ggefggggggg88cbggceadcfcedfdfffdfffdeggeeeffgdec"
      "fffcefefabffdfbgggceedeeffffffebgcedgdfacdcgeecf"
      "ggdefccgggg8fccg";
  static const char forms[] =  // U+FF00..U+FF9F
      "gggggggg88ggbgbgbbbbbbbbbb88gggggbdccbacc4acbfcd"
      "bdccacbgaaa8g88g89a9a959a44a4faaaa695a8c8888g8gg"
      "g7777798888888888a9aaa9a9a9b9aa99a9a7aa9a8a89aaa"
      "7b8aba898b999944";
  const char digit = c >= 0x3000 && c <= 0x30ff   ? kana[c - 0x3000]
                     : c >= 0xff00 && c <= 0xff9f ? forms[c - 0xff00]
                     : c >= 0x2018 && c <= 0x201d ? '8'
                                                  : '0';
  return digit <= '9' ? digit - '0' : digit - 'a' + 10;
}

// How one character is drawn at `px` em size.
struct GlyphPlace {
  double advance;
  float scale_x;  // the outline's horizontal scale
  double shift;   // from the pen to the outline's origin
};

static GlyphPlace glyph_place(const TtfFont& f,
                              char32_t c,
                              float scale,
                              double px) {
  int adv = 0, lsb = 0;
  stbtt_GetCodepointHMetrics(&f.info, static_cast<int>(c), &adv, &lsb);
  GlyphPlace p{scale * adv, scale, 0};
  const int sixteenths = f.pgothic ? pgothic_sixteenths(c) : 0;
  if (sixteenths == 0)
    return p;
  const double full = p.advance;
  p.advance = px * sixteenths / 16;
  int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  if (!stbtt_GetCodepointBox(&f.info, static_cast<int>(c), &x0, &y0, &x1,
                             &y1) ||
      x1 <= x0)
    return p;
  // A shape that fits keeps its width, others are squeezed; the space beside it
  // is shared out as before, so an opening bracket stays at the right.
  double ink = scale * (x1 - x0);
  const double left =
      full > ink ? std::clamp(scale * x0 / (full - ink), 0.0, 1.0) : 0.5;
  const double room = p.advance * 15 / 16;
  if (ink > room) {
    p.scale_x = static_cast<float>(scale * room / ink);
    ink = room;
  }
  p.shift = left * (p.advance - ink) - p.scale_x * x0;
  return p;
}

// Advance width and line height of `s` at `px` em size, in whole pixels.
void measure_text_ttf(TtfFont& f,
                      std::string_view s,
                      double px,
                      int& width,
                      int& height) {
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(px));
  int asc = 0, desc = 0, gap = 0;
  stbtt_GetFontVMetrics(&f.info, &asc, &desc, &gap);
  double w = 0;
  int prev = 0;
  for (const char32_t c : s | una::views::utf8) {
    if (prev)
      w += scale *
           stbtt_GetCodepointKernAdvance(&f.info, prev, static_cast<int>(c));
    w += glyph_place(f, c, scale, px).advance;
    prev = static_cast<int>(c);
  }
  width = static_cast<int>(::lround(w));
  height = static_cast<int>(::lround(scale * (asc - desc)));
}

// Blend a glyph coverage bitmap (`cov`, gw x gh, 8-bit alpha) into `bmp` in
// colour (r,g,b) scaled by `a`. `ox,oy` is the coverage's top-left device
// position. `dilate` > 0 spreads the coverage by that radius (a max filter) to
// paint an outline. `slant` shears each row horizontally about `baseline_y` for
// a synthetic italic.
void blit_glyph_cov(Bitmap& bmp,
                    const uint8_t* cov,
                    int gw,
                    int gh,
                    int ox,
                    int oy,
                    int baseline_y,
                    int r,
                    int g,
                    int b,
                    int a,
                    int dilate,
                    double slant) {
  for (int j = -dilate; j < gh + dilate; ++j) {
    const int ty = oy + j;
    if (ty < 0 || ty >= bmp.height)
      continue;
    const int shear =
        slant != 0.0 ? static_cast<int>(::lround(slant * (baseline_y - ty)))
                     : 0;
    for (int i = -dilate; i < gw + dilate; ++i) {
      int m = 0;
      if (dilate <= 0) {
        m = cov[j * gw + i];
      } else {
        for (int dy = -dilate; dy <= dilate && m < 255; ++dy) {
          const int sy = j + dy;
          if (sy < 0 || sy >= gh)
            continue;
          for (int dx = -dilate; dx <= dilate; ++dx) {
            const int sx = i + dx;
            if (sx < 0 || sx >= gw)
              continue;
            if (cov[sy * gw + sx] > m)
              m = cov[sy * gw + sx];
          }
        }
      }
      if (m <= 0)
        continue;
      const int tx = ox + i + shear;
      if (tx < 0 || tx >= bmp.width)
        continue;
      const int alpha = a * m / 255;
      if (alpha <= 0)
        continue;
      int dr, dg, db, da;
      bmp_read(bmp, tx, ty, dr, dg, db, da);
      const int inv = 255 - alpha;
      bmp_put(bmp, tx, ty, (r * alpha + dr * inv) / 255,
              (g * alpha + dg * inv) / 255, (b * alpha + db * inv) / 255,
              std::max(da, alpha));
    }
  }
}

// Like blit_glyph_cov, but instead of a flat colour the glyph is filled from a
// source region (`src` rect sx,sy,sw,sh) — the System windowskin's text-colour
// swatch — so the swatch's own shading blends into the text (RPG2000 draws its
// message text this way). The fill colour for a device row `ty` is sampled from
// the swatch column centre at the row mapped by the glyph's vertical position
// within the text line [tline_top, tline_top+tline_h], so a vertically-shaded
// swatch reads as a top-to-bottom gradient on the glyphs.
void blit_glyph_tex(Bitmap& bmp,
                    const uint8_t* cov,
                    int gw,
                    int gh,
                    int ox,
                    int oy,
                    int baseline_y,
                    double slant,
                    const Bitmap& src,
                    int sx,
                    int sy,
                    int sw,
                    int sh,
                    double tline_top,
                    double tline_h) {
  const int scol = sx + sw / 2;
  for (int j = 0; j < gh; ++j) {
    const int ty = oy + j;
    if (ty < 0 || ty >= bmp.height)
      continue;
    const int shear =
        slant != 0.0 ? static_cast<int>(::lround(slant * (baseline_y - ty)))
                     : 0;
    int srow = sy;
    if (sh > 1 && tline_h > 0.0) {
      int r = static_cast<int>(
          ::lround((static_cast<double>(ty) - tline_top) * (sh - 1) / tline_h));
      srow = sy + std::clamp(r, 0, sh - 1);
    }
    int sr = 255, sg = 255, sb = 255, sa = 255;
    if (scol >= 0 && srow >= 0 && scol < src.width && srow < src.height)
      bmp_read(src, scol, srow, sr, sg, sb, sa);
    for (int i = 0; i < gw; ++i) {
      const int m = cov[j * gw + i];
      if (m <= 0)
        continue;
      const int tx = ox + i + shear;
      if (tx < 0 || tx >= bmp.width)
        continue;
      const int alpha = m * sa / 255;
      if (alpha <= 0)
        continue;
      int dr, dg, db, da;
      bmp_read(bmp, tx, ty, dr, dg, db, da);
      const int inv = 255 - alpha;
      bmp_put(bmp, tx, ty, (sr * alpha + dr * inv) / 255,
              (sg * alpha + dg * inv) / 255, (sb * alpha + db * inv) / 255,
              std::max(da, alpha));
    }
  }
}

// Draw `s` into `bmp` with a TrueType font, laid out in the rect (x,y,w,h) with
// horizontal `align` (0 left, 1 centre, 2 right) and vertically centred. Shadow
// and outline (from the font's out_color) are painted under the fill; bold is a
// second fill offset one pixel; italic shears the glyphs.
void draw_text_ttf(Bitmap& bmp,
                   const FontAttr& fa,
                   TtfFont& f,
                   std::string_view s,
                   mrb_int x,
                   mrb_int y,
                   mrb_int w,
                   mrb_int h,
                   int align) {
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(fa.size));
  int asc = 0, desc = 0, gap = 0;
  stbtt_GetFontVMetrics(&f.info, &asc, &desc, &gap);

  int tw = 0, th = 0;
  measure_text_ttf(f, s, fa.size, tw, th);
  if (align == 1)
    x += (w - tw) / 2;
  else if (align == 2)
    x += w - tw;

  // Baseline of a block vertically centred within the rect.
  const double top = y + (h - scale * (asc - desc)) / 2.0;
  const double baseY = top + scale * asc;

  const double slant = fa.italic ? 0.25 : 0.0;
  const bool do_outline = fa.outline && fa.out_color[3] > 0;

  double penX = static_cast<double>(x);
  int prev = 0;
  for (const char32_t c : s | una::views::utf8) {
    if (prev)
      penX += scale *
              stbtt_GetCodepointKernAdvance(&f.info, prev, static_cast<int>(c));
    const GlyphPlace place = glyph_place(f, c, scale, fa.size);
    int gw = 0, gh = 0, gx = 0, gy = 0;
    uint8_t* g = stbtt_GetCodepointBitmap(
        &f.info, place.scale_x, scale, static_cast<int>(c), &gw, &gh, &gx, &gy);
    if (g) {
      const int by = static_cast<int>(::lround(baseY));
      const int ox = static_cast<int>(::lround(penX + place.shift)) + gx;
      const int oy = by + gy;
      if (fa.shadow)
        blit_glyph_cov(bmp, g, gw, gh, ox + 1, oy + 1, by, fa.out_color[0],
                       fa.out_color[1], fa.out_color[2], fa.out_color[3], 0,
                       slant);
      if (do_outline)
        blit_glyph_cov(bmp, g, gw, gh, ox, oy, by, fa.out_color[0],
                       fa.out_color[1], fa.out_color[2], fa.out_color[3], 1,
                       slant);
      blit_glyph_cov(bmp, g, gw, gh, ox, oy, by, fa.color[0], fa.color[1],
                     fa.color[2], fa.color[3], 0, slant);
      if (fa.bold)
        blit_glyph_cov(bmp, g, gw, gh, ox + 1, oy, by, fa.color[0], fa.color[1],
                       fa.color[2], fa.color[3], 0, slant);
      stbtt_FreeBitmap(g, nullptr);
    }
    penX += place.advance;
    prev = static_cast<int>(c);
  }
  bmp.dirty = true;
}

// Like draw_text_ttf, but the glyph fill is textured from a source swatch
// region (see blit_glyph_tex) rather than a flat colour. Shadow and outline
// stay the font's flat out_colour; only the main (and bold) fill is textured.
void draw_text_tex_ttf(Bitmap& bmp,
                       const FontAttr& fa,
                       TtfFont& f,
                       std::string_view s,
                       mrb_int x,
                       mrb_int y,
                       mrb_int w,
                       mrb_int h,
                       int align,
                       const Bitmap& src,
                       int sx,
                       int sy,
                       int sw,
                       int sh) {
  const float scale =
      stbtt_ScaleForMappingEmToPixels(&f.info, static_cast<float>(fa.size));
  int asc = 0, desc = 0, gap = 0;
  stbtt_GetFontVMetrics(&f.info, &asc, &desc, &gap);

  int tw = 0, th = 0;
  measure_text_ttf(f, s, fa.size, tw, th);
  if (align == 1)
    x += (w - tw) / 2;
  else if (align == 2)
    x += w - tw;

  const double top = y + (h - scale * (asc - desc)) / 2.0;
  const double baseY = top + scale * asc;
  const double tline_h = scale * (asc - desc);
  const double slant = fa.italic ? 0.25 : 0.0;
  const bool do_outline = fa.outline && fa.out_color[3] > 0;

  double penX = static_cast<double>(x);
  int prev = 0;
  for (const char32_t c : s | una::views::utf8) {
    if (prev)
      penX += scale *
              stbtt_GetCodepointKernAdvance(&f.info, prev, static_cast<int>(c));
    const GlyphPlace place = glyph_place(f, c, scale, fa.size);
    int gw = 0, gh = 0, gx = 0, gy = 0;
    uint8_t* g = stbtt_GetCodepointBitmap(
        &f.info, place.scale_x, scale, static_cast<int>(c), &gw, &gh, &gx, &gy);
    if (g) {
      const int by = static_cast<int>(::lround(baseY));
      const int ox = static_cast<int>(::lround(penX + place.shift)) + gx;
      const int oy = by + gy;
      if (fa.shadow)
        blit_glyph_cov(bmp, g, gw, gh, ox + 1, oy + 1, by, fa.out_color[0],
                       fa.out_color[1], fa.out_color[2], fa.out_color[3], 0,
                       slant);
      if (do_outline)
        blit_glyph_cov(bmp, g, gw, gh, ox, oy, by, fa.out_color[0],
                       fa.out_color[1], fa.out_color[2], fa.out_color[3], 1,
                       slant);
      blit_glyph_tex(bmp, g, gw, gh, ox, oy, by, slant, src, sx, sy, sw, sh,
                     top, tline_h);
      if (fa.bold)
        blit_glyph_tex(bmp, g, gw, gh, ox + 1, oy, by, slant, src, sx, sy, sw,
                       sh, top, tline_h);
      stbtt_FreeBitmap(g, nullptr);
    }
    penX += place.advance;
    prev = static_cast<int>(c);
  }
  bmp.dirty = true;
}

#endif  // !defined(WIO_TERMINAL)

// Measure the pixel width and height of `s` using the shinonome font tables.
void measure_text(std::string_view s, int& width, unsigned& height) {
  width = 0;
  height = 0;
  for (const char32_t c : s | una::views::utf8) {
    auto f = find_gothic_char(c);
    if (f) {
      width += f->WIDTH;
      height = std::max<unsigned>(height, f->HEIGHT);
      continue;
    }
    auto h = find_char(c, shinonome::LATIN1, shinonome::LATIN1_LEN);
    if (h) {
      width += h->WIDTH;
      height = std::max<unsigned>(height, h->HEIGHT);
      continue;
    }
    h = find_char(c, shinonome::HANKAKU, shinonome::HANKAKU_LEN);
    if (h) {
      width += h->WIDTH;
      height = std::max<unsigned>(height, h->HEIGHT);
      continue;
    }
  }
}

// Top row of the shinonome glyph cell for a text run laid out in a rect of
// height `h`: RGSS centres a line of text in the rect it is given, which the
// TrueType path above already does with the face's own ascent/descent. The
// shinonome cells are a fixed `shinonome::HEIGHT` (12) tall, so the bitmap
// path centres that cell the same way instead of pinning it to the rect's
// top -- a 16px line, RPG2000's own, puts the glyph cell 2px below the line's
// top.
//
// Measured on genuine RPG_RT.exe under wine (Nepheshel, 640x480 captures
// halved to the 320x240 logical screen, cycle #248): in the field menu the
// command row `装備` inks screen rows 43..52 and the party panel's `デモ用`
// 12..21, both symmetric inside the 12px cell this puts at 42..53 and 10..21;
// the same strings in the load screen (`デモ用` at 68..77) and the battle
// status panel (171..181) sit on the same relation only once the cell is
// centred -- top-aligning it drew them 2px high (our 65..76 and 168..180).
mrb_int shinonome_text_top(mrb_int y, mrb_int h) {
  return y + (h - static_cast<mrb_int>(shinonome::HEIGHT)) / 2;
}

// Every pixel the shinonome glyphs of `sv` set when laid out from (x, y), as
// put(px, py).
template <class Put>
void shinonome_pixels(std::string_view sv, mrb_int x, mrb_int y, Put&& put) {
  auto draw = [&x, y, &put](const auto& c) {
    for (unsigned i = 0; i < c.HEIGHT; ++i) {
      for (unsigned j = 0; j < c.WIDTH; ++j) {
        const unsigned idx = i * c.WIDTH + j;
        if (c.data[idx / 32] & (1 << (idx % 32)))
          put(x + j, y + i);
      }
    }
    x += c.WIDTH;
  };
  for (const char32_t c : sv | una::views::utf8) {
    auto f = find_gothic_char(c);
    if (f) {
      draw(*f);
      continue;
    }
    auto hh = find_char(c, shinonome::LATIN1, shinonome::LATIN1_LEN);
    if (hh) {
      draw(*hh);
      continue;
    }
    hh = find_char(c, shinonome::HANKAKU, shinonome::HANKAKU_LEN);
    if (hh) {
      draw(*hh);
      continue;
    }
    report_missing_glyph(c);
  }
}

// A text run's mask while it is laid out: on the stack up to a 320-pixel-wide
// cell row, which is every run a 320x240 screen can show.
struct TextMask {
  std::array<uint8_t, 480> local;
  std::vector<uint8_t> big;
  uint8_t* data = nullptr;
  size_t size = 0;
  void assign(size_t n) {
    size = n;
    if (n <= local.size()) {
      data = local.data();
    } else {
      big.assign(n, 0);
      data = big.data();
    }
    std::memset(data, 0, n);
  }
};

// The text run `sv`, `tw` pixels wide with its glyph cell's top-left at
// (x, y), as an op over its part inside `b` and, when `mask` is given, the
// glyph pixels there; false when none of it is inside.
static bool text_layout(const Bitmap& b,
                        std::string_view sv,
                        mrb_int x,
                        mrb_int y,
                        int tw,
                        DeferredOp& o,
                        TextMask* mask) {
  const mrb_int x0 = std::max<mrb_int>(x, 0), y0 = std::max<mrb_int>(y, 0);
  const mrb_int x1 = std::min<mrb_int>(x + tw, b.width);
  const mrb_int y1 =
      std::min<mrb_int>(y + static_cast<mrb_int>(shinonome::HEIGHT), b.height);
  if (x0 >= x1 || y0 >= y1)
    return false;
  o = DeferredOp{static_cast<int16_t>(x0),
                 static_cast<int16_t>(y0),
                 0,
                 0,
                 static_cast<uint16_t>(x1 - x0),
                 static_cast<uint16_t>(y1 - y0),
                 0,
                 255,
                 kDeferredText};
  if (!mask)
    return true;
  const size_t stride = (o.w + 7) / 8;
  mask->assign(stride * o.h);
  shinonome_pixels(sv, x, y, [&](mrb_int px, mrb_int py) {
    if (px < x0 || py < y0 || px >= x1 || py >= y1)
      return;
    const size_t i = static_cast<size_t>(px - x0);
    mask->data[static_cast<size_t>(py - y0) * stride + i / 8] |=
        static_cast<uint8_t>(1u << (i % 8));
  });
  return true;
}

// Store a text run's rows [a, e) of the bitmap into `win`, which holds its
// rows from y0.
static void text_stamp(Bitmap& win,
                       int y0,
                       const DeferredOp& o,
                       const uint8_t* mask,
                       const uint8_t* rows,
                       int top,
                       int a,
                       int e) {
  const unsigned bpp = pixel_size(win.format);
  const size_t stride = (o.w + 7) / 8;
  for (int py = a; py < e; ++py) {
    const uint8_t* m = mask + static_cast<size_t>(py - o.dy) * stride;
    const uint8_t* c = rows + static_cast<size_t>(py - top) * 4;
    uint8_t* d = win.buffer.data() +
                 (static_cast<size_t>(py - y0) * win.width + o.dx) * bpp;
    for (int i = 0; i < o.w; ++i)
      if (m[i / 8] & (1u << (i % 8)))
        std::memcpy(d + static_cast<size_t>(i) * bpp, c, bpp);
  }
}

// Store rows [a, e) of a recorded text run into `win`, which holds its rows
// from y0: the glyphs of `t`'s string laid out from t.x, the pixels text_layout
// would have set, inside the op's rect.
// Calls put(px) for each column the run sets in row `gy` of its glyph cell,
// within the draw's columns.
template <class F>
static void text_row_each(const DeferredOp& o,
                          const DeferredText& t,
                          const uint8_t* str,
                          unsigned gy,
                          F&& put) {
  const std::string_view sv(reinterpret_cast<const char*>(str), t.len);
  int x = t.x;
  const auto row = [&](const auto& g) {
    for (unsigned j = 0; gy < g.HEIGHT && j < g.WIDTH; ++j) {
      const unsigned idx = gy * g.WIDTH + j;
      const int px = x + static_cast<int>(j);
      if (px >= o.dx && px < o.dx + o.w &&
          (g.data[idx / 32] & (1 << (idx % 32))))
        put(px);
    }
    x += g.WIDTH;
  };
  for (const char32_t ch : sv | una::views::utf8) {
    if (x >= o.dx + o.w)
      break;
    if (const auto* f = find_gothic_char(ch)) {
      row(*f);
      continue;
    }
    if (const auto* h =
            find_char(ch, shinonome::LATIN1, shinonome::LATIN1_LEN)) {
      row(*h);
      continue;
    }
    if (const auto* h =
            find_char(ch, shinonome::HANKAKU, shinonome::HANKAKU_LEN)) {
      row(*h);
      continue;
    }
    report_missing_glyph(ch);
  }
}

static void text_stamp_rows(Bitmap& win,
                            int y0,
                            const DeferredOp& o,
                            const DeferredText& t,
                            const uint8_t* str,
                            const uint8_t* rows,
                            int a,
                            int e) {
  const unsigned bpp = pixel_size(win.format);
  for (int py = a; py < e; ++py) {
    const unsigned gy = static_cast<unsigned>(py - t.top);
    const uint8_t* c = rows + static_cast<size_t>(gy) * 4;
    uint8_t* d = win.buffer.data() +
                 (static_cast<size_t>(py - y0) * win.width + o.dx) * bpp;
    text_row_each(o, t, str, gy, [&](int px) {
      std::memcpy(d + static_cast<size_t>(px - o.dx) * bpp, c, bpp);
    });
  }
}

// Draw (or, into a deferred `b`, record) the text run `sv`, `tw` pixels wide,
// its glyph cell's top-left at (x, y), each cell row i storing rows[i * 4..].
static void text_draw(Bitmap& b,
                      std::string_view sv,
                      mrb_int x,
                      mrb_int y,
                      int tw,
                      const TextRows& rows) {
  DeferredOp o;
  if (!text_layout(b, sv, x, y, tw, o, nullptr))
    return;
  if (!b.deferred)
    promote_to_direct(b);
  if (!b.deferred) {
    TextMask mask;
    text_layout(b, sv, x, y, tw, o, &mask);
    text_stamp(b, 0, o, mask.data, rows.data(), static_cast<int>(y), o.dy,
               o.dy + o.h);
    return;
  }
  if (x < INT16_MIN || x > INT16_MAX || sv.size() > UINT16_MAX) {
    std::fprintf(stderr, "[RGSS] text run out of range, not drawn\n");
    return;
  }
  DeferredList& L = deferred_edit(b);
  DeferredText t{0, 0, static_cast<int16_t>(y), static_cast<int16_t>(x),
                 static_cast<uint16_t>(sv.size())};
  t.str =
      deferred_text_mask(L.masks, reinterpret_cast<const uint8_t*>(sv.data()),
                         sv.size(), L.last_mask, L.last_mask_n);
  L.last_mask = t.str;
  L.last_mask_n = sv.size();
  // A list draws in few colours: the last few cell rows are searched first.
  size_t r = L.text_rows.size();
  for (size_t k = r; k > 0 && r - k < 16; --k)
    if (L.text_rows[k - 1] == rows) {
      r = k - 1;
      break;
    }
  if (r == L.text_rows.size())
    L.text_rows.push_back(rows);
  t.rows = static_cast<uint16_t>(r);
  L.texts.push_back(t);
  o.sx = static_cast<uint16_t>(L.texts.size() - 1);
  deferred_push(b, o, false);
}

mrb_value bmp_draw_text_body(mrb_state* M,
                             mrb_value self,
                             mrb_int x,
                             mrb_int y,
                             mrb_int w,
                             mrb_int h,
                             mrb_value text_obj,
                             mrb_int align);

// RGSS Bitmap#draw_text, in both the forms RGSS documents:
//
//   draw_text(x, y, width, height, str[, align])
//   draw_text(rect, str[, align])
//
// The Rect form is not a nicety -- `Window_Command#draw_item`, the menu every
// game's title screen is built from, calls it -- so a bitmap that only took the
// four-number form stopped a game's own engine at its first window with
// "wrong number of arguments (given 2, expected 5..6)". Same argc branch as
// #fill_rect, which RGSS overloads the same way.
mrb_value bmp_draw_text(mrb_state* M, mrb_value self) {
  // Real RGSS3 accepts any object as the text argument, not just a String --
  // games routinely draw_text an Integer directly (HP/MP/gold: this game's
  // own stock Window_Gold#refresh -> #draw_currency_value among them),
  // relying on the same implicit #to_s Ruby's own String() gives it. Parsed
  // as a generic object ("o") rather than mrb_get_args' own "s" (which
  // demands an actual String) and coerced after: mrb_obj_as_string can run
  // arbitrary Ruby (#to_s) and possibly grow the VM's value stack, which
  // would leave a raw argv pointer obtained before it dangling -- calling
  // mrb_get_args a second time to re-parse against such a pointer read
  // freed memory. One parse, then a local mrb_value, sidesteps that.
  mrb_int x, y, w, h;
  mrb_int align = 0;
  mrb_value text_obj;
  if (mrb_get_argc(M) <= 3) {
    V r;
    mrb_get_args(M, "oo|i", &r, &text_obj, &align);
    Rect& rc = DataType<Rect>::get(M, r);
    x = rc.x;
    y = rc.y;
    w = rc.width;
    h = rc.height;
  } else {
    mrb_get_args(M, "iiiio|i", &x, &y, &w, &h, &text_obj, &align);
  }
  return bmp_draw_text_body(M, self, x, y, w, h, text_obj, align);
}

mrb_value bmp_draw_text_body(mrb_state* M,
                             mrb_value self,
                             mrb_int x,
                             mrb_int y,
                             mrb_int w,
                             mrb_int h,
                             mrb_value text_obj,
                             mrb_int align) {
  // Not materialized: a deferred bitmap records the run (see text_draw).
  Bitmap& bmp = bmp_raw(M, self);
  if (!mrb_string_p(text_obj)) {
    text_obj = mrb_obj_as_string(M, text_obj);
  }
  const std::string_view sv(RSTRING_PTR(text_obj), RSTRING_LEN(text_obj));

  // Prefer the game's TrueType font (RPG Maker XP/VX ship one under Fonts/),
  // rasterising at the font's pixel size. Fall back to the fixed-size shinonome
  // bitmap font when no usable font file is found.
  const FontAttr fa = read_font(M, self);
#if !defined(WIO_TERMINAL)
  if (fa.ttf && fa.ttf->ok) {
    settle_for_access(bmp);
    promote_to_direct(bmp);
    draw_text_ttf(bmp, fa, *fa.ttf, sv, x, y, w, h, static_cast<int>(align));
    return self;
  }
#endif

  // Text colour comes from the font (default opaque black when no @font is
  // set), laid out in the bitmap's byte order (B, G, R, A).
  const uint8_t col[4] = {fa.color[2], fa.color[1], fa.color[0], fa.color[3]};

  // Horizontal alignment: 0 left, 1 center, 2 right.
  int tw = 0;
  unsigned th = 0;
  measure_text(sv, tw, th);
  if (align == 1)
    x += (w - tw) / 2;
  else if (align == 2)
    x += w - tw;
  y = shinonome_text_top(y, h);

  std::array<uint8_t, shinonome::HEIGHT * 4> rows;
  for (unsigned i = 0; i < shinonome::HEIGHT; ++i)
    std::memcpy(rows.data() + i * 4, col, 4);
  text_draw(bmp, sv, x, y, tw, rows);

  bmp.dirty = true;
  return self;
}

// Draw text whose glyphs are filled from a source region of `src` (a System
// windowskin's text-colour swatch) instead of a flat colour, so the swatch's
// shading blends into the text — RPG2000's message-colour rendering. Same
// layout as draw_text; args: (x, y, w, h, text, src, sx, sy, sw, sh[, align]).
// Uses the TrueType path when a game font is present, else the shinonome bitmap
// font (what RPG2000 games use), sampling the swatch by vertical position for a
// top-to-bottom gradient.
mrb_value bmp_blend_text(mrb_state* M, mrb_value self) {
  // Not materialized: a deferred bitmap records the run (see text_draw).
  auto& bmp = bmp_raw(M, self);

  mrb_int x, y, w, h, len, sx, sy, sw, sh;
  mrb_int align = 0;
  const char* s;
  void* src;
  mrb_get_args(M, "iiiisdiiii|i", &x, &y, &w, &h, &s, &len, &src,
               &DataType<Bitmap>::data_type, &sx, &sy, &sw, &sh, &align);
  Bitmap& src_bmp = bmp_require(M, src);
  const std::string_view sv(s, len);

  [[maybe_unused]] const FontAttr fa = read_font(M, self);
#if !defined(WIO_TERMINAL)
  if (fa.ttf && fa.ttf->ok) {
    settle_for_access(bmp);
    draw_text_tex_ttf(bmp, fa, *fa.ttf, sv, x, y, w, h, static_cast<int>(align),
                      src_bmp, static_cast<int>(sx), static_cast<int>(sy),
                      static_cast<int>(sw), static_cast<int>(sh));
    return self;
  }
#endif

  int tw = 0;
  unsigned th = 0;
  measure_text(sv, tw, th);
  if (align == 1)
    x += (w - tw) / 2;
  else if (align == 2)
    x += w - tw;
  y = shinonome_text_top(y, h);

  // Each glyph row's colour: the swatch row its height maps to, so a shaded
  // swatch gradients down the text; a flat swatch reads as a single colour.
  const int scol = static_cast<int>(sx + sw / 2);
  constexpr unsigned kCell = shinonome::HEIGHT;
  std::array<uint8_t, kCell * 4> rows;
  for (unsigned i = 0; i < kCell; ++i) {
    int srow = static_cast<int>(sy);
    if (sh > 1 && kCell > 1)
      srow = static_cast<int>(sy) +
             std::clamp((static_cast<int>(i) * static_cast<int>(sh - 1) +
                         static_cast<int>(kCell - 1) / 2) /
                            static_cast<int>(kCell - 1),
                        0, static_cast<int>(sh) - 1);
    int sr = 255, sg = 255, sb = 255, sa = 255;
    if (scol >= 0 && srow >= 0 && scol < src_bmp.width && srow < src_bmp.height)
      bmp_read(src_bmp, scol, srow, sr, sg, sb, sa);
    // bmp_put's byte order.
    rows[i * 4] = static_cast<uint8_t>(sb);
    rows[i * 4 + 1] = static_cast<uint8_t>(sg);
    rows[i * 4 + 2] = static_cast<uint8_t>(sr);
    rows[i * 4 + 3] = static_cast<uint8_t>(sa);
  }
  text_draw(bmp, sv, x, y, tw, rows);

  bmp.dirty = true;
  return self;
}

mrb_value bmp_text_size_body(mrb_state* M,
                             mrb_value self,
                             const char* s,
                             mrb_int len) {
  const std::string_view sv(s, len);

  int w = 0;
  int height = 0;
  [[maybe_unused]] const FontAttr fa = read_font(M, self);
#if !defined(WIO_TERMINAL)
  if (fa.ttf && fa.ttf->ok) {
    measure_text_ttf(*fa.ttf, sv, fa.size, w, height);
  } else
#endif
  {
    unsigned uh = 0;
    measure_text(sv, w, uh);
    height = static_cast<int>(uh);
  }

  const mrb_value args[] = {
      mrb_fixnum_value(0),
      mrb_fixnum_value(0),
      mrb_fixnum_value(w),
      mrb_fixnum_value(height),
  };

  return mrb_obj_new(M,
                     mrb_class_get_under_id(
                         M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Rect)),
                     4, args);
}

mrb_value bmp_text_size_native_body(mrb_state* M,
                                    mrb_value self,
                                    const char* s,
                                    mrb_int len) {
  return bmp_text_size_body(M, self, s, len);
}

mrb_value bmp_text_size(mrb_state* M, mrb_value self) {
  mrb_int len;
  const char* s;
  mrb_get_args(M, "s", &s, &len);
  return bmp_text_size_native_body(M, self, s, len);
}

// DISPLAY_IVARS: the RData payload of a display object (Sprite, Viewport,
// Plane, Tilemap and its strips, Window): its backend node, then a slot for
// each ivar its mrb_data_type names. mrb_iv_get/mrb_iv_set find those in the
// payload by name (rdata_ivar_find, mruby's src/variable.c), so an object
// that sets no other ivar keeps no iv_tbl. A slot costs every object and a
// table only the objects that set an ivar without one, so the slots are the
// ivars nearly every object sets. #dispose clears `node` only: the ivars
// outlive it, as before.
struct DisplayHead {
  gfx::Node* node;
  // mrb_iv_copy (#dup, #clone) copies the payload byte for byte, node and all;
  // a copy is not its own `self`, so it owns no node.
  const DisplayHead* self;
};

template <size_t N>
struct DisplayObj {
  DisplayHead head;
  mrb_value iv[N];
};

void free_display(mrb_state* M, void* p);

bool display_p(mrb_value v) {
  return DATA_TYPE(v) && DATA_TYPE(v)->dfree == free_display;
}

// The node of a display object; null once it is disposed.
gfx::Node* display_node(mrb_value v) {
  const DisplayHead* h = static_cast<const DisplayHead*>(DATA_PTR(v));
  return h && h->self == h ? h->node : nullptr;
}

// RGSS #disposed?: whether #dispose has already run. It clears the data pointer
// (a display object's node, see DISPLAY_IVARS), so a null one *is* the
// disposed state -- this used to answer the other way round, reporting every
// live object as disposed and every disposed one as live. The stock scripts
// guard cleanup and redraws with it (`unless bitmap.disposed?`), so inverted it
// meant skipping work on a live object and touching a freed one.
mrb_value obj_disposed(mrb_state* M, mrb_value self) {
  if (display_p(self))
    return mrb_bool_value(!display_node(self));
  return mrb_bool_value(DATA_PTR(self) == nullptr);
}

void update_z(mrb_state* M);

// Rebinds a sprite whose src_rect, tone or colour changed in place.
static void sprite_sync_shown(mrb_state* M, mrb_value self, gfx::Node* obj);
extern const mrb_data_type sprite_type;

// The upper layer of an RPG Maker XP window (window_init), or nil.
static mrb_value window_front(mrb_state* M, mrb_value self);
static const int WINDOW_FRONT_Z = 2;

mrb_value obj_dispose(mrb_state* M, mrb_value self) {
  if (display_p(self)) {
    const mrb_value front = window_front(M, self);
    if (!mrb_nil_p(front))
      obj_dispose(M, front);
    if (gfx::Node* n = display_node(self)) {
      gfx::node_delete(n);
      static_cast<DisplayHead*>(DATA_PTR(self))->node = nullptr;
      // The z-order set drops a disposed object (and the ivars it keeps alive)
      // on the next Graphics.update that finds it dirty: without this a closed
      // menu's windows stay held until something else changes a z.
      update_z(M);
    }
    return mrb_nil_value();
  }
  if (!DATA_PTR(self))
    return mrb_nil_value();

  DATA_TYPE(self)->dfree(M, DATA_PTR(self));
  DATA_PTR(self) = nullptr;
  return mrb_nil_value();
}

// Array of z-ordered display objects (Sprites and Viewports). Stacking is
// resolved per display parent: sprites sharing a parent (the screen, or a
// Viewport's content layer) are ordered among themselves by their `z`.
// Populated by register_zobj.
mrb_value zorder_objs(mrb_state* M) {
  const mrb_value mod = mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS)));
  const mrb_value ret = mrb_const_get(M, mod, MRB_SYM(_zobjs));
  mrb_assert(mrb_array_p(ret));
  return ret;
}

// Flag the module so the next Graphics.update reshuffles sibling order to
// match the objects' `z` values. Reordering every frame would be wasteful, so
// callers only mark it dirty when a `z` (or the root set) actually changes.
void update_z(mrb_state* M) {
  const mrb_value mod = mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS)));
  mrb_iv_set(M, mod, MRB_SYM(_z_updated), mrb_true_value());
}

// Drain every backend's buffered key transitions into RGSS::Input. Called from
// Input.update (mrblib/lib.rb) — *not* from Graphics.update, which is where
// this used to live and where it silently broke every game that runs its own
// engine: an RGSS scene loop is
//
//   loop { Graphics.update; Input.update; update; break if $scene != self }
//
// so transitions applied during Graphics.update were wiped by the game's own
// Input.update (which expires the previous frame's triggers) before the scene
// read them — `Input.trigger?` could never be true under the script host, and
// no game could be played. RGSS's contract is that Input.update is what
// refreshes input, so that is where the drain belongs; the built-in flows call
// it once a frame too, so their timing is unchanged.
mrb_value input_poll(mrb_state* M, mrb_value self) {
  rgss_terminal_poll(M);
  rgss_sdl_poll(M);
#if defined(WIO_TERMINAL)
  rgss_wio_poll(M);
#endif
#if defined(PSP_BUILD)
  rgss_psp_poll(M);
#endif
#if defined(MAIX_BUILD)
  rgss_maix_poll(M);
#endif
  return mrb_nil_value();
}

// Push a key transition into the same buffer the SDL backend feeds, from Ruby.
// The headless tests use it to drive the loop above without a window.
mrb_value input_push_native_body(mrb_state* M,
                                 mrb_value self,
                                 mrb_int key,
                                 mrb_bool press) {
  rgss_sdl_input_push(static_cast<int>(key), press);
  return mrb_nil_value();
}

mrb_value input_push(mrb_state* M, mrb_value self) {
  mrb_int key;
  mrb_bool press;
  mrb_get_args(M, "ib", &key, &press);
  return input_push_native_body(M, self, key, press);
}

// Frame pacing state, shared with Graphics.frame_reset below. See the long note
// in gfx_update for why the deadline is absolute rather than "sleep whatever is
// left of a frame".
uint32_t g_next_frame = 0;
uint32_t g_period_acc = 0;
bool g_paced = false;

// --render_fps (src/main.cxx): duty-cycle accumulator deciding which of every
// 60 Graphics.update calls actually reach the redraw below (same
// Bresenham-style technique as g_period_acc above, just spreading renders
// instead of milliseconds evenly across the 60 calls-per-second baseline).
uint32_t g_render_acc = 0;

// RGSS Graphics.frame_reset: "resets the screen refresh timing", called after
// something slow so the game does not then run fast catching up. The pacing
// below carries an absolute deadline forward, so after a long stall it owes a
// burst of short frames -- the very thing a game calls this to avoid. It does
// re-base itself once it is more than a frame behind, which is why a game could
// get away without this, but only after spending that frame: `Scene_Map#
// transfer_player` and every map build call frame_reset precisely so the frame
// they were on is not the one that pays.
//
// Dropping the deadline is the whole implementation: the next update sees
// !g_paced and starts counting from then.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value gfx_frame_reset(mrb_state* M, mrb_value self) {
  (void)M;
  g_paced = false;
  return self;
}
#endif  // !defined(WIO_TERMINAL)

// Whether *this* Graphics.update call should reach the redraw, per
// --render_fps (src/main.cxx). Game logic runs every call regardless -- this
// only gates the z-reorder/bitmap-invalidate/draw work below, so a lower
// setting redraws the screen less often without changing how fast the game
// itself runs. Undefined (e.g. the per-gem `rake test` binary, which never
// runs main.cxx) means "render every frame", same fallback as NO_RENDER_WAIT.
#ifdef WIO_TERMINAL
// WIO_RENDER_LIMIT: a draw that overruns its frame budget makes the next few
// frames skip theirs, so the screen runs at no less than 15 fps while game
// logic (input, timers, scripts) keeps its 60 Hz. The skipped frames' repaints
// are deferred, as --render_fps does.
constexpr uint32_t kDrawBudgetMs = 16;
constexpr uint32_t kMaxDrawSkip = 3;
uint32_t g_draw_skip = 0;

void limit_draws(uint32_t draw_ms) {
  g_draw_skip =
      draw_ms <= kDrawBudgetMs
          ? 0
          : std::min<uint32_t>((draw_ms - 1) / kDrawBudgetMs, kMaxDrawSkip);
}
#endif

bool render_due(mrb_state* M) {
#ifdef WIO_TERMINAL
  if (g_draw_skip > 0) {
    --g_draw_skip;
    return false;
  }
  return true;
#endif
  int32_t render_fps = 60;
  if (mrb_const_defined(M, mrb_obj_value(M->object_class),
                        MRB_SYM(RENDER_FPS))) {
    const mrb_value v =
        mrb_const_get(M, mrb_obj_value(M->object_class), MRB_SYM(RENDER_FPS));
    mrb_assert(mrb_fixnum_p(v));
    render_fps = static_cast<int32_t>(mrb_fixnum(v));
  }
  if (render_fps >= 60)
    return true;
  if (render_fps <= 0)
    return false;
  g_render_acc += static_cast<uint32_t>(render_fps);
  if (g_render_acc < 60)
    return false;
  g_render_acc -= 60;
  return true;
}

mrb_value gfx_update(mrb_state* M, mrb_value self) {
  const mrb_value rgss_mod = mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS)));

  rgss_audio_frame();

  if (mrb_const_defined(M, mrb_obj_value(M->object_class),
                        MRB_SYM(TIMEOUT_MS))) {
    const mrb_value timeout_ms =
        mrb_const_get(M, mrb_obj_value(M->object_class), MRB_SYM(TIMEOUT_MS));
    mrb_assert(mrb_fixnum_p(timeout_ms));
    const mrb_value start = mrb_const_get(M, rgss_mod, MRB_SYM(_game_start));
    mrb_assert(mrb_fixnum_p(start));

    if (mrb_fixnum(timeout_ms) > 0 &&
        (gfx::tick_ms() - mrb_fixnum(start)) > mrb_fixnum(timeout_ms)) {
      mrb_raisef(M,
                 mrb_class_get_under_id(M, mrb_module_get_id(M, MRB_SYM(RGSS)),
                                        MRB_SYM(Timeout)),
                 "Timeout");
    }
  }

  // --render_fps (src/main.cxx): on a skipped frame, leave the z/dirty flags
  // set rather than touching them, so the next frame that does render picks
  // up everything that changed while it waited -- no dropped update, just a
  // deferred repaint.
  if (render_due(M)) {
    // Reapply z ordering when something changed since the last frame. The
    // compositor draws siblings in child order, so within each parent we sort
    // that parent's z-managed objects by `z` and move them to the foreground
    // from lowest to highest, leaving the greatest `z` on top. Grouping by
    // parent means sprites that live inside a Viewport are ordered among
    // themselves, while the Viewport (and top-level sprites) are ordered
    // against each other on the screen. Disposed objects (no node) are
    // dropped from the set here so it does not grow unbounded.
    if (mrb_bool(mrb_iv_get(M, rgss_mod, MRB_SYM(_z_updated)))) {
      ProfilerScope _zscope("gfx.zorder");
      const mrb_value objs = zorder_objs(M);
      const mrb_value live = mrb_ary_new(M);
      std::map<gfx::Node*, std::multimap<mrb_int, gfx::Node*>> by_parent;
      for (mrb_int i = 0; i < ary_size(objs); ++i) {
        const mrb_value v = ary_items(objs)[i];
        if (!display_node(v))
          continue;
        mrb_ary_push(M, live, v);
        gfx::Node* obj = display_node(v);
        const mrb_value z = mrb_iv_get(M, v, MRB_IVSYM(z));
        mrb_assert(mrb_fixnum_p(z));
        by_parent[gfx::node_parent(obj)].insert({mrb_fixnum(z), obj});
      }
      mrb_const_set(M, rgss_mod, mrb_intern_lit(M, "_zobjs"), live);
      for (const auto& group : by_parent)
        for (const auto& order : group.second)
          gfx::node_raise(order.second);
      mrb_iv_set(M, rgss_mod, MRB_SYM(_z_updated), mrb_false_value());
    }

    // Bitmap mutators write straight into the shared pixel buffer, which the
    // compositor does not observe. Walk the live sprites and invalidate any
    // whose bitmap has been touched since the last frame so they are repainted
    // below. Flags are cleared only after the whole sweep so a bitmap shared by
    // several sprites invalidates all of them.
    {
      ProfilerScope _iscope("gfx.invalidate");
      const mrb_value roots = zorder_objs(M);
      const mrb_sym bitmap_sym = MRB_IVSYM(bitmap);
      for (mrb_int i = 0; i < ary_size(roots); ++i) {
        const mrb_value v = ary_items(roots)[i];
        gfx::Node* obj = display_node(v);
        if (!obj)
          continue;
        const mrb_value bmpv = mrb_iv_get(M, v, bitmap_sym);
        if (mrb_nil_p(bmpv) || !DATA_PTR(bmpv))
          continue;
        // `src_rect.set`, `tone.set` and `color.set` change the sprite with no
        // call to it, and not every script calls Sprite#update after.
        if (DATA_TYPE(v) == &sprite_type)
          sprite_sync_shown(M, v, obj);
        // DATA_PTR(bmpv) is the shared_ptr<Bitmap> *box* DataType<Bitmap>
        // now stores (see DataType<T>'s own comment), not a Bitmap* --
        // already null-checked just above, so dereferencing through it
        // here (rather than the slightly heavier DataType<Bitmap>::get,
        // which re-does a type check this hot per-frame loop doesn't
        // need) is exactly the same access DataType<Bitmap>::get itself
        // does, just spelled out inline to match this file's own existing
        // direct-DATA_PTR style at this call site.
        Bitmap* b =
            reinterpret_cast<std::shared_ptr<Bitmap>*>(DATA_PTR(bmpv))->get();
        if (b->dirty) {
          if (!b->chg_known)
            bitmap_changed_rows(*b);
          sprite_invalidate_rows(obj, *b);
        }
      }
      // Second pass: clear the flags now that every referencing sprite is
      // marked.
      for (mrb_int i = 0; i < ary_size(roots); ++i) {
        const mrb_value v = ary_items(roots)[i];
        if (!display_node(v))
          continue;
        const mrb_value bmpv = mrb_iv_get(M, v, bitmap_sym);
        if (mrb_nil_p(bmpv) || !DATA_PTR(bmpv))
          continue;
        Bitmap* b =
            reinterpret_cast<std::shared_ptr<Bitmap>*>(DATA_PTR(bmpv))->get();
        b->dirty = false;
        b->chg_known = false;
      }
    }

    draw_headroom(M);
    {
      ProfilerScope _drawscope("gfx.draw");
      PixelGcHold hold;
      ++g_pal565_epoch;
#ifdef WIO_TERMINAL
      const uint32_t draw_t0 = gfx::tick_ms();
#endif
      gfx::frame_draw();
#ifdef WIO_TERMINAL
      limit_draws(gfx::tick_ms() - draw_t0);
#endif
    }
  }

  // Advance Graphics.frame_count, matching RGSS semantics.
  V gfx = mrb_obj_value(mrb_module_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Graphics)));
  V fc = mrb_iv_get(M, gfx, MRB_IVSYM(frame_count));
  mrb_iv_set(M, gfx, MRB_IVSYM(frame_count),
             mrb_fixnum_value((mrb_fixnum_p(fc) ? mrb_fixnum(fc) : 0) + 1));

  // Frame pacing, against an absolute deadline rather than "sleep whatever is
  // left of 16ms". gfx::delay_ms overshoots by several milliseconds (it is a
  // usleep at OS timer granularity), and sleeping the remainder every frame
  // lets that overshoot accumulate: measured against a genuine RPG_RT under
  // wine, ~9ms of work per frame settled at 44fps instead of 60, so every timed
  // thing in the game -- walk cycles, animated tiles, message reveal, Wait
  // commands -- ran about a quarter too slow. Carrying the
  // deadline forward instead makes the next frame's sleep absorb the previous
  // one's overshoot. If we fall more than one frame behind (a slow map build,
  // a breakpoint), the deadline is re-based on now so we do not then spin
  // through a burst of catch-up frames -- that rebase is counted as a dropped
  // frame for RGSS::Profiler's stats (frame_reset's deliberate reset below is
  // not, since nothing was actually missed).
  //
  // A frame is 1000/60 ms, which is not an integer, so the deadline steps by
  // 17,17,16,... driven by a 1/60-ms remainder accumulator rather than a flat
  // 16 (which would run 4% fast).
  //
  // --no_render_wait (src/main.cxx) skips this whole block: it exists to make
  // a *played* game feel right (see above), which a headless smoke test never
  // watches. Every timer that block protects is driven off frame_count, not
  // the wall clock, so the frames that run are identical either way -- this
  // only removes the idle wait between them, which is most of a headless
  // run's wall-clock time (each frame's own work is a few ms; the wait pads
  // it to a full 1/60s regardless).
  if (!mrb_const_defined(M, mrb_obj_value(M->object_class),
                         MRB_SYM(NO_RENDER_WAIT)) ||
      !mrb_test(mrb_const_get(M, mrb_obj_value(M->object_class),
                              MRB_SYM(NO_RENDER_WAIT)))) {
    const uint32_t now = gfx::tick_ms();
    g_period_acc += 1000;
    const uint32_t period = g_period_acc / 60;
    g_period_acc %= 60;
    const bool overrun = g_paced && static_cast<int32_t>(now - g_next_frame) >
                                        static_cast<int32_t>(period);
    if (!g_paced || overrun) {
      if (overrun)
        profiler_note_frame_drop();
      // An overrun frame is already a period late: rebasing one period back
      // leaves nothing to sleep, where rebasing on `now` slept a whole period
      // after every slow frame.
      g_next_frame = overrun ? now - period : now;
      g_paced = true;
    }
    g_next_frame += period;
    const int32_t sleep = static_cast<int32_t>(g_next_frame - gfx::tick_ms());
    if (sleep > 0) {
      // Report the idle wait so the profiler can subtract it: the frame spans
      // the whole main_loop iteration (see RGSS::Profiler.frame), and we want
      // its "work" figure to measure CPU cost, not the time spent sleeping.
      profiler_note_idle(sleep);
#ifndef __EMSCRIPTEN__
      // Everywhere else this is a real OS sleep, so it costs nothing but wall
      // clock. Under Emscripten it would instead block the browser's single
      // JS thread synchronously -- the same thread that pumps the Web Audio
      // ScriptProcessorNode callback (there is no AUDIO_WORKLET/pthreads build
      // here, see docs/profiling.md), so a blocking wait here starves audio
      // and produces exactly the audible glitches/delay this was meant to
      // avoid. `emscripten_set_main_loop`'s own fps-throttled scheduling
      // (src/main.cxx) already paces calls non-blockingly, cooperating with
      // the browser's event loop instead of freezing it, so this deadline
      // math still runs (g_next_frame keeps carrying the remainder forward)
      // but the actual wait is left to the browser.
      gfx::delay_ms(sleep);
#endif
    }
  }

  return mrb_nil_value();
}

void free_display(mrb_state* M, void* p) {
  if (!p)
    return;
  DisplayHead* h = static_cast<DisplayHead*>(p);
  if (h->self == h && h->node)
    gfx::node_delete(h->node);
  mrb_free(M, p);
}

gfx::Display* get_display(mrb_state* M) {
  mrb_value v = mrb_const_get(
      M, mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS))), MRB_SYM(_display));
  mrb_assert(mrb_cptr_p(v));
  return reinterpret_cast<gfx::Display*>(mrb_cptr(v));
}

// Report an unimplemented path through RGSS.warn_stub, which dedupes by name.
void RGSS_warn_stub(mrb_state* M, const char* name) {
  mrb_funcall_id(M, mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS))),
                 MRB_SYM(warn_stub), 1, mrb_str_new_cstr(M, name));
}

// RGSS Graphics.snap_to_bitmap: the rendered screen as a Bitmap. The snapshot's
// rows are a Bitmap's ARGB8888 layout, so they copy straight across (honouring
// its stride, which is padded).
//
// Answers nil where the backend cannot capture (the Wio/PSP builds) rather than
// pretending, and says so once.
mrb_value gfx_snap_to_bitmap(mrb_state* M, mrb_value self) {
  if (!gfx::can_snapshot()) {
    RGSS_warn_stub(M, "Graphics.snap_to_bitmap");
    return mrb_nil_value();
  }
  gfx::Display* const display = get_display(M);
  gfx::Snapshot snap;
  gfx::SnapResult got;
  {
    PixelGcHold hold;
    got = gfx::snapshot_take(display, snap);
  }
  if (got == gfx::SnapResult::kNoScreen)
    return mrb_nil_value();
  if (got != gfx::SnapResult::kOk) {
    RGSS_warn_stub(M, "Graphics.snap_to_bitmap (snapshot failed)");
    return mrb_nil_value();
  }
  const mrb_int w = snap.w;
  const mrb_int h = snap.h;
  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value out =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& b = DataType<Bitmap>::get(M, out);
  const uint32_t stride = snap.stride;
  for (mrb_int y = 0; y < h; ++y) {
    const uint8_t* src = snap.data + static_cast<size_t>(y) * stride;
    uint8_t* dst = b.buffer.data() + static_cast<size_t>(y) * w * 4;
    std::memcpy(dst, src, static_cast<size_t>(w) * 4);
  }
  b.dirty = true;
  gfx::snapshot_release(snap);
  return out;
}

// Slot `i` of a DisplayObj, as an mrb_data_ivar entry (see DISPLAY_IVARS).
constexpr size_t display_slot(size_t i) {
  return offsetof(DisplayObj<1>, iv) + i * sizeof(mrb_value);
}
#ifdef MRB_DATA_IVAR_BY_NAME
// That kill switch names an entry by its "@name" string. Stringifying the name
// here would make bc2cpp read every slot name as a method name (naming_macros),
// so under it the descriptors are empty and the ivars stay in the iv_tbl.
#define DISPLAY_IVAR(name, i) {nullptr, display_slot(i), MRB_DATA_IVAR_VALUE}
#define DISPLAY_IVAR_COUNT(ivars) 0
#else
#define DISPLAY_IVAR(name, i) \
  MRB_DATA_IVAR_ENTRY(name, display_slot(i), MRB_DATA_IVAR_VALUE)
// mrbbc's compiled Ruby reads an ivar itself (Sprite's `attr_reader :bitmap`),
// never through these slots, so they stay ivars.
#define DISPLAY_IVAR_COUNT(ivars) 0
#endif
#define DISPLAY_TYPE(name, ivars)                        \
  {name,                                                 \
   free_display,                                         \
   ivars,                                                \
   DISPLAY_IVAR_COUNT(ivars),                            \
   sizeof(DisplayObj<sizeof(ivars) / sizeof(ivars[0])>), \
   nullptr,                                              \
   0}

// What every sprite sets (register_zobj, spr_init, spr_bind_display) or most
// do. tone, color, src_rect, ox/oy, zoom, angle, mirror, blend_type, bush_depth
// and a flash are each set on a few sprites at most, so they take an iv_tbl.
const mrb_data_ivar sprite_ivars[] = {
    DISPLAY_IVAR(x, 0),       DISPLAY_IVAR(y, 1),
    DISPLAY_IVAR(z, 2),       DISPLAY_IVAR(visible, 3),
    DISPLAY_IVAR(bitmap, 4),  DISPLAY_IVAR(_fx_bitmap, 5),
    DISPLAY_IVAR(opacity, 6), DISPLAY_IVAR(viewport, 7),
};
const mrb_data_type sprite_type = DISPLAY_TYPE("RGSS::Sprite", sprite_ivars);

const mrb_data_ivar viewport_ivars[] = {
    DISPLAY_IVAR(x, 0),       DISPLAY_IVAR(y, 1),    DISPLAY_IVAR(z, 2),
    DISPLAY_IVAR(visible, 3), DISPLAY_IVAR(rect, 4), DISPLAY_IVAR(ox, 5),
    DISPLAY_IVAR(oy, 6),      DISPLAY_IVAR(tone, 7), DISPLAY_IVAR(_tone_key, 8),
};
const mrb_data_type viewport_type =
    DISPLAY_TYPE("RGSS::Viewport", viewport_ivars);

#if !defined(WIO_TERMINAL)  // Plane, Tilemap and Window are not built on wio
const mrb_data_ivar plane_ivars[] = {
    DISPLAY_IVAR(x, 0),       DISPLAY_IVAR(y, 1),
    DISPLAY_IVAR(z, 2),       DISPLAY_IVAR(visible, 3),
    DISPLAY_IVAR(bitmap, 4),  DISPLAY_IVAR(_plane_canvas, 5),
    DISPLAY_IVAR(opacity, 6), DISPLAY_IVAR(viewport, 7),
    DISPLAY_IVAR(ox, 8),      DISPLAY_IVAR(oy, 9),
};
const mrb_data_type plane_type = DISPLAY_TYPE("RGSS::Plane", plane_ivars);

const mrb_data_ivar tilemap_ivars[] = {
    DISPLAY_IVAR(x, 0),           DISPLAY_IVAR(y, 1),
    DISPLAY_IVAR(z, 2),           DISPLAY_IVAR(visible, 3),
    DISPLAY_IVAR(viewport, 4),    DISPLAY_IVAR(ox, 5),
    DISPLAY_IVAR(oy, 6),          DISPLAY_IVAR(tileset, 7),
    DISPLAY_IVAR(map_data, 8),    DISPLAY_IVAR(priorities, 9),
    DISPLAY_IVAR(autotiles, 10),  DISPLAY_IVAR(_tm_canvas, 11),
    DISPLAY_IVAR(_tm_anim, 12),   DISPLAY_IVAR(_tm_animated, 13),
    DISPLAY_IVAR(_tm_strips, 14),
};
const mrb_data_type tilemap_type = DISPLAY_TYPE("RGSS::Tilemap", tilemap_ivars);

// A tilemap's priority strips and its "above" layer (tilemap_strip,
// tilemap_ensure_above).
const mrb_data_ivar tilemap_part_ivars[] = {
    DISPLAY_IVAR(x, 0),       DISPLAY_IVAR(y, 1),       DISPLAY_IVAR(z, 2),
    DISPLAY_IVAR(_bitmap, 3), DISPLAY_IVAR(_bucket, 4),
};
const mrb_data_type tilemap_part_type =
    DISPLAY_TYPE("RGSS::Tilemap", tilemap_part_ivars);

const mrb_data_ivar window_ivars[] = {
    DISPLAY_IVAR(x, 0),
    DISPLAY_IVAR(y, 1),
    DISPLAY_IVAR(z, 2),
    DISPLAY_IVAR(visible, 3),
    DISPLAY_IVAR(viewport, 4),
    DISPLAY_IVAR(contents, 5),
    DISPLAY_IVAR(width, 6),
    DISPLAY_IVAR(height, 7),
    DISPLAY_IVAR(ox, 8),
    DISPLAY_IVAR(oy, 9),
    DISPLAY_IVAR(contents_opacity, 10),
    DISPLAY_IVAR(_anim, 11),
    DISPLAY_IVAR(windowskin, 12),
    DISPLAY_IVAR(opacity, 13),
    DISPLAY_IVAR(back_opacity, 14),
    DISPLAY_IVAR(cursor_rect, 15),
    DISPLAY_IVAR(active, 16),
    DISPLAY_IVAR(pause, 17),
    DISPLAY_IVAR(_win_canvas, 18),
    DISPLAY_IVAR(_win_structural, 19),
    DISPLAY_IVAR(_win_struct_key, 20),
    DISPLAY_IVAR(_win_front, 21),
};
const mrb_data_type window_type = DISPLAY_TYPE("RGSS::Window", window_ivars);

const mrb_data_ivar window_front_ivars[] = {
    DISPLAY_IVAR(x, 0),       DISPLAY_IVAR(y, 1),       DISPLAY_IVAR(z, 2),
    DISPLAY_IVAR(visible, 3), DISPLAY_IVAR(_bitmap, 4),
};
const mrb_data_type window_front_type =
    DISPLAY_TYPE("RGSS::Window", window_front_ivars);
#endif  // !defined(WIO_TERMINAL)

static mrb_value window_front(mrb_state* M, mrb_value self) {
#if !defined(WIO_TERMINAL)
  if (DATA_TYPE(self) == &window_type)
    return mrb_iv_get(M, self, MRB_IVSYM(_win_front));
#endif
  (void)M;
  (void)self;
  return mrb_nil_value();
}

// Give `self` its payload, before it has a node: a raise until wrap_node leaves
// it disposed, with nothing to leak. A second #initialize keeps the payload.
void display_init(mrb_state* M, mrb_value self, const mrb_data_type* type) {
  DisplayHead* h = static_cast<DisplayHead*>(DATA_PTR(self));
  if (DATA_TYPE(self) != type || !h) {
    h = static_cast<DisplayHead*>(mrb_malloc(M, type->ivar_data_size));
    h->node = nullptr;
    for (size_t i = 0; i < type->ivar_count; ++i)
      *reinterpret_cast<mrb_value*>(reinterpret_cast<char*>(h) +
                                    type->ivars[i].offset) = mrb_undef_value();
    mrb_data_init(self, h, type);
  } else if (h->self != h) {
    h->node = nullptr;  // a copy's node is its original's
  }
  h->self = h;
}

// Bind a node to its mruby wrapper, which the backend invalidates when the node
// goes (gfx::node_released below).
void wrap_node(mrb_state* M, mrb_value self, gfx::Node* obj) {
  DisplayHead* h = static_cast<DisplayHead*>(DATA_PTR(self));
  h->node = obj;
  gfx::node_bind(obj, h);
}

// obj_dispose (see bmp_require's own citation, its Bitmap counterpart above)
// nulls the node but leaves the mruby wrapper object alive and
// non-nil, so a setter that read the node directly on an
// already-disposed Sprite/Viewport/Window/Tilemap used to hit a bare
// mrb_assert(obj): a real abort() under this build's -DMRB_DEBUG (the crash
// this fixes -- a battle-loss Game Over disposing the whole scene mid-frame,
// see Scene::Map's own #dispose/#update), and, since mrb_assert compiles away
// to nothing without MRB_DEBUG, an unguarded null-pointer gfx call otherwise.
// Raises a catchable RGSSError instead, matching real RGSS and bmp_require.
gfx::Node* obj_require(mrb_state* M, mrb_value self) {
  gfx::Node* obj = display_node(self);
  if (!obj) {
    RClass* mod = mrb_module_get_id(M, MRB_SYM(RGSS));
    mrb_raisef(M, mrb_class_get_under_id(M, mod, MRB_SYM(RGSSError)),
               "disposed %s", mrb_obj_classname(M, self));
  }
  return obj;
}

// The one node every game-side display thing hangs off -- viewport frames
// (vp_init) and viewport-less sprites/windows/canvases (parent_object) alike.
gfx::Node* game_root(gfx::Display* disp) {
  return gfx::root(disp);
}

gfx::Node* parent_object(mrb_state* M, mrb_value vp) {
  if (mrb_nil_p(vp))
    return game_root(get_display(M));

  mrb_assert(mrb_type(vp) == MRB_TT_DATA && DATA_TYPE(vp) == &viewport_type);
  return gfx::viewport_content(display_node(vp));
}

// Register a display object for z-ordering and give it a default z of 0.
void register_zobj(mrb_state* M, mrb_value v) {
  mrb_ary_push(M, zorder_objs(M), v);
  mrb_iv_set(M, v, MRB_IVSYM(x), mrb_fixnum_value(0));
  mrb_iv_set(M, v, MRB_IVSYM(y), mrb_fixnum_value(0));
  mrb_iv_set(M, v, MRB_IVSYM(z), mrb_fixnum_value(0));
  update_z(M);
}

// Whether Sprite#ox/#oy are RGSS's: the bitmap's point that lies at (x, y) and
// that zoom and angle turn about. RGSS._ignore_sprite_origin turns it off for
// the makers whose own code places a sprite by its top left corner and scales
// it about its centre.
static bool g_sprite_origin = true;

mrb_value rgss_ignore_sprite_origin(mrb_state*, V) {
  g_sprite_origin = false;
  return mrb_nil_value();
}

mrb_value spr_init(mrb_state* M, mrb_value self) {
  mrb_value vp = mrb_nil_value();
  mrb_get_args(M, "|o", &vp);

  display_init(M, self, &sprite_type);
  gfx::Node* p = gfx::sprite_new(parent_object(M, vp));
  if (g_sprite_origin)
    gfx::sprite_set_pivot(p, 0, 0);
  wrap_node(M, self, p);
  register_zobj(M, self);
  // Keep the viewport alive as long as the sprite refers to it.
  mrb_iv_set(M, self, MRB_IVSYM(viewport), vp);
  return self;
}

// What a sprite was last bound with that a script can change in place.
struct SpriteShown {
  int32_t rect[4];
  rgss::Real tone[4], color[4];
};

// The sprite's src_rect, tone and colour now; all 0 where it has none.
static SpriteShown sprite_shown_now(mrb_state* M, mrb_value self) {
  SpriteShown s;
  std::memset(&s, 0, sizeof(s));
  const mrb_value rect = mrb_iv_get(M, self, MRB_IVSYM(src_rect));
  if (mrb_test(rect) && DATA_PTR(rect)) {
    const Rect& r = DataType<Rect>::get(M, rect);
    s.rect[0] = static_cast<int32_t>(r.x);
    s.rect[1] = static_cast<int32_t>(r.y);
    s.rect[2] = static_cast<int32_t>(r.width);
    s.rect[3] = static_cast<int32_t>(r.height);
  }
  const mrb_value tone = mrb_iv_get(M, self, MRB_IVSYM(tone));
  if (mrb_test(tone) && DATA_PTR(tone)) {
    const Tone& t = DataType<Tone>::get(M, tone);
    s.tone[0] = t.red;
    s.tone[1] = t.green;
    s.tone[2] = t.blue;
    s.tone[3] = t.gray;
  }
  const mrb_value color = mrb_iv_get(M, self, MRB_IVSYM(color));
  if (mrb_test(color) && DATA_PTR(color)) {
    const Color& c = DataType<Color>::get(M, color);
    s.color[0] = c.red;
    s.color[1] = c.green;
    s.color[2] = c.blue;
    s.color[3] = c.alpha;
  }
  return s;
}

// Whether `now` differs from what the sprite was last bound with, which is kept
// in the bytes of @_shown (none while all of it is 0).
static bool sprite_shown_changed(mrb_state* M,
                                 mrb_value self,
                                 const SpriteShown& now) {
  static const SpriteShown none = {};
  const mrb_value was = mrb_iv_get(M, self, MRB_IVSYM(_shown));
  const void* old =
      mrb_string_p(was) ? RSTRING_PTR(was) : static_cast<const void*>(&none);
  return std::memcmp(old, &now, sizeof(now)) != 0;
}

// Point the sprite's canvas at the bitmap it should display: the assigned
// bitmap directly, or — when the sprite is mirrored — a horizontally-flipped
// scratch copy (the compositor has no flip, so mirroring is a software pass).
// The scratch Bitmap is kept in @_mirror_bitmap so it lives as long as the
// sprite and is freed with it. The flip is a snapshot taken here; a sprite that
// redraws its bitmap contents while mirrored must re-assign bitmap= (or set
// mirror= again) to refresh it (tracked in docs/rpgxp-rgss-api-gap.md).
static int clamp_byte(int v) {
  return v < 0 ? 0 : (v > 255 ? 255 : v);
}

// Apply an RGSS Tone to one pixel: desaturate toward its luminance by `gray`,
// then offset each channel. Shared by every composite that can be toned (a
// sprite, a plane, the tilemap), so they cannot drift apart.
static void apply_tone_px(int& r, int& g, int& b, const Tone& t) {
  const int gy = static_cast<int>(t.gray);
  if (gy != 0) {
    const int lum = (r * 77 + g * 150 + b * 29) / 256;
    r += (lum - r) * gy / 255;
    g += (lum - g) * gy / 255;
    b += (lum - b) * gy / 255;
  }
  r = clamp_byte(r + static_cast<int>(t.red));
  g = clamp_byte(g + static_cast<int>(t.green));
  b = clamp_byte(b + static_cast<int>(t.blue));
}

static bool tone_is_set(const Tone& t) {
  return t.red != 0 || t.green != 0 || t.blue != 0 || t.gray != 0;
}

// The tone of the viewport an object was created in, or a neutral tone when it
// has none. RGSS applies this to everything the viewport draws *after* each
// object's own tone/colour, so each composite folds it in as its last step --
// which is why a display object reads it here rather than the viewport reaching
// into the object. See vp_set_tone for how a change is propagated.
static Tone viewport_tone(mrb_state* M, mrb_value vp) {
  Tone t{};
  if (!mrb_test(vp) || !display_node(vp))
    return t;
  const mrb_value tv = mrb_iv_get(M, vp, MRB_IVSYM(tone));
  if (mrb_test(tv) && DATA_PTR(tv))
    t = DataType<Tone>::get(M, tv);
  return t;
}

// Everything spr_bind_display bakes into a sprite's picture besides the
// bitmap's own pixels, captured when the sprite is (re)bound.
struct SpriteFx {
  int cx = 0, cy = 0, cw = 0, ch = 0;  // src_rect (the whole bitmap if none)
  bool mirror = false;
  bool has_tone = false, has_color = false, has_vp_tone = false;
  bool flash_color_on = false, flash_empty = false;
  Tone tn{}, vtn{};
  Color cl{0, 0, 0, 0}, fcl{0, 0, 0, 0};
  int fa = 0, flash_count = 0, flash_dur = 0, bush = 0;
  // Whether any pixel differs from the bitmap's own (crop and mirror only move
  // pixels).
  bool colour() const {
    return has_tone || has_color || has_vp_tone || flash_color_on ||
           flash_empty || bush > 0;
  }
};

// Pixel (x, y) of a sprite's picture, written as `bpp` bytes of B, G, R(, A):
// the bytes bmp_put stores for it in a direct-format scratch bitmap.
inline void sprite_fx_pixel(const Bitmap& src,
                            const SpriteFx& f,
                            int x,
                            int y,
                            unsigned bpp,
                            uint8_t* out) {
  const int srcx = f.cx + (f.mirror ? f.cw - 1 - x : x);
  const int srcy = f.cy + y;
  int r = 0, g = 0, b = 0, a = 0;
  if (srcx >= 0 && srcy >= 0 && srcx < src.width && srcy < src.height)
    bmp_read(src, srcx, srcy, r, g, b, a);
  if (f.has_tone)
    apply_tone_px(r, g, b, f.tn);
  if (f.has_color) {
    const int ca = static_cast<int>(f.cl.alpha);
    r = clamp_byte(r + (static_cast<int>(f.cl.red) - r) * ca / 255);
    g = clamp_byte(g + (static_cast<int>(f.cl.green) - g) * ca / 255);
    b = clamp_byte(b + (static_cast<int>(f.cl.blue) - b) * ca / 255);
  }
  if (f.flash_color_on) {
    r = clamp_byte(r + (static_cast<int>(f.fcl.red) - r) * f.fa / 255);
    g = clamp_byte(g + (static_cast<int>(f.fcl.green) - g) * f.fa / 255);
    b = clamp_byte(b + (static_cast<int>(f.fcl.blue) - b) * f.fa / 255);
  }
  if (f.has_vp_tone)
    apply_tone_px(r, g, b, f.vtn);
  if (f.flash_empty)
    a = a * (f.flash_dur - f.flash_count) / f.flash_dur;
  if (f.bush > 0 && y >= f.ch - f.bush)
    a /= 2;
  out[0] = static_cast<uint8_t>(b);
  out[1] = static_cast<uint8_t>(g);
  out[2] = static_cast<uint8_t>(r);
  if (bpp >= 4)
    out[3] = static_cast<uint8_t>(a);
}

// DRAW_TIME_SPRITE: a sprite whose bitmap is indexed or needs effects is drawn
// through a SpriteView instead of a canvas buffer. The backend asks for the
// rows of each strip it renders (gfx::view_rows), and they are expanded with
// sprite_fx_pixel then, so neither a promoted copy of the bitmap nor an
// @_fx_bitmap exists. The rows are the bytes the scratch bitmap would hold, in
// the same colour format, so the backend blends exactly what it blended before.
// Only an untransformed sprite qualifies: the compositor can only transform a
// fully decoded image (see spr_bind_display).
// RGSS_DRAW_TIME_SPRITES=0 (environment or build define) turns it off.
#ifndef RGSS_DRAW_TIME_SPRITES
#define RGSS_DRAW_TIME_SPRITES 1
#endif
static bool draw_time_sprites_enabled() {
#if RGSS_DRAW_TIME_SPRITES
  static const bool on = [] {
    const char* e = std::getenv("RGSS_DRAW_TIME_SPRITES");
    return !(e && std::strcmp(e, "0") == 0);
  }();
  return on;
#else
  return false;
#endif
}

struct SpriteView : gfx::View {
  // Shared with the Ruby Bitmap, so disposing it cannot free pixels a pending
  // draw still reads.
  std::shared_ptr<Bitmap> src;
  // FX_PACK: a view shows most sprites cropped at most, so the crop and mirror
  // are kept apart from the colour effects, which `full` holds (all of the
  // SpriteFx) only for the sprite that has some.
  int16_t cx = 0, cy = 0, cw = 0, ch = 0;
  bool mirror = false;
  std::unique_ptr<SpriteFx> full;
  void set_fx(const SpriteFx& f) {
    const auto fits = [](int v) { return v >= INT16_MIN && v <= INT16_MAX; };
    if (f.colour() || !fits(f.cx) || !fits(f.cy) || !fits(f.cw) ||
        !fits(f.ch)) {
      full = std::make_unique<SpriteFx>(f);
      return;
    }
    full.reset();
    cx = static_cast<int16_t>(f.cx);
    cy = static_cast<int16_t>(f.cy);
    cw = static_cast<int16_t>(f.cw);
    ch = static_cast<int16_t>(f.ch);
    mirror = f.mirror;
  }
  SpriteFx fx() const {
    if (full)
      return *full;
    SpriteFx f;
    f.cx = cx;
    f.cy = cy;
    f.cw = cw;
    f.ch = ch;
    f.mirror = mirror;
    return f;
  }
};

// The view owned by a sprite's node (freed with it), created on demand.
SpriteView* sprite_view(gfx::Node* obj, bool create) {
  if (gfx::View* v = gfx::sprite_view(obj))
    return static_cast<SpriteView*>(v);
  if (!create || !gfx::views_ready())
    return nullptr;
  auto* v = new (std::nothrow) SpriteView();
  if (v)
    gfx::sprite_attach_view(obj, v);
  return v;
}

}  // namespace

// GFX_BACKEND's engine side (gfx.hxx).
namespace rgss {
namespace gfx {

// Each wrapped node's RData: null its node so the wrapper (and its later
// dispose/GC) never deletes a freed node. This is what makes it safe to nest
// Sprites inside a Viewport that owns them: whichever wrapper the GC frees
// first, the others are invalidated.
void node_released(void* owner) {
  static_cast<DisplayHead*>(owner)->node = nullptr;
}

DrawHold::DrawHold() {
  ++g_pixel_gc_hold;
}

DrawHold::~DrawHold() {
  --g_pixel_gc_hold;
}

// UNIFORM_VIEW: a deferred bitmap whose last draw filled all of it (a fill
// overwrites every byte, so what came before no longer shows), shown whole or
// cropped inside it with no per-pixel effect: a screen fade's black overlay.
bool view_uniform(const View& view, uint8_t bgra[4]) {
  const SpriteView& v = static_cast<const SpriteView&>(view);
  const Bitmap& b = *v.src;
  const SpriteFx f = v.fx();
  if (!b.deferred || b.deferred->ops.empty() || f.colour() || f.cx < 0 ||
      f.cy < 0 || f.cx + f.cw > b.width || f.cy + f.ch > b.height)
    return false;
  const DeferredOp& o = b.deferred->ops[b.deferred->ops.size() - 1];
  if (o.kind != kDeferredFill || o.dx > 0 || o.dy > 0 || o.dx + o.w < b.width ||
      o.dy + o.h < b.height)
    return false;
  bgra[0] = static_cast<uint8_t>(o.sy >> 8);
  bgra[1] = static_cast<uint8_t>(o.sx & 0xff);
  bgra[2] = static_cast<uint8_t>(o.sx >> 8);
  bgra[3] = static_cast<uint8_t>(o.sy & 0xff);
  return true;
}

int32_t view_chunk_rows(const View& view, int32_t w, unsigned bpp) {
  const SpriteView& v = static_cast<const SpriteView&>(view);
  int32_t chunk = std::max<int32_t>(
      1, static_cast<int32_t>(kSpriteViewChunkBytes / (w * bpp)));
  // A deferred bitmap composes whole rows of its own width (`part` in
  // view_rows), which a sprite drawn narrower than its bitmap would size past
  // the chunk.
  if (v.src->deferred)
    chunk = std::min<int32_t>(
        chunk,
        std::max<int32_t>(1, static_cast<int32_t>(
                                 kSpriteViewChunkBytes /
                                 (static_cast<uint32_t>(v.src->width) * 4u))));
  return chunk;
}

const uint8_t* view_rows(const View& view,
                         int32_t x1,
                         int32_t x2,
                         int32_t y1,
                         int32_t rows,
                         uint8_t* data,
                         uint32_t stride,
                         unsigned bpp,
                         uint32_t* row_bytes) {
  *row_bytes = stride;
  const SpriteView& v = static_cast<const SpriteView&>(view);
  const Bitmap* sb = v.src.get();
  SpriteFx f = v.fx();
  // A deferred bitmap's rows are composed for this chunk only, and read from
  // there as if they were the bitmap.
  RowScratchUse scratch;
  if (const std::shared_ptr<DeferredList> list = sb->deferred) {
    Bitmap& part = scratch.window(sb->width, rows);
    deferred_rows(*list, sb->height, f.cy + y1, part);
    f.cy = -y1;
    sb = &part;
  }
  const Bitmap& src = *sb;
  if (f.colour()) {
    for (int32_t r = 0; r < rows; ++r) {
      uint8_t* d = data + static_cast<size_t>(r) * stride;
      for (int32_t x = x1; x <= x2; ++x, d += bpp)
        sprite_fx_pixel(src, f, x, y1 + r, bpp, d);
    }
    return data;
  }
  // Crop and mirror only: the source pixel's bytes, or transparent black
  // outside the bitmap. sx moves one way along a row, so the columns inside
  // the source are one run [a, b], copied without per-pixel checks.
  const int32_t a =
      std::max<int32_t>(x1, f.mirror ? f.cx + f.cw - src.width : -f.cx);
  const int32_t b =
      std::min<int32_t>(x2, f.mirror ? f.cx + f.cw - 1 : src.width - 1 - f.cx);
  const bool indexed = src.indexed();
  const unsigned sbpp = indexed ? 1 : pixel_size(src.format);
  const uint8_t* pal = indexed ? src.pal() : nullptr;
  const uint8_t* px = indexed ? src.px() : src.buffer.data();
  // ROWS_IN_PLACE: a deferred bitmap's composed rows already are the pixels
  // shown when nothing is cropped away, mirrored or converted: read there.
  if (sb != v.src.get() && scratch.kept() && !indexed && !f.mirror &&
      sbpp == bpp && a == x1 && b == x2) {
    *row_bytes = static_cast<uint32_t>(src.width) * sbpp;
    return px + (static_cast<size_t>(f.cy + y1) * src.width + f.cx + x1) * sbpp;
  }
  const size_t line_bytes = static_cast<size_t>(x2 - x1 + 1) * bpp;
  for (int32_t r = 0; r < rows; ++r) {
    uint8_t* d = data + static_cast<size_t>(r) * stride;
    const int sy = f.cy + y1 + r;
    if (sy < 0 || sy >= src.height || a > b) {
      std::memset(d, 0, line_bytes);
      continue;
    }
    std::memset(d, 0, static_cast<size_t>(a - x1) * bpp);
    std::memset(d + static_cast<size_t>(b - x1 + 1) * bpp, 0,
                static_cast<size_t>(x2 - b) * bpp);
    d += static_cast<size_t>(a - x1) * bpp;
    const uint8_t* s = px + static_cast<size_t>(sy) * src.width * sbpp;
    const int sx0 = f.cx + (f.mirror ? f.cw - 1 - a : a);
    const int step = f.mirror ? -1 : 1;
    const int32_t n = b - a + 1;
    if (!indexed && !f.mirror && sbpp == bpp) {
      std::memcpy(d, s + static_cast<size_t>(sx0) * sbpp,
                  static_cast<size_t>(n) * bpp);
      continue;
    }
    for (int32_t i = 0, sx = sx0; i < n; ++i, sx += step, d += bpp) {
      const uint8_t* p =
          indexed ? pal + s[sx] * 4u : s + static_cast<size_t>(sx) * sbpp;
      d[0] = p[0];
      d[1] = p[1];
      d[2] = p[2];
      if (bpp >= 4)
        d[3] = indexed || sbpp >= 4 ? p[3] : 255;
    }
  }
  return data;
}

// DIRECT_565: a palette whose alphas are all 0 or 255, as RGB565 colours and
// an opaque bit per entry. Converting an opaque pixel to 565 keeps its top
// bits and a transparent one leaves the screen alone, so drawing these
// straight onto RGB565 rows is what composing them and blending gives.
struct Pal565 {
  const uint8_t* pal = nullptr;
  uint32_t hash = 0, epoch = 0;
  bool binary = false;
  uint32_t opaque[8];
  uint16_t c[256];
};
// The systems with memory to spare for CHIP_565 and FRAME_565; a board keeps
// CHIP_MEMO.
#ifdef RGSS_CHIP_565
#elif defined(__unix__) || defined(__APPLE__) || defined(_WIN32) || \
    defined(__EMSCRIPTEN__) || defined(PSP_BUILD)
#define RGSS_CHIP_565 1
#else
#define RGSS_CHIP_565 0
#endif

// 560 bytes of .bss each: a map scene draws its chipset and the charsets it
// shows, and a miss re-derives 256 colours.
constexpr unsigned kPal565Slots = RGSS_CHIP_565 ? 16 : 2;
static Pal565 g_pal565[kPal565Slots];
static unsigned g_pal565_next = 0;

static uint32_t pal_hash(const uint8_t* p) {
  uint32_t h = 2166136261u;
  for (int i = 0; i < 256 * 4; ++i)
    h = (h ^ p[i]) * 16777619u;
  return h;
}

// `pal`'s 565 colours, or null when an entry is partly transparent. Keyed by
// the palette's address and checked by its hash once a frame: a palette can
// be recoloured in place (own_palette) or freed and another made there.
static const Pal565* pal565_of(const uint8_t* pal) {
  for (Pal565& e : g_pal565)
    if (e.pal == pal && e.epoch == g_pal565_epoch)
      return e.binary ? &e : nullptr;
  const uint32_t h = pal_hash(pal);
  Pal565* slot = nullptr;
  for (Pal565& e : g_pal565)
    if (e.pal == pal && e.hash == h)
      slot = &e;
  if (!slot) {
    slot = &g_pal565[g_pal565_next];
    g_pal565_next = (g_pal565_next + 1) % kPal565Slots;
    slot->pal = pal;
    slot->hash = h;
    slot->binary = true;
    std::fill(std::begin(slot->opaque), std::end(slot->opaque), 0u);
    for (int i = 0; i < 256; ++i) {
      const uint8_t* e = pal + i * 4;
      if (e[3] != 0 && e[3] != 255)
        slot->binary = false;
      if (e[3] == 255)
        slot->opaque[i >> 5] |= 1u << (i & 31);
      slot->c[i] = static_cast<uint16_t>(((e[2] & 0xF8) << 8) |
                                         ((e[1] & 0xFC) << 3) | (e[0] >> 3));
    }
  }
  slot->epoch = g_pal565_epoch;
  return slot->binary ? slot : nullptr;
}

static inline void put565_indexed(uint16_t* d,
                                  const uint8_t* s,
                                  int n,
                                  const Pal565& pc) {
  for (int i = 0; i < n; ++i) {
    const uint8_t k = s[i];
    if (pc.opaque[k >> 5] & (1u << (k & 31)))
      d[i] = pc.c[k];
  }
}

// Columns [x, x + n) of an indexed bitmap's row `sy`, from source column `sx`,
// onto the 565 row `d` whose first pixel is column bx0, within [bx0, bx1].
static void put565_run(uint16_t* d,
                       int bx0,
                       int bx1,
                       int x,
                       int n,
                       const Bitmap& src,
                       int sx,
                       int sy,
                       const Pal565& pc) {
  if (sy < 0 || sy >= src.height)
    return;
  int a = std::max(x, bx0), b = std::min(x + n - 1, bx1);
  // and only where the source has pixels
  a = std::max(a, x - sx);
  b = std::min<int>(b, x - sx + src.width - 1);
  if (a > b)
    return;
  put565_indexed(d + (a - bx0),
                 src.px() + static_cast<size_t>(sy) * src.width + sx + (a - x),
                 b - a + 1, pc);
}

#if !RGSS_CHIP_565
// CHIP_MEMO: chip_quads for the ids a map shows, which every row drawn asks
// again, and whether each square's pixels are all opaque or all transparent
// (a blank upper chip is most of a map's upper layer). An entry is the id and
// the frame it reads (chip_frame); the memo is one chipset's under one
// palette.
enum : uint8_t { kChipMixed, kChipOpaque, kChipClear };
struct ChipMemo {
  int32_t id = -1;
  int16_t frame = 0, k = 0;
  ChipQuad q[4];
  uint8_t fill[4];
};
static const ChipMemo& chip_memo(int id,
                                 int abf,
                                 int cf,
                                 const Bitmap& cs,
                                 const Pal565& pc) {
  static ChipMemo memo[64];
  static uint64_t memo_of = 0;
  const uint64_t of = static_cast<uint64_t>(cs.dirty.gen) << 32 | pc.hash;
  if (memo_of != of) {
    memo_of = of;
    for (ChipMemo& m : memo)
      m.id = -1;
  }
  const int frame = chip_frame(id, abf, cf);
  ChipMemo& m = memo[(static_cast<unsigned>(id) * 31u + frame) & 63u];
  if (m.id == id && m.frame == frame)
    return m;
  m.id = id;
  m.frame = static_cast<int16_t>(frame);
  m.k = static_cast<int16_t>(chip_quads(id, abf, cf, m.q));
  for (int j = 0; j < m.k; ++j) {
    const ChipQuad& q = m.q[j];
    m.fill[j] = kChipMixed;
    if (q.sx < 0 || q.sy < 0 || q.sx + q.size > cs.width ||
        q.sy + q.size > cs.height)
      continue;
    int opaque = 0;
    for (int y = 0; y < q.size; ++y) {
      const uint8_t* s =
          cs.px() + static_cast<size_t>(q.sy + y) * cs.width + q.sx;
      for (int x = 0; x < q.size; ++x)
        opaque += (pc.opaque[s[x] >> 5] >> (s[x] & 31)) & 1;
    }
    m.fill[j] = opaque == q.size * q.size ? kChipOpaque
                : opaque == 0             ? kChipClear
                                          : kChipMixed;
  }
  return m;
}

// Row `y` of the chip whose left column is `cx`, onto the 565 row `d`.
static inline void put565_chip(uint16_t* d,
                               int bx0,
                               int bx1,
                               int cx,
                               int y,
                               int id,
                               const DeferredGrid& g,
                               const Bitmap& cs,
                               const Pal565& pc) {
  const ChipMemo& m = chip_memo(id, g.abf, g.cf, cs, pc);
  for (int j = 0; j < m.k; ++j) {
    const ChipQuad& q = m.q[j];
    if (y < q.dy || y >= q.dy + q.size || m.fill[j] == kChipClear)
      continue;
    if (m.fill[j] == kChipMixed) {
      put565_run(d, bx0, bx1, cx + q.dx, q.size, cs, q.sx, q.sy + (y - q.dy),
                 pc);
      continue;
    }
    // every pixel of the square is in the chipset and opaque
    const int a = std::max(cx + q.dx, bx0);
    const int e = std::min(cx + q.dx + q.size - 1, bx1);
    const uint8_t* sp =
        cs.px() + q.sx + static_cast<size_t>(q.sy + (y - q.dy)) * cs.width;
    const int x0 = cx + q.dx;
    for (int x = a; x <= e; ++x)
      d[x - bx0] = pc.c[sp[x - x0]];
  }
}
#else
// CHIP_565: the chips a map shows, kept as the RGB565 pixels every row drawn
// needs again (a scrolling map draws them all each frame). `opaque` has a bit
// per column of each row. An entry is the id and the frame it reads
// (chip_frame); the cache is one chipset's under one palette, 70 KB.
struct Chip565 {
  int32_t key;
  bool any;  // whether any pixel is opaque
  uint16_t opaque[kChip];
  uint16_t px[kChip * kChip];
};
constexpr unsigned kChip565Max = 128;
// Entries are only added until the cache is full, then all dropped at once, so
// a pointer to one is good while `drops` stays the same.
struct Chip565Cache {
  uint64_t of = 0;
  uint32_t drops = 0;
  unsigned used = 0;
  uint8_t index[kChip565Max * 2];  // open addressing; kNone: free
  std::vector<Chip565> chips;
  static constexpr uint8_t kNone = 0xFF;
  void drop() {
    ++drops;
    used = 0;
    std::memset(index, kNone, sizeof index);
  }
};
static Chip565Cache g_chip565;

static __attribute__((noinline)) void chip565_fill(Chip565& m,
                                                   int id,
                                                   const DeferredGrid& g,
                                                   const Bitmap& cs,
                                                   const Pal565& pc) {
  m.any = false;
  std::memset(m.opaque, 0, sizeof m.opaque);
  ChipQuad qs[4];
  const int k = chip_quads(id, g.abf, g.cf, qs);
  for (int j = 0; j < k; ++j) {
    const ChipQuad& q = qs[j];
    for (int y = 0; y < q.size; ++y) {
      const int sy = q.sy + y;
      if (sy < 0 || sy >= cs.height)
        continue;
      const uint8_t* s = cs.px() + static_cast<size_t>(sy) * cs.width;
      for (int x = 0; x < q.size; ++x) {
        const int sx = q.sx + x;
        if (sx < 0 || sx >= cs.width)
          continue;
        const uint8_t c = s[sx];
        if (!(pc.opaque[c >> 5] & (1u << (c & 31))))
          continue;
        m.any = true;
        m.opaque[q.dy + y] |= static_cast<uint16_t>(1u << (q.dx + x));
        m.px[(q.dy + y) * kChip + q.dx + x] = pc.c[c];
      }
    }
  }
}

static inline const Chip565& chip565(int id,
                                     const DeferredGrid& g,
                                     const Bitmap& cs,
                                     const Pal565& pc) {
  Chip565Cache& c = g_chip565;
  const uint64_t of = static_cast<uint64_t>(cs.dirty.gen) << 32 | pc.hash;
  if (c.of != of || c.chips.empty()) {
    c.of = of;
    c.chips.resize(kChip565Max);
    c.drop();
  }
  constexpr unsigned kMask = kChip565Max * 2 - 1;
  const int32_t key =
      id << 16 | static_cast<uint16_t>(chip_frame(id, g.abf, g.cf));
  const unsigned first = (static_cast<unsigned>(key) * 0x9E3779B1u) >> 24;
  unsigned at = first & kMask;
  for (; c.index[at] != Chip565Cache::kNone; at = (at + 1) & kMask)
    if (c.chips[c.index[at]].key == key)
      return c.chips[c.index[at]];
  if (c.used == kChip565Max) {
    c.drop();
    at = first & kMask;
  }
  c.index[at] = static_cast<uint8_t>(c.used);
  Chip565& m = c.chips[c.used++];
  m.key = key;
  chip565_fill(m, id, g, cs, pc);
  return m;
}

// Row `y` of chip `m`, whose left column is `cx`, onto the 565 row `d`.
static inline void put565_chip(uint16_t* d,
                               int bx0,
                               int bx1,
                               int cx,
                               int y,
                               const Chip565& m) {
  unsigned bits = m.opaque[y];
  const uint16_t* s = m.px + y * kChip;
  if (bits == 0xFFFF && cx >= bx0 && cx + kChip - 1 <= bx1) {
    std::memcpy(d + (cx - bx0), s, kChip * sizeof *s);
    return;
  }
  if (bits == 0 || cx + kChip <= bx0 || cx > bx1)
    return;
  if (cx < bx0)
    bits &= 0xFFFFu << (bx0 - cx);
  if (cx + kChip - 1 > bx1)
    bits &= 0xFFFFu >> (cx + kChip - 1 - bx1);
  for (; bits; bits &= bits - 1) {
    const int x = __builtin_ctz(bits);
    d[cx + x - bx0] = s[x];
  }
}

// CHIP_ROW: the chips of one row of a grid that have a pixel to draw, in draw
// order, looked up once for the 16 screen rows they cover. Good for the frame
// it was made in (a draw list changes only between frames) while the cache
// keeps its entries. `ok` is false when the cache cannot hold the whole row.
struct ChipRow {
  struct At {
    int32_t cx;
    const Chip565* chip;
  };
  const DeferredGrid* grid = nullptr;
  int ry = 0;
  uint32_t epoch = 0, drops = 0;
  bool ok = false;
  std::vector<At> at;
};
static const ChipRow& chip_row(const DeferredGrid& g,
                               int ry,
                               const Bitmap& cs,
                               const Pal565& pc) {
  static ChipRow row;
  if (row.grid == &g && row.ry == ry && row.epoch == g_pal565_epoch &&
      row.drops == g_chip565.drops)
    return row;
  row.grid = &g;
  row.ry = ry;
  row.epoch = g_pal565_epoch;
  const size_t n = static_cast<size_t>(g.cols) * g.rows;
  row.ok = static_cast<unsigned>(g.cols * g.planes) <= kChip565Max;
  // A drop on the way (a new chipset, a full cache) leaves room for the row.
  for (int pass = 0; row.ok && pass < 2; ++pass) {
    row.drops = g_chip565.drops;
    row.at.clear();
    for (int rx = 0; rx < g.cols; ++rx)
      for (int p = 0; p < g.planes; ++p) {
        const int id = g.ids[p * n + ry * g.cols + rx];
        if (id < 0)
          continue;
        const Chip565& m = chip565(id, g, cs, pc);
        if (m.any)
          row.at.push_back({rx * kChip - g.ox, &m});
      }
    if (row.drops == g_chip565.drops)
      break;
  }
  row.drops = g_chip565.drops;
  return row;
}
#endif

#if RGSS_CHIP_565
// FRAME_565: small pictures (a charset frame) that draws copy again and again,
// kept as RGB565 rows: `c` the colours, 0 where nothing is drawn, and `m` all
// ones there. Keyed by the source's stamp and palette and the rectangle, and
// like Chip565Cache only added to until all are dropped at once.
struct Frame565 {
  static constexpr int kMaxPixels = 1024;
  uint64_t of = 0;
  uint16_t sx = 0, sy = 0, w = 0, h = 0;
  uint16_t c[kMaxPixels], m[kMaxPixels];
};
struct Frame565Cache {
  static constexpr unsigned kMax = 64;
  static constexpr uint8_t kNone = 0xFF;
  uint32_t drops = 1, last_drop = 0;
  unsigned used = 0;
  uint8_t index[kMax * 2];  // open addressing
  std::unique_ptr<Frame565> frames[kMax];
  // A picture is kept from its second look: one drawn from a bitmap that
  // changes every frame never gets one.
  uint32_t seen[256] = {};
  Frame565Cache() { std::memset(index, kNone, sizeof index); }
};
static Frame565Cache g_frame565;

static __attribute__((noinline)) const Frame565* frame565(const Bitmap& src,
                                                          const DeferredOp& o,
                                                          const Pal565& pc) {
  Frame565Cache& k = g_frame565;
  const uint64_t of = static_cast<uint64_t>(src.dirty.gen) << 32 | pc.hash;
  SigHash sig;
  sig.add(of);
  sig.add(static_cast<uint64_t>(o.sx) | static_cast<uint64_t>(o.sy) << 16 |
          static_cast<uint64_t>(o.w) << 32 | static_cast<uint64_t>(o.h) << 48);
  constexpr unsigned kMask = Frame565Cache::kMax * 2 - 1;
  const uint32_t hash = static_cast<uint32_t>(sig.h);
  unsigned at = hash & kMask;
  for (; k.index[at] != Frame565Cache::kNone; at = (at + 1) & kMask) {
    const Frame565& f = *k.frames[k.index[at]];
    if (f.of == of && f.sx == o.sx && f.sy == o.sy && f.w == o.w && f.h == o.h)
      return &f;
  }
  uint32_t& seen = k.seen[(hash >> 8) & 255];
  if (seen != hash) {
    seen = hash;
    return nullptr;
  }
  if (k.used == Frame565Cache::kMax) {
    // more pictures than fit in one frame: the rest are drawn without
    if (k.last_drop == g_pal565_epoch)
      return nullptr;
    k.last_drop = g_pal565_epoch;
    ++k.drops;
    k.used = 0;
    std::memset(k.index, Frame565Cache::kNone, sizeof k.index);
    at = hash & kMask;
  }
  std::unique_ptr<Frame565>& slot = k.frames[k.used];
  if (!slot)
    slot = std::make_unique<Frame565>();
  k.index[at] = static_cast<uint8_t>(k.used++);
  Frame565& f = *slot;
  f.of = of;
  f.sx = o.sx;
  f.sy = o.sy;
  f.w = o.w;
  f.h = o.h;
  const size_t n = static_cast<size_t>(f.w) * f.h;
  std::fill_n(f.c, n, uint16_t{0});
  std::fill_n(f.m, n, uint16_t{0});
  for (int y = 0; y < f.h && f.sy + y < src.height; ++y) {
    const uint8_t* s = src.px() + static_cast<size_t>(f.sy + y) * src.width;
    for (int x = 0; x < f.w && f.sx + x < src.width; ++x) {
      const uint8_t i = s[f.sx + x];
      if (!(pc.opaque[i >> 5] & (1u << (i & 31))))
        continue;
      f.c[y * f.w + x] = pc.c[i];
      f.m[y * f.w + x] = 0xFFFF;
    }
  }
  return &f;
}

// The kept picture of L's draw `i` (a full-opacity blt), or null.
static inline const Frame565* blt_frame(const DeferredList& L,
                                        size_t i,
                                        const DeferredOp& o) {
  static const Frame565 none{};
  if (static_cast<uint32_t>(o.w) * o.h > Frame565::kMaxPixels)
    return nullptr;
  if (L.frames_epoch != g_pal565_epoch || L.frames_drops != g_frame565.drops ||
      L.frames.size() != L.ops.size()) {
    L.frames_epoch = g_pal565_epoch;
    L.frames_drops = g_frame565.drops;
    L.frames.assign(L.ops.size(), nullptr);
  }
  const Frame565* f = L.frames[i];
  if (!f) {
    const DeferredSrc& s = L.srcs[o.src];
    f = s.view ? nullptr : frame565(*s.bmp, o, *pal565_of(s.bmp->pal()));
    // (a drop leaves the list's other pictures to be looked up again)
    if (L.frames_drops != g_frame565.drops)
      return f;
    L.frames[i] = f ? f : &none;
  }
  return f == &none ? nullptr : f;
}

// Row `by` of draw `o`, whose picture is `f`, onto the 565 row as put565_run.
static inline void put565_frame(uint16_t* d,
                                int bx0,
                                int bx1,
                                int by,
                                const DeferredOp& o,
                                const Frame565& f) {
  const int a = std::max<int>(o.dx, bx0);
  const int e = std::min<int>(o.dx + o.w - 1, bx1);
  int n = e - a + 1;
  if (n <= 0)
    return;
  d += a - bx0;
  const size_t at = static_cast<size_t>(by - o.dy) * f.w + (a - o.dx);
  const uint16_t *c = f.c + at, *m = f.m + at;
  // four pixels a word: each 16-bit lane is on its own
  for (; n >= 4; n -= 4, d += 4, c += 4, m += 4) {
    uint64_t dw, cw, mw;
    std::memcpy(&mw, m, 8);
    std::memcpy(&cw, c, 8);
    std::memcpy(&dw, d, 8);
    dw = (dw & ~mw) | cw;
    std::memcpy(d, &dw, 8);
  }
  for (; n > 0; --n, ++d, ++c, ++m)
    *d = static_cast<uint16_t>((*d & ~*m) | *c);
}
#endif

// Row `by` of a full-opacity stretch (rects `r`: destination, source; all
// sizes positive) of an indexed bitmap, onto the 565 row as put565_run: the
// pixels stretch_pixels' loop gives.
static void put565_stretch(uint16_t* d,
                           int bx0,
                           int bx1,
                           int by,
                           const Bitmap& src,
                           const std::array<int16_t, 8>& r,
                           const Pal565& pc) {
  const int dw = r[2], dh = r[3], sw = r[6], sh = r[7];
  const int j = by - r[1];
  if (j < 0 || j >= dh)
    return;
  const int sy = r[5] + j * sh / dh;
  if (sy < 0 || sy >= src.height)
    return;
  const int a = std::max<int>(r[0], bx0);
  const int e = std::min<int>(r[0] + dw - 1, bx1);
  if (a > e)
    return;
  const uint8_t* s = src.px() + static_cast<size_t>(sy) * src.width;
  // sx = r[4] + i * sw / dw for column r[0] + i, kept as quotient and
  // remainder
  int q = (a - r[0]) * sw / dw, rem = (a - r[0]) * sw % dw;
  const int qs = sw / dw, rs = sw % dw;
  for (int x = a; x <= e; ++x) {
    const int sx = r[4] + q;
    if (sx >= 0 && sx < src.width) {
      const uint8_t k = s[sx];
      if (pc.opaque[k >> 5] & (1u << (k & 31)))
        d[x - bx0] = pc.c[k];
    }
    q += qs;
    rem += rs;
    if (rem >= dw) {
      rem -= dw;
      ++q;
    }
  }
}

// Whether every draw in band `band` of L can go straight to 565.
static bool band_direct_565(const DeferredList& L, int height, int band) {
  const size_t nbands = (height + kDeferredBand - 1) / kDeferredBand;
  if (L.direct_565.size() != nbands)
    L.direct_565.assign(nbands, 0);
  uint32_t& v = L.direct_565[band];
  if (v >> 1 == (g_pal565_epoch & 0x7FFFFFFF))
    return v & 1;
  bool ok = true;
  uint16_t i;
  for (BandIter it(L, band); it.next(i);) {
    const DeferredOp& o = L.ops[i];
    if (o.kind == kDeferredDead)
      continue;
    if (o.kind == kDeferredFill) {
      ok = (o.sy & 0xff) == 255;
      if (!ok)
        break;
      continue;
    }
    if (o.kind == kDeferredGrid) {
      const Bitmap& cs = *L.grids[o.sx]->chipset;
      ok = cs.indexed() && pal565_of(cs.pal());
      if (!ok)
        break;
      continue;
    }
    if (o.kind == kDeferredText) {
      // A glyph pixel replaces what is beneath, so only an opaque one can go
      // onto the screen's row.
      const TextRows& rows = L.text_rows[L.texts[o.sx].rows];
      for (size_t r = 3; ok && r < rows.size(); r += 4)
        ok = rows[r] == 255;
      if (!ok)
        break;
      continue;
    }
    if (o.kind == kDeferredStretch) {
      const std::array<int16_t, 8>& r = L.stretches[o.sx];
      ok = r[2] > 0 && r[3] > 0 && r[6] > 0 && r[7] > 0;
    }
    if (!ok || (o.kind != kDeferredBlt && o.kind != kDeferredStretch) ||
        o.opacity < 255 || L.srcs[o.src].list) {
      ok = false;
      break;
    }
    Bitmap tmp{0, 0, kPixelI8, LazyPixels{}};
    const Bitmap& src = deferred_src_pixels(L.srcs[o.src], tmp);
    ok = src.indexed() && pal565_of(src.pal());
    if (!ok)
      break;
  }
  v = ((g_pal565_epoch & 0x7FFFFFFF) << 1) | (ok ? 1 : 0);
  return ok;
}

// RGSS_DIRECT_565=0 (environment) turns the direct path off, for comparing
// frames drawn both ways (scripts/compare/framehash.rb).
static bool direct_565_enabled() {
  static const bool on = [] {
    const char* e = std::getenv("RGSS_DIRECT_565");
    return !(e && std::strcmp(e, "0") == 0);
  }();
  return on;
}

bool view_put_565(const View& view,
                  int32_t x1,
                  int32_t x2,
                  int32_t y,
                  uint16_t* d) {
  if (!direct_565_enabled())
    return false;
  const SpriteView& v = static_cast<const SpriteView&>(view);
  const Bitmap& b = *v.src;
  if (!b.deferred || v.full || v.mirror)
    return false;
  const int by = v.cy + y;
  int bx0 = v.cx + x1;
  const int bx1 = std::min<int>(v.cx + x2, b.width - 1);
  const DeferredList& L = *b.deferred;
  // A row outside the bitmap, or one no draw reached, is transparent.
  if (by < 0 || by >= b.height || L.ops.empty())
    return true;
  if (!band_direct_565(L, b.height, by / kDeferredBand))
    return false;
  if (bx0 < 0) {
    d -= bx0;
    bx0 = 0;
  }
  if (bx0 > bx1)
    return true;
  uint16_t i;
  for (BandIter it(L, by / kDeferredBand); it.next(i);) {
    const DeferredOp& o = L.ops[i];
    if (o.kind == kDeferredDead || by < o.dy || by >= o.dy + o.h)
      continue;
    if (o.kind == kDeferredFill) {
      const int a = std::max<int>(o.dx, bx0);
      const int e = std::min<int>(o.dx + o.w - 1, bx1);
      const uint16_t c = static_cast<uint16_t>(
          ((o.sx >> 8 & 0xF8) << 8) | ((o.sx & 0xFC) << 3) | (o.sy >> 11));
      for (int x = a; x <= e; ++x)
        d[x - bx0] = c;
      continue;
    }
    if (o.kind == kDeferredGrid) {
      const DeferredGrid& g = *L.grids[o.sx];
      const Bitmap& cs = *g.chipset;
      const Pal565& pc = *pal565_of(cs.pal());
      const size_t n = static_cast<size_t>(g.cols) * g.rows;
      const int ry0 = std::max(0, (by + g.oy) / kChip);
      const int ry1 = std::min(g.rows - 1, (by + g.oy) / kChip);
      for (int ry = ry0; ry <= ry1; ++ry) {
        const int cy = ry * kChip - g.oy;
        if (by < cy || by >= cy + kChip)
          continue;
#if RGSS_CHIP_565
        const ChipRow& row = chip_row(g, ry, cs, pc);
        if (row.ok) {
          for (const ChipRow::At& c : row.at)
            put565_chip(d, bx0, bx1, c.cx, by - cy, *c.chip);
          continue;
        }
#endif
        for (int rx = 0; rx < g.cols; ++rx) {
          const int cx = rx * kChip - g.ox;
          if (cx + kChip <= bx0 || cx > bx1)
            continue;
          for (int p = 0; p < g.planes; ++p) {
            const int id = g.ids[p * n + ry * g.cols + rx];
            if (id < 0)
              continue;
#if RGSS_CHIP_565
            put565_chip(d, bx0, bx1, cx, by - cy, chip565(id, g, cs, pc));
#else
            put565_chip(d, bx0, bx1, cx, by - cy, id, g, cs, pc);
#endif
          }
        }
      }
      continue;
    }
    if (o.kind == kDeferredText) {
      const DeferredText& t = L.texts[o.sx];
      const uint8_t* c =
          L.text_rows[t.rows].data() + static_cast<size_t>(by - t.top) * 4;
      const uint16_t c565 = static_cast<uint16_t>(
          ((c[2] & 0xF8) << 8) | ((c[1] & 0xFC) << 3) | (c[0] >> 3));
      text_row_each(o, t, L.masks.data() + t.str,
                    static_cast<unsigned>(by - t.top), [&](int px) {
                      if (px >= bx0 && px <= bx1)
                        d[px - bx0] = c565;
                    });
      continue;
    }
#if RGSS_CHIP_565
    if (o.kind == kDeferredBlt) {
      if (const Frame565* f = blt_frame(L, i, o)) {
        put565_frame(d, bx0, bx1, by, o, *f);
        continue;
      }
    }
#endif
    Bitmap tmp{0, 0, kPixelI8, LazyPixels{}};
    const Bitmap& src = deferred_src_pixels(L.srcs[o.src], tmp);
    if (o.kind == kDeferredStretch) {
      put565_stretch(d, bx0, bx1, by, src, L.stretches[o.sx],
                     *pal565_of(src.pal()));
      continue;
    }
    put565_run(d, bx0, bx1, o.dx, o.w, src, o.sx, o.sy + (by - o.dy),
               *pal565_of(src.pal()));
  }
  return true;
}

void view_destroy(View* v) {
  delete static_cast<SpriteView*>(v);
}

}  // namespace gfx
}  // namespace rgss

namespace {
// Invalidates what `obj` shows of b's changed rows (bitmap_changed_rows): the
// rows alone when it draws b through a plain view, whose row y is b's row
// cy + y.
void sprite_invalidate_rows(gfx::Node* obj, const Bitmap& b) {
  if (b.chg_y0 >= b.chg_y1)
    return;
  const SpriteView* v = static_cast<const SpriteView*>(gfx::sprite_view(obj));
  if (b.chg_y1 - b.chg_y0 >= b.height || !v || v->src.get() != &b || v->full) {
    gfx::node_invalidate(obj);
    return;
  }
  gfx::node_invalidate_rows(obj, b.chg_y0 - v->cy, b.chg_y1 - 1 - v->cy);
}
}  // namespace

namespace rgss {
namespace gfx {}  // namespace gfx
}  // namespace rgss

namespace {

// Point the sprite's canvas at the bitmap it should display: the assigned
// bitmap directly, a SpriteView of it (see DRAW_TIME_SPRITE), or -- for a
// transformed sprite that needs effects -- a scratch copy with them baked in,
// kept in @_fx_bitmap. Effects are a snapshot taken here; SpriteShown is what
// notices a rect, tone or colour changed in place afterwards.
void spr_bind_display(mrb_state* M, mrb_value self, gfx::Node* obj) {
  const SpriteShown shown = sprite_shown_now(M, self);
  if (sprite_shown_changed(M, self, shown)) {
    const mrb_value was = mrb_iv_get(M, self, MRB_IVSYM(_shown));
    if (mrb_string_p(was))
      std::memcpy(RSTRING_PTR(was), &shown, sizeof(shown));
    else
      mrb_iv_set(
          M, self, MRB_IVSYM(_shown),
          mrb_str_new(M, reinterpret_cast<const char*>(&shown), sizeof(shown)));
  }
  const mrb_value bmp_v = mrb_iv_get(M, self, MRB_IVSYM(bitmap));
  if (mrb_nil_p(bmp_v)) {
    gfx::sprite_clear(obj);
    return;
  }
  Bitmap& src = DataType<Bitmap>::raw(M, bmp_v);
  // The draw-time path below reads the pixels without settling them.
  ensure_pixels(src);

  SpriteFx f;
  f.mirror = mrb_test(mrb_iv_get(M, self, MRB_IVSYM(mirror)));
  const mrb_value tone_v = mrb_iv_get(M, self, MRB_IVSYM(tone));
  const mrb_value color_v = mrb_iv_get(M, self, MRB_IVSYM(color));
  if (mrb_test(tone_v) && DATA_PTR(tone_v))
    f.tn = DataType<Tone>::get(M, tone_v);
  if (mrb_test(color_v) && DATA_PTR(color_v))
    f.cl = DataType<Color>::get(M, color_v);
  f.has_tone = tone_is_set(f.tn);
  f.has_color = f.cl.alpha != 0;
  // The viewport's tone applies to everything it draws, so it is folded into
  // this composite after the sprite's own tone/colour/flash (RGSS tints the
  // viewport's contents, not its sources).
  f.vtn = viewport_tone(M, mrb_iv_get(M, self, MRB_IVSYM(viewport)));
  f.has_vp_tone = tone_is_set(f.vtn);

  // bush_depth: the bottom N rows are drawn at half opacity, so a character
  // wading through bushes fades out below the waist.
  const mrb_value bush_v = mrb_iv_get(M, self, MRB_IVSYM(bush_depth));
  f.bush = mrb_test(bush_v) ? mrb_as_int(M, bush_v) : 0;

  // flash: a timed colour pulse (Sprite#flash) that decays over its duration,
  // advanced one frame per Sprite#update. A colour flash overlays that colour
  // at a fading alpha; a nil-colour ("empty") flash instead blinks the sprite
  // out and back in.
  const mrb_value fcnt_v = mrb_iv_get(M, self, MRB_IVSYM(flash_count));
  const mrb_value fdur_v = mrb_iv_get(M, self, MRB_IVSYM(flash_duration));
  const mrb_value fcol_v = mrb_iv_get(M, self, MRB_IVSYM(flash_color));
  f.flash_count = mrb_test(fcnt_v) ? mrb_as_int(M, fcnt_v) : 0;
  f.flash_dur = mrb_test(fdur_v) ? mrb_as_int(M, fdur_v) : 0;
  const bool flash_on = f.flash_count > 0 && f.flash_dur > 0;
  f.flash_color_on = flash_on && mrb_test(fcol_v) && DATA_PTR(fcol_v);
  f.flash_empty = flash_on && !f.flash_color_on;
  if (f.flash_color_on)
    f.fcl = DataType<Color>::get(M, fcol_v);
  // Colour flash intensity fades from full (count == duration) to nothing.
  f.fa = f.flash_color_on
             ? static_cast<int>(f.fcl.alpha) * f.flash_count / f.flash_dur
             : 0;

  // src_rect: display only a sub-region of the bitmap (character-animation
  // cells set this every frame). A non-default rect crops to (cx, cy, cw, ch).
  f.cw = src.width;
  f.ch = src.height;
  bool cropped = false;
  const mrb_value sr_v = mrb_iv_get(M, self, MRB_IVSYM(src_rect));
  if (mrb_test(sr_v) && DATA_PTR(sr_v)) {
    Rect& sr = DataType<Rect>::get(M, sr_v);
    if (g_sprite_origin && (sr.width <= 0 || sr.height <= 0)) {
      // An empty rect shows nothing: a gauge at 0.
      gfx::sprite_clear(obj);
      return;
    }
    if (sr.width > 0 && sr.height > 0 &&
        (sr.x != 0 || sr.y != 0 || sr.width != src.width ||
         sr.height != src.height)) {
      f.cx = sr.x;
      f.cy = sr.y;
      f.cw = sr.width;
      f.ch = sr.height;
      cropped = true;
    }
  }
  const bool needs_fx = cropped || f.mirror || f.colour();

  if ((needs_fx || src.indexed() || src.deferred) &&
      draw_time_sprites_enabled() && !gfx::sprite_transformed(obj)) {
    if (SpriteView* v = sprite_view(obj, true)) {
      mrb_iv_set(M, self, MRB_IVSYM(_fx_bitmap), mrb_nil_value());
      v->src = *reinterpret_cast<std::shared_ptr<Bitmap>*>(DATA_PTR(bmp_v));
      v->set_fx(f);
      gfx::sprite_show_view(obj, v, src.direct_format, f.cw, f.ch);
      src.dirty = true;
      return;
    }
  }
  if (SpriteView* v = sprite_view(obj, false))
    v->src.reset();
  settle_for_access(src);

  if (needs_fx) {
    // Reuse the scratch bitmap when its size still matches (src_rect changes
    // every frame, so re-allocating here would churn the GC).
    mrb_value fx_v = mrb_iv_get(M, self, MRB_IVSYM(_fx_bitmap));
    Bitmap* fxp = nullptr;
    if (mrb_test(fx_v) && DATA_PTR(fx_v)) {
      Bitmap& e = DataType<Bitmap>::get(M, fx_v);
      if (e.width == f.cw && e.height == f.ch && e.format == src.direct_format)
        fxp = &e;
    }
    if (!fxp) {
      RClass* bmp_class = mrb_class_get_under_id(
          M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
      fx_v =
          DataType<Bitmap>::make(M, bmp_class, f.cw, f.ch, src.direct_format);
      mrb_iv_set(M, self, MRB_IVSYM(_fx_bitmap), fx_v);
      fxp = &DataType<Bitmap>::get(M, fx_v);
    }
    Bitmap& fx = *fxp;
    const unsigned bpp = pixel_size(fx.format);
    uint8_t* d = fx.buffer.data();
    for (int y = 0; y < f.ch; ++y)
      for (int x = 0; x < f.cw; ++x, d += bpp)
        sprite_fx_pixel(src, f, x, y, bpp, d);
    fx.dirty = true;
    if (fx.buffer.empty())
      gfx::sprite_clear(obj);
    else
      gfx::sprite_set_pixels(obj, fx.buffer.data(), f.cw, f.ch, fx.format);
  } else {
    mrb_iv_set(M, self, MRB_IVSYM(_fx_bitmap), mrb_nil_value());
    // Shown whole, the bitmap itself becomes the canvas buffer. An empty
    // bitmap has no buffer to show; no image source draws the same nothing.
    promote_to_direct(src);
    if (src.buffer.empty())
      gfx::sprite_clear(obj);
    else
      gfx::sprite_set_pixels(obj, src.buffer.data(), src.width, src.height,
                             src.format);
  }
  // Repaint on the next Graphics.update, even if the contents were drawn before
  // the bitmap was attached to this sprite.
  src.dirty = true;
}

static void sprite_sync_shown(mrb_state* M, mrb_value self, gfx::Node* obj) {
  if (sprite_shown_changed(M, self, sprite_shown_now(M, self)))
    spr_bind_display(M, self, obj);
}

mrb_value spr_set_bmp(mrb_state* M, mrb_value self) {
  mrb_value bmp;
  mrb_get_args(M, "o", &bmp);
  return rgss::sprite_bitmap_set_direct(M, self, bmp);
}

// RGSS Sprite#opacity= (0..255). The node's opacity multiplies the bitmap's
// own alpha at blit time, which is exactly RGSS's per-sprite opacity. The value
// is clamped and mirrored into @opacity so the Ruby reader (defaulting to 255)
// returns what was set. A fresh sprite needs no explicit call: a new node is
// fully opaque, matching RGSS's 255 default.
mrb_value spr_set_opacity_body(mrb_state* M, mrb_value self, mrb_int opa);

mrb_value spr_set_opacity_native_body(mrb_state* M,
                                      mrb_value self,
                                      mrb_int opa) {
  return spr_set_opacity_body(M, self, opa);
}

mrb_value spr_set_opacity(mrb_state* M, mrb_value self) {
  mrb_int opa;
  mrb_get_args(M, "i", &opa);
  return spr_set_opacity_native_body(M, self, opa);
}

mrb_value spr_set_opacity_body(mrb_state* M, mrb_value self, mrb_int opa) {
  if (opa < 0)
    opa = 0;
  else if (opa > 255)
    opa = 255;
  gfx::Node* obj = obj_require(M, self);
  // Per-frame render code pokes opacity unconditionally (the screen fade and
  // flash sprites, every idle frame, same value). The backend's setter
  // refreshes -- and so invalidates -- the node without comparing values,
  // and a full-screen sprite invalidated every frame re-renders the whole
  // display: measured ~13ms of the frame on the Android test device. The
  // mirrored ivar is authoritative (every write goes through here), so an
  // equal value can skip the style set entirely.
  mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(opacity));
  if (mrb_fixnum_p(cur) && mrb_fixnum(cur) == opa)
    return self;
  gfx::sprite_set_opacity(obj, static_cast<uint8_t>(opa));
  mrb_iv_set(M, self, MRB_IVSYM(opacity), mrb_fixnum_value(opa));
  return self;
}

// A SpriteView can only be drawn untransformed (see DRAW_TIME_SPRITE), so a
// zoom or rotation that starts or ends one re-binds the sprite.
void spr_retransform(mrb_state* M, mrb_value self, gfx::Node* obj, bool was) {
  if (was != gfx::sprite_transformed(obj))
    spr_bind_display(M, self, obj);
}

// RGSS Sprite#zoom_x= / #zoom_y= (a float multiplier, 1.0 = normal size). A
// sprite node scales its content by an integer factor where gfx::kScaleOne
// (256) == 1.0. Convert the RGSS float to that fixed point and apply it; the
// float is mirrored into @zoom_x/@zoom_y so the Ruby reader (defaulting to 1.0)
// returns it. A fresh sprite is already unscaled, matching RGSS's 1.0 default.
// mruby's "f" coerces an Integer argument (e.g. `zoom_x = 1`) to Float.
mrb_value spr_set_zoom_x_native_body(mrb_state* M,
                                     mrb_value self,
                                     rgss::Real z) {
  if (z < static_cast<rgss::Real>(0))
    z = static_cast<rgss::Real>(0);
  gfx::Node* obj = obj_require(M, self);
  const bool was = gfx::sprite_transformed(obj);
  gfx::sprite_set_scale_x(
      obj, static_cast<uint32_t>(z * static_cast<rgss::Real>(gfx::kScaleOne) +
                                 static_cast<rgss::Real>(0.5)));
  spr_retransform(M, self, obj, was);
  mrb_iv_set(M, self, MRB_IVSYM(zoom_x), rgss::num_value(M, z));
  return self;
}

mrb_value spr_set_zoom_x(mrb_state* M, mrb_value self) {
  mrb_value zv;
  mrb_get_args(M, "o", &zv);
  const rgss::Real z = rgss::num_arg(M, zv);
  return spr_set_zoom_x_native_body(M, self, z);
}

mrb_value spr_set_zoom_y_native_body(mrb_state* M,
                                     mrb_value self,
                                     rgss::Real z) {
  if (z < static_cast<rgss::Real>(0))
    z = static_cast<rgss::Real>(0);
  gfx::Node* obj = obj_require(M, self);
  const bool was = gfx::sprite_transformed(obj);
  gfx::sprite_set_scale_y(
      obj, static_cast<uint32_t>(z * static_cast<rgss::Real>(gfx::kScaleOne) +
                                 static_cast<rgss::Real>(0.5)));
  spr_retransform(M, self, obj, was);
  mrb_iv_set(M, self, MRB_IVSYM(zoom_y), rgss::num_value(M, z));
  return self;
}

mrb_value spr_set_zoom_y(mrb_state* M, mrb_value self) {
  mrb_value zv;
  mrb_get_args(M, "o", &zv);
  const rgss::Real z = rgss::num_arg(M, zv);
  return spr_set_zoom_y_native_body(M, self, z);
}

// RGSS Sprite#angle= (degrees, counter-clockwise, float). A node's rotation
// is in 0.1-degree units, clockwise, normalised to [0, 3600), so negate and
// scale. RGSS rotates about the sprite's (ox, oy) origin, which is the
// sprite's pivot (default 0,0). ox=/oy= set it too; it is set here from the
// @ox/@oy ivars for the makers that ignore the origin (g_sprite_origin). The
// float is mirrored into @angle for the Ruby reader.
mrb_value spr_set_angle_native_body(mrb_state* M,
                                    mrb_value self,
                                    rgss::Real deg) {
  gfx::Node* obj = obj_require(M, self);
  long tenths = ::lround(-deg * static_cast<rgss::Real>(10)) % 3600;
  if (tenths < 0)
    tenths += 3600;
  const mrb_value ox = mrb_iv_get(M, self, MRB_IVSYM(ox));
  const mrb_value oy = mrb_iv_get(M, self, MRB_IVSYM(oy));
  gfx::sprite_set_pivot(
      obj, mrb_nil_p(ox) ? 0 : static_cast<int32_t>(mrb_as_int(M, ox)),
      mrb_nil_p(oy) ? 0 : static_cast<int32_t>(mrb_as_int(M, oy)));
  const bool was = gfx::sprite_transformed(obj);
  gfx::sprite_set_rotation(obj, static_cast<int32_t>(tenths));
  spr_retransform(M, self, obj, was);
  mrb_iv_set(M, self, MRB_IVSYM(angle), rgss::num_value(M, deg));
  return self;
}

mrb_value spr_set_angle(mrb_state* M, mrb_value self) {
  mrb_value degv;
  mrb_get_args(M, "o", &degv);
  const rgss::Real deg = rgss::num_arg(M, degv);
  return spr_set_angle_native_body(M, self, deg);
}

static int32_t iv_int(mrb_state* M, mrb_value self, mrb_sym name) {
  const mrb_value v = mrb_iv_get(M, self, name);
  return mrb_fixnum_p(v) ? static_cast<int32_t>(mrb_fixnum(v)) : 0;
}

// RGSS Sprite#ox= / #oy=: moves the picture so that its (ox, oy) lies at the
// sprite's position, and zoom and angle act about that point. The shift is kept
// in @_origin_x/@_origin_y for object_x_set_direct, which Window shares and
// whose @ox is a scroll position.
mrb_value spr_set_ox(mrb_state* M, mrb_value self) {
  mrb_int ox;
  mrb_get_args(M, "i", &ox);
  gfx::Node* obj = obj_require(M, self);
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(ox));
  if (g_sprite_origin && iv_int(M, self, MRB_IVSYM(_origin_x)) != ox) {
    mrb_iv_set(M, self, MRB_IVSYM(_origin_x), mrb_fixnum_value(ox));
    gfx::sprite_set_pivot(obj, static_cast<int32_t>(ox),
                          iv_int(M, self, MRB_IVSYM(_origin_y)));
    gfx::node_set_x(obj, iv_int(M, self, MRB_IVSYM(x)) - ox);
  }
  return self;
}

mrb_value spr_set_oy(mrb_state* M, mrb_value self) {
  mrb_int oy;
  mrb_get_args(M, "i", &oy);
  gfx::Node* obj = obj_require(M, self);
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(oy));
  if (g_sprite_origin && iv_int(M, self, MRB_IVSYM(_origin_y)) != oy) {
    mrb_iv_set(M, self, MRB_IVSYM(_origin_y), mrb_fixnum_value(oy));
    gfx::sprite_set_pivot(obj, iv_int(M, self, MRB_IVSYM(_origin_x)),
                          static_cast<int32_t>(oy));
    gfx::node_set_y(obj, iv_int(M, self, MRB_IVSYM(y)) - oy);
  }
  return self;
}

// RGSS Sprite#mirror= (horizontal flip). The compositor has no flip, so this
// re-binds the canvas to a flipped scratch copy of the bitmap (or back to the
// bitmap itself) via spr_bind_display.
mrb_value spr_set_mirror_native_body(mrb_state* M, mrb_value self, mrb_bool m) {
  mrb_iv_set(M, self, MRB_IVSYM(mirror), mrb_bool_value(m));
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return self;
}

mrb_value spr_set_mirror(mrb_state* M, mrb_value self) {
  mrb_bool m;
  mrb_get_args(M, "b", &m);
  return spr_set_mirror_native_body(M, self, m);
}

// RGSS Sprite#tone= (a Tone tint) and #color= (a Color overlay). Both are baked
// into the sprite's pixels by spr_bind_display, so assigning one re-composites.
mrb_value spr_set_tone_body(mrb_state* M, mrb_value self, mrb_value v);

mrb_value spr_set_tone_native_body(mrb_state* M, mrb_value self, mrb_value v) {
  return spr_set_tone_body(M, self, v);
}

mrb_value spr_set_tone(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return spr_set_tone_native_body(M, self, v);
}

mrb_value spr_set_tone_body(mrb_state* M, mrb_value self, mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(tone), v);
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return v;
}

mrb_value spr_set_color(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return rgss::sprite_color_set_direct(M, self, v);
}

// RGSS Sprite#src_rect= displays only a sub-rectangle of the bitmap.
mrb_value spr_set_src_rect_native_body(mrb_state* M,
                                       mrb_value self,
                                       mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(src_rect), v);
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return v;
}

mrb_value spr_set_src_rect(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return spr_set_src_rect_native_body(M, self, v);
}

// Per-frame tick: stock scripts (Sprite_Character etc.) mutate src_rect in
// place via `src_rect.set(...)` each frame, which does not call src_rect=, so a
// sprite that uses src_rect re-composites here to pick that up (and any
// tone/color change). An active flash also decays one frame here. Sprites with
// neither need no per-frame work.
mrb_value spr_update(mrb_state* M, mrb_value self) {
  bool recomposite = false;

  // Advance an active flash: it fades one frame per update and clears (dropping
  // its colour) once the duration runs out.
  const mrb_value fcnt = mrb_iv_get(M, self, MRB_IVSYM(flash_count));
  int fc = mrb_test(fcnt) ? mrb_as_int(M, fcnt) : 0;
  if (fc > 0) {
    --fc;
    mrb_iv_set(M, self, MRB_IVSYM(flash_count), mrb_fixnum_value(fc));
    if (fc == 0)
      mrb_iv_set(M, self, MRB_IVSYM(flash_color), mrb_nil_value());
    recomposite = true;
  }

  const mrb_value sr = mrb_iv_get(M, self, MRB_IVSYM(src_rect));
  if (mrb_test(sr) && DATA_PTR(sr)) {
    Rect& r = DataType<Rect>::get(M, sr);
    if (r.width > 0 && r.height > 0)
      recomposite = true;
  }

  if (recomposite) {
    gfx::Node* obj = display_node(self);
    if (obj)
      spr_bind_display(M, self, obj);
  }
  return self;
}

// RGSS Sprite#blend_type= (0 normal, 1 add, 2 subtract, and this engine's own 8
// multiply, 9 overlay, 10 min, 11 max and 256 + n: n / 255 of the way from
// normal to add) maps onto the sprite node's blend mode, which the
// backend uses when drawing it over the scene.
mrb_value spr_set_blend_type_native_body(mrb_state* M,
                                         mrb_value self,
                                         mrb_int t) {
  gfx::Blend mode = gfx::Blend::kNormal;
  if (t == 1)
    mode = gfx::Blend::kAdd;
  else if (t == 2)
    mode = gfx::Blend::kSubtract;
  else if (t == 8)
    mode = gfx::Blend::kMultiply;
  else if (t == 9)
    mode = gfx::Blend::kOverlay;
  else if (t == 10)
    mode = gfx::Blend::kMin;
  else if (t == 11)
    mode = gfx::Blend::kMax;
  else if (t > 255 && t < 512)
    mode = gfx::Blend::kShare;
  gfx::Node* obj = obj_require(M, self);
  gfx::sprite_set_blend(
      obj, mode,
      mode == gfx::Blend::kShare ? static_cast<uint8_t>(t - 256) : 0);
  mrb_iv_set(M, self, MRB_IVSYM(blend_type), mrb_fixnum_value(t));
  return self;
}

mrb_value spr_set_blend_type(mrb_state* M, mrb_value self) {
  mrb_int t;
  mrb_get_args(M, "i", &t);
  return spr_set_blend_type_native_body(M, self, t);
}

// Sprite#_nearest=(on): zoomed and turned without mixing neighbouring pixels.
mrb_value spr_set_nearest(mrb_state* M, mrb_value self) {
  mrb_bool on;
  mrb_get_args(M, "b", &on);
  gfx::sprite_set_nearest(obj_require(M, self), on);
  return self;
}

// RGSS Sprite#bush_depth= fades the bottom N rows of the sprite; baked into the
// composite by spr_bind_display, so assigning it re-composites.
mrb_value spr_set_bush_depth_native_body(mrb_state* M,
                                         mrb_value self,
                                         mrb_int d) {
  mrb_iv_set(M, self, MRB_IVSYM(bush_depth), mrb_fixnum_value(d));
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return self;
}

mrb_value spr_set_bush_depth(mrb_state* M, mrb_value self) {
  mrb_int d;
  mrb_get_args(M, "i", &d);
  return spr_set_bush_depth_native_body(M, self, d);
}

// RGSS Sprite#flash(color, duration) starts a timed colour pulse; a nil colour
// is an "empty" flash that blinks the sprite out. The state is baked into the
// composite by spr_bind_display and decayed each frame by spr_update.
mrb_value spr_flash(mrb_state* M, mrb_value self) {
  mrb_value color;
  mrb_int duration;
  mrb_get_args(M, "oi", &color, &duration);
  return rgss::sprite_flash_direct(M, self, color, duration);
}

mrb_value obj_set_x(mrb_state* M, mrb_value self) {
  mrb_int x;
  mrb_get_args(M, "i", &x);
  return rgss::object_x_set_direct(M, self, x);
}

mrb_value obj_set_y(mrb_state* M, mrb_value self) {
  mrb_int y;
  mrb_get_args(M, "i", &y);
  return rgss::object_y_set_direct(M, self, y);
}

mrb_value obj_set_z(mrb_state* M, mrb_value self) {
  mrb_int z;
  mrb_get_args(M, "i", &z);
  return rgss::object_z_set_direct(M, self, z);
}

// Shared visible= for Sprite and Viewport: a hidden node also hides its
// whole child subtree, so hiding a Viewport hides everything drawn in it.
mrb_value obj_set_visible(mrb_state* M, mrb_value self) {
  mrb_bool v;
  mrb_get_args(M, "b", &v);
  return rgss::object_visible_set_direct(M, self, v);
}

mrb_value obj_visible(mrb_state* M, mrb_value self) {
  mrb_value v = mrb_iv_get(M, self, MRB_IVSYM(visible));
  return mrb_nil_p(v) ? mrb_true_value() : v;
}

#if !defined(WIO_TERMINAL)  // Plane: dead weight on wio, no Ruby path ever
                            // instantiates it
// ---- Plane ----------------------------------------------------------------

// Redraw the plane's canvas: fill it by tiling the source bitmap, wrapping the
// ox/oy scroll around the bitmap's size. The canvas buffer is a scratch Bitmap
// (@_plane_canvas) sized to the viewport; bmp_read/bmp_put bridge any source /
// canvas format difference. The canvas is invalidated directly (its backing
// buffer is not the sprite @bitmap that Graphics.update's dirty sweep watches).
void plane_retile(mrb_state* M, mrb_value self) {
  gfx::Node* obj = display_node(self);
  if (!obj)
    return;
  const mrb_value canvas_v = mrb_iv_get(M, self, MRB_IVSYM(_plane_canvas));
  if (mrb_nil_p(canvas_v))
    return;
  Bitmap& dst = DataType<Bitmap>::get(M, canvas_v);
  const mrb_value bmp_v = mrb_iv_get(M, self, MRB_IVSYM(bitmap));
  if (mrb_nil_p(bmp_v)) {
    std::fill(dst.buffer.begin(), dst.buffer.end(), static_cast<uint8_t>(0));
    gfx::node_invalidate(obj);
    return;
  }
  Bitmap& src = DataType<Bitmap>::get(M, bmp_v);
  if (src.width <= 0 || src.height <= 0) {
    std::fill(dst.buffer.begin(), dst.buffer.end(), static_cast<uint8_t>(0));
    gfx::node_invalidate(obj);
    return;
  }
  const mrb_int ox = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(ox)));
  const mrb_int oy = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(oy)));

  // zoom_x/zoom_y scale the tiled pattern (nearest-neighbour): a zoom of 2.0
  // samples the source at half the rate, so the bitmap appears twice as large.
  // A non-positive or absent zoom is treated as 1.0 (the fast integer path).
  const mrb_value zx_v = mrb_iv_get(M, self, MRB_IVSYM(zoom_x));
  const mrb_value zy_v = mrb_iv_get(M, self, MRB_IVSYM(zoom_y));
  rgss::Real zx =
      mrb_test(zx_v) ? rgss::num_arg(M, zx_v) : static_cast<rgss::Real>(1);
  rgss::Real zy =
      mrb_test(zy_v) ? rgss::num_arg(M, zy_v) : static_cast<rgss::Real>(1);
  if (zx <= 0.0)
    zx = 1.0;
  if (zy <= 0.0)
    zy = 1.0;
  const bool scaled = zx != 1.0 || zy != 1.0;

  // Tone (grey desaturation + RGB offset) and colour overlay are baked into the
  // tiled buffer per pixel, the same way Sprite does — so a tinted fog/parallax
  // Plane renders its tint. (Same maths as spr_bind_display.)
  const mrb_value tone_v = mrb_iv_get(M, self, MRB_IVSYM(tone));
  const mrb_value color_v = mrb_iv_get(M, self, MRB_IVSYM(color));
  Tone tn{};
  Color cl{0, 0, 0, 0};
  if (mrb_test(tone_v) && DATA_PTR(tone_v))
    tn = DataType<Tone>::get(M, tone_v);
  if (mrb_test(color_v) && DATA_PTR(color_v))
    cl = DataType<Color>::get(M, color_v);
  const bool has_tone = tone_is_set(tn);
  const bool has_color = cl.alpha != 0;
  const int ca = static_cast<int>(cl.alpha);
  // ...and then the viewport's tone over the result, as for a sprite.
  const Tone vtn = viewport_tone(M, mrb_iv_get(M, self, MRB_IVSYM(viewport)));
  const bool has_vp_tone = tone_is_set(vtn);

  for (int y = 0; y < dst.height; ++y) {
    const int syb = scaled ? static_cast<int>(std::floor((y + oy) / zy))
                           : static_cast<int>(y + oy);
    const int sy = (syb % src.height + src.height) % src.height;
    for (int x = 0; x < dst.width; ++x) {
      const int sxb = scaled ? static_cast<int>(std::floor((x + ox) / zx))
                             : static_cast<int>(x + ox);
      const int sx = (sxb % src.width + src.width) % src.width;
      int r, g, b, a;
      bmp_read(src, sx, sy, r, g, b, a);
      if (has_tone)
        apply_tone_px(r, g, b, tn);
      if (has_color) {
        r = clamp_byte(r + (static_cast<int>(cl.red) - r) * ca / 255);
        g = clamp_byte(g + (static_cast<int>(cl.green) - g) * ca / 255);
        b = clamp_byte(b + (static_cast<int>(cl.blue) - b) * ca / 255);
      }
      if (has_vp_tone)
        apply_tone_px(r, g, b, vtn);
      bmp_put(dst, x, y, r, g, b, a);
    }
  }
  gfx::node_invalidate(obj);
}

mrb_value plane_init(mrb_state* M, mrb_value self) {
  mrb_value vp = mrb_nil_value();
  mrb_get_args(M, "|o", &vp);

  mrb_int w = 0, h = 0;
  if (mrb_nil_p(vp)) {
    int32_t dw, dh;
    gfx::display_size(get_display(M), dw, dh);
    w = dw;
    h = dh;
  } else {
    Rect& r = DataType<Rect>::get(M, mrb_iv_get(M, vp, MRB_IVSYM(rect)));
    w = r.width;
    h = r.height;
  }
  if (w <= 0)
    w = 1;
  if (h <= 0)
    h = 1;

  display_init(M, self, &plane_type);
  gfx::Node* c = gfx::sprite_new(parent_object(M, vp));
  wrap_node(M, self, c);
  register_zobj(M, self);
  gfx::node_set_pos(c, 0, 0);

  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value canvas_v =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& canvas = DataType<Bitmap>::get(M, canvas_v);
  std::fill(canvas.buffer.begin(), canvas.buffer.end(),
            static_cast<uint8_t>(0));
  gfx::sprite_set_pixels(c, canvas.buffer.data(), w, h, kPixelARGB8888);

  // Hold the canvas buffer (a Bitmap) and the viewport on the plane so the GC
  // keeps them alive for its lifetime.
  mrb_iv_set(M, self, MRB_IVSYM(_plane_canvas), canvas_v);
  mrb_iv_set(M, self, MRB_IVSYM(viewport), vp);
  mrb_iv_set(M, self, MRB_IVSYM(bitmap), mrb_nil_value());
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(0));
  return self;
}

mrb_value plane_set_bmp_native_body(mrb_state* M,
                                    mrb_value self,
                                    mrb_value bmp) {
  mrb_iv_set(M, self, MRB_IVSYM(bitmap), bmp);
  plane_retile(M, self);
  return bmp;
}

mrb_value plane_set_bmp(mrb_state* M, mrb_value self) {
  mrb_value bmp;
  mrb_get_args(M, "o", &bmp);
  return plane_set_bmp_native_body(M, self, bmp);
}

// Same same-value guard as Tilemap#ox=/#oy= (see the comment there): real
// RGSS reassigns a Plane's ox/oy every frame regardless of whether it moved
// (a fog/parallax layer scrolling with the map), and this engine's retile is
// a CPU-side re-composite rather than a cheap draw-time offset, so without
// this guard a stationary Plane still pays a full retile every frame.
mrb_value plane_set_ox_native_body(mrb_state* M, mrb_value self, mrb_int ox) {
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(ox));
  if (mrb_fixnum_p(cur) && mrb_fixnum(cur) == ox)
    return self;
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(ox));
  plane_retile(M, self);
  return self;
}

mrb_value plane_set_ox(mrb_state* M, mrb_value self) {
  mrb_int ox;
  mrb_get_args(M, "i", &ox);
  return plane_set_ox_native_body(M, self, ox);
}

mrb_value plane_set_oy_native_body(mrb_state* M, mrb_value self, mrb_int oy) {
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(oy));
  if (mrb_fixnum_p(cur) && mrb_fixnum(cur) == oy)
    return self;
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(oy));
  plane_retile(M, self);
  return self;
}

mrb_value plane_set_oy(mrb_state* M, mrb_value self) {
  mrb_int oy;
  mrb_get_args(M, "i", &oy);
  return plane_set_oy_native_body(M, self, oy);
}

// Plane#tone= / #color= tint the tiled buffer (baked in by plane_retile), so a
// fog/parallax Plane re-tiles with its new tint on assign.
mrb_value plane_set_tone_native_body(mrb_state* M,
                                     mrb_value self,
                                     mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(tone), v);
  plane_retile(M, self);
  return v;
}

mrb_value plane_set_tone(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return plane_set_tone_native_body(M, self, v);
}

mrb_value plane_set_color(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return rgss::plane_color_set_direct(M, self, v);
}

// Plane#zoom_x= / #zoom_y= scale the tiled pattern; plane_retile samples the
// source at the reciprocal rate, so assigning a zoom re-tiles.
mrb_value plane_set_zoom_x_native_body(mrb_state* M, mrb_value self, double z) {
  mrb_iv_set(M, self, MRB_IVSYM(zoom_x), rgss::num_value(M, z));
  plane_retile(M, self);
  return self;
}

mrb_value plane_set_zoom_x(mrb_state* M, mrb_value self) {
  mrb_value zv;
  mrb_get_args(M, "o", &zv);
  const double z = rgss::num_arg(M, zv);
  return plane_set_zoom_x_native_body(M, self, z);
}

mrb_value plane_set_zoom_y_native_body(mrb_state* M, mrb_value self, double z) {
  mrb_iv_set(M, self, MRB_IVSYM(zoom_y), rgss::num_value(M, z));
  plane_retile(M, self);
  return self;
}

mrb_value plane_set_zoom_y(mrb_state* M, mrb_value self) {
  mrb_value zv;
  mrb_get_args(M, "o", &zv);
  const double z = rgss::num_arg(M, zv);
  return plane_set_zoom_y_native_body(M, self, z);
}
#endif  // !defined(WIO_TERMINAL)

// ---- Tilemap --------------------------------------------------------------

// Tilemap and Window are compiled out on wio: its only maker,
// RPG2k, draws with its own tilemap and RPG2k::Window. The classes stay, with
// an initialize that raises (not_compiled_init).
#if !defined(WIO_TERMINAL)

// One RGSS map tile is 32x32 px; a tileset is 8 tiles (256 px) wide.
static const int TILE_SIZE = 32;
static const int TILESET_COLS = 8;

// Alpha-blended copy of a src region into dst (used to stack the map's tile
// layers, where upper-layer tiles are partly transparent).
static void blit_blend(Bitmap& dst,
                       int dx,
                       int dy,
                       const Bitmap& src,
                       int sx,
                       int sy,
                       int sw,
                       int sh) {
  for (int j = 0; j < sh; ++j) {
    const int ry = dy + j, syy = sy + j;
    if (ry < 0 || ry >= dst.height || syy < 0 || syy >= src.height)
      continue;
    for (int i = 0; i < sw; ++i) {
      const int rx = dx + i, sxx = sx + i;
      if (rx < 0 || rx >= dst.width || sxx < 0 || sxx >= src.width)
        continue;
      int r, g, b, a;
      bmp_read(src, sxx, syy, r, g, b, a);
      if (a <= 0)
        continue;
      if (a >= 255) {
        bmp_put(dst, rx, ry, r, g, b, 255);
        continue;
      }
      int dr, dg, db, da;
      bmp_read(dst, rx, ry, dr, dg, db, da);
      const int inv = 255 - a;
      bmp_put(dst, rx, ry, (r * a + dr * inv) / 255, (g * a + dg * inv) / 255,
              (b * a + db * inv) / 255, std::max(da, a));
    }
  }
}

// RMXP autotile quad table: 48 shapes x 4 quads (TL, TR, BL, BR), each the
// source (x,y) of a 16x16 piece in the 96x128 autotile bitmap. Derived from
// mkxp (Ancurio/mkxp, src/autotiles.cpp); the .5 texel-centre offsets there are
// floored for CPU sampling.
static const int AUTOTILE_QUADS[48][4][2] = {
    {{32, 64}, {48, 64}, {32, 80}, {48, 80}},
    {{64, 0}, {48, 64}, {32, 80}, {48, 80}},
    {{32, 64}, {80, 0}, {32, 80}, {48, 80}},
    {{64, 0}, {80, 0}, {32, 80}, {48, 80}},
    {{32, 64}, {48, 64}, {32, 80}, {80, 16}},
    {{64, 0}, {48, 64}, {32, 80}, {80, 16}},
    {{32, 64}, {80, 0}, {32, 80}, {80, 16}},
    {{64, 0}, {80, 0}, {32, 80}, {80, 16}},
    {{32, 64}, {48, 64}, {64, 16}, {48, 80}},
    {{64, 0}, {48, 64}, {64, 16}, {48, 80}},
    {{32, 64}, {80, 0}, {64, 16}, {48, 80}},
    {{64, 0}, {80, 0}, {64, 16}, {48, 80}},
    {{32, 64}, {48, 64}, {64, 16}, {80, 16}},
    {{64, 0}, {48, 64}, {64, 16}, {80, 16}},
    {{32, 64}, {80, 0}, {64, 16}, {80, 16}},
    {{64, 0}, {80, 0}, {64, 16}, {80, 16}},
    {{0, 64}, {16, 64}, {0, 80}, {16, 80}},
    {{0, 64}, {80, 0}, {0, 80}, {16, 80}},
    {{0, 64}, {16, 64}, {0, 80}, {80, 16}},
    {{0, 64}, {80, 0}, {0, 80}, {80, 16}},
    {{32, 32}, {48, 32}, {32, 48}, {48, 48}},
    {{32, 32}, {48, 32}, {32, 48}, {80, 16}},
    {{32, 32}, {48, 32}, {64, 16}, {48, 48}},
    {{32, 32}, {48, 32}, {64, 16}, {80, 16}},
    {{64, 64}, {80, 64}, {64, 80}, {80, 80}},
    {{64, 64}, {80, 64}, {64, 16}, {80, 80}},
    {{64, 0}, {80, 64}, {64, 80}, {80, 80}},
    {{64, 0}, {80, 64}, {64, 16}, {80, 80}},
    {{32, 96}, {48, 96}, {32, 112}, {48, 112}},
    {{64, 0}, {48, 96}, {32, 112}, {48, 112}},
    {{32, 96}, {80, 0}, {32, 112}, {48, 112}},
    {{64, 0}, {80, 0}, {32, 112}, {48, 112}},
    {{0, 64}, {80, 64}, {0, 80}, {80, 80}},
    {{32, 32}, {48, 32}, {32, 112}, {48, 112}},
    {{0, 32}, {16, 32}, {0, 48}, {16, 48}},
    {{0, 32}, {16, 32}, {0, 48}, {80, 16}},
    {{64, 32}, {80, 32}, {64, 48}, {80, 48}},
    {{64, 32}, {80, 32}, {64, 16}, {80, 48}},
    {{64, 96}, {80, 96}, {64, 112}, {80, 112}},
    {{64, 0}, {80, 96}, {64, 112}, {80, 112}},
    {{0, 96}, {16, 96}, {0, 112}, {16, 112}},
    {{0, 96}, {80, 0}, {0, 112}, {16, 112}},
    {{0, 32}, {80, 32}, {0, 48}, {80, 48}},
    {{0, 32}, {16, 32}, {0, 112}, {16, 112}},
    {{0, 96}, {80, 96}, {0, 112}, {80, 112}},
    {{64, 32}, {80, 32}, {64, 112}, {80, 112}},
    {{0, 32}, {80, 32}, {0, 112}, {80, 112}},
    {{0, 0}, {16, 0}, {0, 16}, {16, 16}},
};

// Destination offsets of the four autotile quads within a 32x32 tile, in the
// table's TL, TR, BL, BR order.
static const int AUTOTILE_QUAD_OFF[4][2] = {{0, 0}, {16, 0}, {0, 16}, {16, 16}};

// One autotile animation frame is 96px wide (3 tiles); animated autotiles pack
// several such frames left to right.
static const int AUTOTILE_FRAME_W = 96;

// ---- RPG Maker VX / VX Ace tile geometry ----------------------------------
//
// VX replaced XP's single tileset + seven autotiles with nine sheets (A1-A5,
// B-E) and packed everything into one tile id space, which `RPG::Map#data`
// stores and `RPG::Tileset#flags` describes:
//
//   0..255 B, 256..511 C, 512..767 D, 768..1023 E   plain tiles
//   1536.. A5                                        plain tiles
//   2048.. A1 (water/waterfall), 2816.. A2 (ground),
//   4352.. A3 (buildings), 5888.. A4 (walls)         autotiles, 48 shapes each
//
// An autotile id encodes both *which* autotile (kind) and *which of the 48
// edge shapes* it is drawn as; each shape is four 16x16 quarter-tiles taken
// from the sheet at an offset that depends on the family. The three quad tables
// and the family offsets below are ported from the MIT-licensed RPG Maker MV
// corescript (rpgtkoolmv/corescript, js/rpg_core/Tilemap.js), which inherited
// VX Ace's tile system unchanged -- the same provenance as the RMXP quads
// above, which came from mkxp.
//
// The geometry is pure arithmetic, so it is also exposed to Ruby as
// Tilemap.vx_tile_quads and pinned by mruby-rgss/test (the drawing itself needs
// a display the test binary has not got).

// Tile id boundaries (Tilemap.TILE_ID_* in the corescript).
static const int VX_TILE_ID_A5 = 1536;
static const int VX_TILE_ID_A1 = 2048;
static const int VX_TILE_ID_A2 = 2816;
static const int VX_TILE_ID_A3 = 4352;
static const int VX_TILE_ID_A4 = 5888;
static const int VX_TILE_ID_MAX = 8192;

// Quarter-tile (column, row) of each of the four quads (TL, TR, BL, BR) making
// up one of the 48 floor shapes, in half-tile units from the autotile's origin.
static const int VX_FLOOR_QUADS[48][4][2] = {
    {{2, 4}, {1, 4}, {2, 3}, {1, 3}}, {{2, 0}, {1, 4}, {2, 3}, {1, 3}},
    {{2, 4}, {3, 0}, {2, 3}, {1, 3}}, {{2, 0}, {3, 0}, {2, 3}, {1, 3}},
    {{2, 4}, {1, 4}, {2, 3}, {3, 1}}, {{2, 0}, {1, 4}, {2, 3}, {3, 1}},
    {{2, 4}, {3, 0}, {2, 3}, {3, 1}}, {{2, 0}, {3, 0}, {2, 3}, {3, 1}},
    {{2, 4}, {1, 4}, {2, 1}, {1, 3}}, {{2, 0}, {1, 4}, {2, 1}, {1, 3}},
    {{2, 4}, {3, 0}, {2, 1}, {1, 3}}, {{2, 0}, {3, 0}, {2, 1}, {1, 3}},
    {{2, 4}, {1, 4}, {2, 1}, {3, 1}}, {{2, 0}, {1, 4}, {2, 1}, {3, 1}},
    {{2, 4}, {3, 0}, {2, 1}, {3, 1}}, {{2, 0}, {3, 0}, {2, 1}, {3, 1}},
    {{0, 4}, {1, 4}, {0, 3}, {1, 3}}, {{0, 4}, {3, 0}, {0, 3}, {1, 3}},
    {{0, 4}, {1, 4}, {0, 3}, {3, 1}}, {{0, 4}, {3, 0}, {0, 3}, {3, 1}},
    {{2, 2}, {1, 2}, {2, 3}, {1, 3}}, {{2, 2}, {1, 2}, {2, 3}, {3, 1}},
    {{2, 2}, {1, 2}, {2, 1}, {1, 3}}, {{2, 2}, {1, 2}, {2, 1}, {3, 1}},
    {{2, 4}, {3, 4}, {2, 3}, {3, 3}}, {{2, 4}, {3, 4}, {2, 1}, {3, 3}},
    {{2, 0}, {3, 4}, {2, 3}, {3, 3}}, {{2, 0}, {3, 4}, {2, 1}, {3, 3}},
    {{2, 4}, {1, 4}, {2, 5}, {1, 5}}, {{2, 0}, {1, 4}, {2, 5}, {1, 5}},
    {{2, 4}, {3, 0}, {2, 5}, {1, 5}}, {{2, 0}, {3, 0}, {2, 5}, {1, 5}},
    {{0, 4}, {3, 4}, {0, 3}, {3, 3}}, {{2, 2}, {1, 2}, {2, 5}, {1, 5}},
    {{0, 2}, {1, 2}, {0, 3}, {1, 3}}, {{0, 2}, {1, 2}, {0, 3}, {3, 1}},
    {{2, 2}, {3, 2}, {2, 3}, {3, 3}}, {{2, 2}, {3, 2}, {2, 1}, {3, 3}},
    {{2, 4}, {3, 4}, {2, 5}, {3, 5}}, {{2, 0}, {3, 4}, {2, 5}, {3, 5}},
    {{0, 4}, {1, 4}, {0, 5}, {1, 5}}, {{0, 4}, {3, 0}, {0, 5}, {1, 5}},
    {{0, 2}, {3, 2}, {0, 3}, {3, 3}}, {{0, 2}, {1, 2}, {0, 5}, {1, 5}},
    {{0, 4}, {3, 4}, {0, 5}, {3, 5}}, {{2, 2}, {3, 2}, {2, 5}, {3, 5}},
    {{0, 2}, {3, 2}, {0, 5}, {3, 5}}, {{0, 0}, {1, 0}, {0, 1}, {1, 1}},
};

// Walls (A3, and the odd rows of A4) have 16 shapes instead of 48.
static const int VX_WALL_QUADS[16][4][2] = {
    {{2, 2}, {1, 2}, {2, 1}, {1, 1}}, {{0, 2}, {1, 2}, {0, 1}, {1, 1}},
    {{2, 0}, {1, 0}, {2, 1}, {1, 1}}, {{0, 0}, {1, 0}, {0, 1}, {1, 1}},
    {{2, 2}, {3, 2}, {2, 1}, {3, 1}}, {{0, 2}, {3, 2}, {0, 1}, {3, 1}},
    {{2, 0}, {3, 0}, {2, 1}, {3, 1}}, {{0, 0}, {3, 0}, {0, 1}, {3, 1}},
    {{2, 2}, {1, 2}, {2, 3}, {1, 3}}, {{0, 2}, {1, 2}, {0, 3}, {1, 3}},
    {{2, 0}, {1, 0}, {2, 3}, {1, 3}}, {{0, 0}, {1, 0}, {0, 3}, {1, 3}},
    {{2, 2}, {3, 2}, {2, 3}, {3, 3}}, {{0, 2}, {3, 2}, {0, 3}, {3, 3}},
    {{2, 0}, {3, 0}, {2, 3}, {3, 3}}, {{0, 0}, {3, 0}, {0, 3}, {3, 3}},
};

// A waterfall (the odd A1 kinds) has 4.
static const int VX_WATERFALL_QUADS[4][4][2] = {
    {{2, 0}, {1, 0}, {2, 1}, {1, 1}},
    {{0, 0}, {1, 0}, {0, 1}, {1, 1}},
    {{2, 0}, {3, 0}, {2, 1}, {3, 1}},
    {{0, 0}, {3, 0}, {0, 1}, {3, 1}},
};

// One 16x16 piece (or, for a table tile's split quad, 16x8) of a VX tile: which
// sheet it comes from, where in that sheet, and where in the 32x32 destination
// tile it goes.
struct VXQuad {
  int sheet, sx, sy, dx, dy, w, h;
};

// Decode a VX / VX Ace tile id into the pieces that draw it, writing them to
// `out` (at most 8, for a table tile whose quads are split) and returning how
// many. `frame` animates A1 (water surface / waterfall); `table` is the A2
// "table" flag (RPG::Tileset#flags bit 0x80), which redraws the tile's middle
// rows from the counter row so a table/counter edge shows its side.
//
// Mirrors Tilemap#_drawNormalTile / #_drawAutotile in the MV corescript,
// including its "a shape outside the family's table draws nothing" behaviour
// (walls have 16 shapes and waterfalls 4, against the floor's 48).
int vx_tile_quads(int tile_id, int frame, bool table, VXQuad out[8]) {
  if (tile_id <= 0 || tile_id >= VX_TILE_ID_MAX)
    return 0;
  const int half = TILE_SIZE / 2;

  // Plain tiles: A5 is sheet 4, the B/C/D/E pages are sheets 5..8.
  if (tile_id < VX_TILE_ID_A1) {
    const int sheet = tile_id >= VX_TILE_ID_A5 ? 4 : 5 + tile_id / 256;
    // 1024..1535 fall past the E page and short of A5: no sheet holds them, and
    // the corescript draws nothing for such an id (its bitmaps[9] is
    // undefined).
    if (sheet > 8)
      return 0;
    const int sx = (tile_id / 128 % 2 * 8 + tile_id % 8) * TILE_SIZE;
    const int sy = (tile_id % 256 / 8 % 16) * TILE_SIZE;
    out[0] = VXQuad{sheet, sx, sy, 0, 0, TILE_SIZE, TILE_SIZE};
    return 1;
  }

  // Autotiles: the id carries both the autotile (kind) and one of the shapes.
  const int kind = (tile_id - VX_TILE_ID_A1) / 48;
  const int shape = (tile_id - VX_TILE_ID_A1) % 48;
  const int tx = kind % 8;
  const int ty = kind / 8;
  int sheet = 0, bx = 0, by = 0;
  const int (*quad_table)[4][2] = VX_FLOOR_QUADS;
  int shape_count = 48;
  bool is_table = false;

  if (tile_id < VX_TILE_ID_A2) {
    // A1: water surfaces animate over three frames in a 0,1,2,1 cycle, and the
    // odd kinds are waterfalls with their own three-frame cycle and table.
    static const int kWaterSurface[4] = {0, 1, 2, 1};
    const int surface = kWaterSurface[((frame % 4) + 4) % 4];
    sheet = 0;
    if (kind == 0) {
      bx = surface * 2;
      by = 0;
    } else if (kind == 1) {
      bx = surface * 2;
      by = 3;
    } else if (kind == 2) {
      bx = 6;
      by = 0;
    } else if (kind == 3) {
      bx = 6;
      by = 3;
    } else {
      bx = tx / 4 * 8;
      by = ty * 6 + tx / 2 % 2 * 3;
      if (kind % 2 == 0) {
        bx += surface * 2;
      } else {
        bx += 6;
        quad_table = VX_WATERFALL_QUADS;
        shape_count = 4;
        by += ((frame % 3) + 3) % 3;
      }
    }
  } else if (tile_id < VX_TILE_ID_A3) {
    sheet = 1;
    bx = tx * 2;
    by = (ty - 2) * 3;
    is_table = table;
  } else if (tile_id < VX_TILE_ID_A4) {
    sheet = 2;
    bx = tx * 2;
    by = (ty - 6) * 2;
    quad_table = VX_WALL_QUADS;
    shape_count = 16;
  } else {
    sheet = 3;
    bx = tx * 2;
    // A4 alternates ground rows (three half-tiles tall) and wall rows (two), so
    // the row offset advances by 2.5 with a half-row shift on the wall rows:
    // floor((ty - 10) * 2.5 + (ty odd ? 0.5 : 0)).
    by = ((ty - 10) * 5 + (ty % 2 == 1 ? 1 : 0)) / 2;
    if (ty % 2 == 1) {
      quad_table = VX_WALL_QUADS;
      shape_count = 16;
    }
  }

  if (shape >= shape_count)
    return 0;

  int n = 0;
  for (int i = 0; i < 4; ++i) {
    const int qsx = quad_table[shape][i][0];
    const int qsy = quad_table[shape][i][1];
    const int sx = (bx * 2 + qsx) * half;
    const int sy = (by * 2 + qsy) * half;
    const int dx = (i % 2) * half;
    const int dy = (i / 2) * half;
    if (is_table && (qsy == 1 || qsy == 5)) {
      // A table tile's middle rows come from the counter row, with the original
      // strip drawn over the bottom half so the edge reads as a side.
      static const int kTableX[4] = {0, 3, 2, 1};
      const int qsx2 = qsy == 1 ? kTableX[qsx % 4] : qsx;
      out[n++] = VXQuad{
          sheet, (bx * 2 + qsx2) * half, (by * 2 + 3) * half, dx, dy, half,
          half};
      out[n++] = VXQuad{sheet, sx, sy, dx, dy + half / 2, half, half / 2};
    } else {
      out[n++] = VXQuad{sheet, sx, sy, dx, dy, half, half};
    }
  }
  return n;
}

// A table (A2, `flags` bit 0x80) tile grows a short "leg" that spills 8px past
// its own 32x32 box into the map row below it -- RMXP/VX Ace's authentic
// table/counter look (a plain flat edge would stop dead at the tile boundary).
// Ported from mkxp's TileAtlasVX::readAutotileA2 (the real VX/VX Ace tile
// renderer, GPLv2 -- MV's corescript inherited the tile *geometry* from VX Ace
// unchanged, per the comment above vx_tile_quads, but drives this particular
// effect through a different, JS-only mechanism, so mkxp is the reference
// here instead).
//
// A leg exists on the bottom-left / bottom-right corner exactly when that
// corner would already trigger vx_tile_quads's own same-cell "counter row"
// substitution above (qsy == 1 or 5) -- confirmed by cross-checking every one
// of mkxp's 48 shapes' leg source coordinates against VX_FLOOR_QUADS: all 54
// legs across the 48 shapes matched that corner's own (unsubstituted) quad
// position exactly. So a leg's source is simply that corner's natural,
// non-substituted (sx, sy) -- the same value vx_tile_quads's substitution
// branch already computes and calls sx/sy there -- redrawn 16x16 (not the
// substitution's 16x8 strip) at dy = TILE_SIZE - half/2, which lands its top
// 8px over the tile's own bottom edge and its bottom 8px one map row down.
//
// Unlike MV's neighbour-examining _drawTableEdge, this needs no lookup of the
// tile below: mkxp draws every table tile's leg unconditionally (no
// suppression when the tile below is itself a table), so the leg is a pure
// function of the owning tile's own id. The caller (tilemap_refresh_vx) must
// still draw legs in a pass that runs after every plain tile of the same
// layer, or a tile in the row below would be painted back over the leg.
int vx_table_leg_quads(int tile_id, VXQuad out[2]) {
  if (tile_id < VX_TILE_ID_A2 || tile_id >= VX_TILE_ID_A3)
    return 0;
  const int half = TILE_SIZE / 2;
  const int kind = (tile_id - VX_TILE_ID_A1) / 48;
  const int shape = (tile_id - VX_TILE_ID_A1) % 48;
  if (shape >= 48)
    return 0;
  const int tx = kind % 8, ty = kind / 8;
  const int bx = tx * 2, by = (ty - 2) * 3;
  static const int kCorner[2] = {2, 3};  // BL, BR -- VX_FLOOR_QUADS index
  int n = 0;
  for (int c = 0; c < 2; ++c) {
    const int qsx = VX_FLOOR_QUADS[shape][kCorner[c]][0];
    const int qsy = VX_FLOOR_QUADS[shape][kCorner[c]][1];
    if (qsy != 1 && qsy != 5)
      continue;
    const int sx = (bx * 2 + qsx) * half;
    const int sy = (by * 2 + qsy) * half;
    const int dx = c == 0 ? 0 : half;
    out[n++] = VXQuad{/*sheet=*/1,          sx,   sy,  dx,
                      TILE_SIZE - half / 2, half, half};
  }
  return n;
}

// z of the priority "above" layer (see the split in tilemap_refresh). INTERIM:
// a single flat layer above the characters is only an approximation of RMXP's
// per-row priority interleaving — it puts *every* priority tile above *every*
// character, rather than only the ones on lower rows.
//
// The z formula is no longer a guess: RMXP's own Game_Character#screen_z
// (read out of the test bed's Scripts.rxdata) is
//
//     z = (real_y - display_y + 3) / 4 + 32          // the on-screen pixel y
//     z += priorities[tile_id] * 32                  // ... for a tile
//
// so a character's z *is* its screen y, and a priority-n tile sorts as though
// it stood n rows lower. In map units that is (ty + prio) * 32 + 32 - oy, which
// is what a per-row strip must use; @always_on_top returns 999, the ceiling
// those strips have to stay under.
//
// The constant below is the interim stand-in: above stock character sprites
// (z ~ screen_y, up to ~512) but below the fog/weather planes (z ~ 1000/3000),
// and below the 999 an always-on-top character claims.
static const mrb_int TILEMAP_ABOVE_Z = 900;

// RMXP priorities run 1..5, so the bucket a priority tile sorts into --
// `ty + prio`, per the formula above -- can be reached from any of five map
// rows: bucket B holds every tile with `ty = B - prio`, i.e. rows B-5..B-1.
// A strip is therefore five tile rows tall, positioned at (B-5)*TILE_SIZE - oy,
// and a tile of priority p lands at local row (5 - p) inside it -- which
// depends only on the priority, not on the row it came from.
//
// Sizing this correctly matters: a full-screen canvas per bucket would be
// 1.17 MiB x 21 = 24.6 MiB for one map, and a one-row strip cannot hold a
// bucket at all.
static const int TILEMAP_PRIO_SPAN = 5;

// Strips are pooled by `bucket % TILEMAP_STRIP_SLOTS` rather than by the bucket
// itself, which is what keeps the set bounded on a tall map. Keyed on the
// absolute bucket, walking down a 200-row map would allocate a strip per row
// and never let one go -- 200 x 400 KiB of canvases for a map only ever showing
// twenty of them.
//
// The modulus has to exceed the number of buckets that can be visible at once,
// or two live buckets would collide in one slot: a viewport shows at most
// (height / TILE_SIZE) + 1 rows, and a bucket reaches TILEMAP_PRIO_SPAN rows
// further down, so 16 + 5 = 21 for XP's 480px viewport. 24 leaves headroom
// without materially raising the ceiling, since no more than 21 slots can be
// occupied at a time whatever the modulus.
static const int TILEMAP_STRIP_SLOTS = 24;

// Fetch (creating on first use) the canvas strip for priority bucket `b`.
//
// Strips live in @_tm_strips, an mruby Hash keyed by bucket, so the GC keeps
// them alive and tilemap_dispose can walk them. Allocation is lazy and per
// bucket: a map with no priority tiles allocates nothing, and a tileset using
// only priority 1 allocates one strip per occupied row rather than 21.
//
// Each strip is a z-ordered companion object registered the same way a Sprite
// is (wrap pattern + register_zobj), so gfx_update's shared z sort interleaves
// it with the character sprites that share the viewport -- which is the whole
// point of the exercise.
Bitmap* tilemap_strip(mrb_state* M, mrb_value self, int b, int w) {
  mrb_value strips = mrb_iv_get(M, self, MRB_IVSYM(_tm_strips));
  if (!mrb_hash_p(strips)) {
    strips = mrb_hash_new(M);
    mrb_iv_set(M, self, MRB_IVSYM(_tm_strips), strips);
  }
  const int slot =
      ((b % TILEMAP_STRIP_SLOTS) + TILEMAP_STRIP_SLOTS) % TILEMAP_STRIP_SLOTS;
  const mrb_value key = mrb_fixnum_value(slot);
  const mrb_value found = mrb_hash_get(M, strips, key);
  if (mrb_test(found) && display_node(found)) {
    // The slot may have been holding a different bucket before the map
    // scrolled; it is reused in place rather than reallocated, so record which
    // bucket it carries now for the placement pass.
    mrb_iv_set(M, found, MRB_IVSYM(_bucket), mrb_fixnum_value(b));
    return &DataType<Bitmap>::get(M, mrb_iv_get(M, found, MRB_IVSYM(_bitmap)));
  }
  if (w <= 0)
    return nullptr;
  // Everything below allocates; keep it out of the GC's way until the strip is
  // reachable from the hash.
  const int arena = mrb_gc_arena_save(M);
  const mrb_value vp = mrb_iv_get(M, self, MRB_IVSYM(viewport));
  const int h = TILEMAP_PRIO_SPAN * TILE_SIZE;
  const mrb_value obj = mrb_obj_value(
      mrb_data_object_alloc(M, mrb_obj_class(M, self), nullptr, nullptr));
  display_init(M, obj, &tilemap_part_type);
  gfx::Node* c = gfx::sprite_new(parent_object(M, vp));
  gfx::node_set_pos(c, 0, 0);
  wrap_node(M, obj, c);
  register_zobj(M, obj);
  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value bmp_v =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& bmp = DataType<Bitmap>::get(M, bmp_v);
  std::fill(bmp.buffer.begin(), bmp.buffer.end(), static_cast<uint8_t>(0));
  gfx::sprite_set_pixels(c, bmp.buffer.data(), w, h, kPixelARGB8888);
  mrb_iv_set(M, obj, MRB_IVSYM(_bitmap), bmp_v);
  mrb_iv_set(M, obj, MRB_IVSYM(_bucket), mrb_fixnum_value(b));
  mrb_hash_set(M, strips, key, obj);
  mrb_gc_arena_restore(M, arena);
  return &bmp;
}

// Every strip currently allocated, as [bucket, obj] pairs. Empty before the
// first priority tile is drawn.
using TilemapStrip = std::pair<int, mrb_value>;

std::vector<TilemapStrip> tilemap_strips(mrb_state* M, mrb_value self) {
  std::vector<TilemapStrip> out;
  const mrb_value strips = mrb_iv_get(M, self, MRB_IVSYM(_tm_strips));
  if (!mrb_hash_p(strips))
    return out;
  const mrb_value keys = mrb_hash_keys(M, strips);
  for (mrb_int i = 0; i < ary_size(keys); ++i) {
    const mrb_value k = mrb_ary_ref(M, keys, i);
    const mrb_value v = mrb_hash_get(M, strips, k);
    if (!mrb_test(v) || !display_node(v))
      continue;
    // The bucket the slot currently carries, which is what its position and z
    // are derived from -- not the slot index the hash is keyed by.
    const mrb_value b = mrb_iv_get(M, v, MRB_IVSYM(_bucket));
    out.push_back({mrb_test(b) ? static_cast<int>(mrb_as_int(M, b)) : 0, v});
  }
  return out;
}

// Redraw the visible part of the map. For each of the three map-data layers,
// the tiles overlapping the viewport (given ox/oy) are blitted from the tileset
// (regular tiles, id >= 384) or assembled from the four autotile quads (id
// 48..383), with autotile animation. Priority-0 tiles draw into the ground
// canvas; priority >= 1 tiles (from the `priorities` table) draw into the
// separate "above" canvas that sorts over the characters (see TILEMAP_ABOVE_Z).
// Both canvases are invalidated directly (their buffers are not sprite @bitmaps
// that Graphics.update's dirty sweep watches).
// Whether a tilemap has been handed any of the nine VX / VX Ace sheets, which
// is what tells the two tile models apart at draw time.
bool vx_has_sheets(mrb_state* M, mrb_value bitmaps) {
  if (!mrb_array_p(bitmaps))
    return false;
  for (mrb_int i = 0; i < ary_size(bitmaps); ++i) {
    const mrb_value b = mrb_ary_ref(M, bitmaps, i);
    if (mrb_test(b) && DATA_PTR(b))
      return true;
  }
  return false;
}

// Draw a VX / VX Ace map into the ground (and priority "above") canvases.
// Returns whether the visible area holds an animated tile, so tilemap_update
// can skip the periodic re-tile on a static map.
//
// The three tile layers of `map_data` are drawn bottom-up. `RPG::Tileset#flags`
// carries the per-tile bits: 0x10 routes a tile to the above layer (MV's
// `_isHigherTile`) and 0x80 marks an A2 "table" tile, whose middle rows are
// redrawn from the counter row.
bool tilemap_refresh_vx(mrb_state* M,
                        mrb_value self,
                        Bitmap& dst,
                        Bitmap* above,
                        mrb_value bitmaps,
                        mrb_value md_v,
                        mrb_int ox,
                        mrb_int oy,
                        int anim) {
  Table& md = DataType<Table>::get(M, md_v);
  const mrb_value flags_v = mrb_iv_get(M, self, MRB_IVSYM(flags));
  Table* flags = (mrb_test(flags_v) && DATA_PTR(flags_v))
                     ? &DataType<Table>::get(M, flags_v)
                     : nullptr;

  const int mapw = md.xsize, maph = md.ysize;
  // Layer 3 of a VX Ace map holds region ids, which are not drawn.
  const int layers = md.zsize < 3 ? md.zsize : 3;
  // MV advances the tile animation every 30 ticks; ours counts frames the same
  // way the XP path does.
  const int frame = anim / 30;
  bool animated = false;

  int tx0 = static_cast<int>(ox) / TILE_SIZE;
  int ty0 = static_cast<int>(oy) / TILE_SIZE;
  if (tx0 < 0)
    tx0 = 0;
  if (ty0 < 0)
    ty0 = 0;
  int tx1 = static_cast<int>(ox + dst.width) / TILE_SIZE + 1;
  int ty1 = static_cast<int>(oy + dst.height) / TILE_SIZE + 1;
  if (tx1 > mapw)
    tx1 = mapw;
  if (ty1 > maph)
    ty1 = maph;

  VXQuad quads[8];
  for (int layer = 0; layer < layers; ++layer) {
    for (int ty = ty0; ty < ty1; ++ty) {
      for (int tx = tx0; tx < tx1; ++tx) {
        const int idx = tx + ty * mapw + layer * mapw * maph;
        if (idx < 0 || idx >= static_cast<int>(md.data.size()))
          continue;
        const int id = md.data[idx];
        if (id <= 0)
          continue;
        const int flag =
            (flags && id >= 0 && id < static_cast<int>(flags->data.size()))
                ? flags->data[id]
                : 0;
        const bool is_table =
            id >= VX_TILE_ID_A2 && id < VX_TILE_ID_A3 && (flag & 0x80) != 0;
        const int n = vx_tile_quads(id, frame, is_table, quads);
        if (n == 0)
          continue;
        // The A1 page (water and waterfalls) is the animated one.
        if (id >= VX_TILE_ID_A1 && id < VX_TILE_ID_A2)
          animated = true;

        Bitmap& target = ((flag & 0x10) != 0 && above) ? *above : dst;
        const int dx0 = tx * TILE_SIZE - static_cast<int>(ox);
        const int dy0 = ty * TILE_SIZE - static_cast<int>(oy);
        for (int q = 0; q < n; ++q) {
          const VXQuad& v = quads[q];
          const mrb_value sheet_v = mrb_ary_ref(M, bitmaps, v.sheet);
          if (!mrb_test(sheet_v) || !DATA_PTR(sheet_v))
            continue;
          Bitmap& sheet = DataType<Bitmap>::get(M, sheet_v);
          blit_blend(target, dx0 + v.dx, dy0 + v.dy, sheet, v.sx, v.sy, v.w,
                     v.h);
        }
      }
    }

    // Table legs, in a pass of their own after every plain tile of this layer
    // is down: a leg spills into the row below, so it must draw after that
    // row's own tile or the leg would be painted straight back over (see
    // vx_table_leg_quads).
    VXQuad legs[2];
    for (int ty = ty0; ty < ty1; ++ty) {
      for (int tx = tx0; tx < tx1; ++tx) {
        const int idx = tx + ty * mapw + layer * mapw * maph;
        if (idx < 0 || idx >= static_cast<int>(md.data.size()))
          continue;
        const int id = md.data[idx];
        if (id < VX_TILE_ID_A2 || id >= VX_TILE_ID_A3 || !flags ||
            id >= static_cast<int>(flags->data.size()))
          continue;
        const int flag = flags->data[id];
        if ((flag & 0x80) == 0)
          continue;
        const int n = vx_table_leg_quads(id, legs);
        if (n == 0)
          continue;
        Bitmap& target = ((flag & 0x10) != 0 && above) ? *above : dst;
        const int dx0 = tx * TILE_SIZE - static_cast<int>(ox);
        const int dy0 = ty * TILE_SIZE - static_cast<int>(oy);
        for (int q = 0; q < n; ++q) {
          const VXQuad& v = legs[q];
          const mrb_value sheet_v = mrb_ary_ref(M, bitmaps, v.sheet);
          if (!mrb_test(sheet_v) || !DATA_PTR(sheet_v))
            continue;
          Bitmap& sheet = DataType<Bitmap>::get(M, sheet_v);
          blit_blend(target, dx0 + v.dx, dy0 + v.dy, sheet, v.sx, v.sy, v.w,
                     v.h);
        }
      }
    }
  }
  return animated;
}

// Tint the tilemap's composed canvases with its viewport's tone. The map has no
// tone of its own, so this is purely the viewport's -- and it has to happen
// here rather than per source tile, because a tone rescales the *drawn* result.
// Both the ground canvas and the priority "above" canvas are covered, so a
// tinted map tints its roofs too.
void tilemap_apply_viewport_tone(mrb_state* M,
                                 mrb_value self,
                                 Bitmap& dst,
                                 Bitmap* above) {
  const Tone tn = viewport_tone(M, mrb_iv_get(M, self, MRB_IVSYM(viewport)));
  if (!tone_is_set(tn))
    return;
  Bitmap* targets[2] = {&dst, above};
  for (Bitmap* t : targets) {
    if (!t)
      continue;
    for (int y = 0; y < t->height; ++y) {
      for (int x = 0; x < t->width; ++x) {
        int r, g, b, a;
        bmp_read(*t, x, y, r, g, b, a);
        if (a == 0)
          continue;
        apply_tone_px(r, g, b, tn);
        bmp_put(*t, x, y, r, g, b, a);
      }
    }
    t->dirty = true;
  }
}

// Lazily create the priority "above" layer the first time it is actually
// needed. Before the per-row scheme (TILEMAP_PRIO_SPAN below), this
// flat companion canvas was the *only* place a priority tile could draw, so
// tilemap_init created it unconditionally for every Tilemap. Now only
// tilemap_refresh_vx (the VX/VX Ace tile model, which still uses this flat
// "above characters" layer)
// ever draws into it; XP's own priorities route through the per-row strips
// exclusively and never touch this canvas at all. Left eagerly allocated
// anyway, every XP tilemap paid a permanent, always-blank 1.17 MiB canvas (at
// XP's 640x480) plus a wasted per-refresh viewport-tone pass walking every
// one of its pixels (tilemap_apply_viewport_tone) for a layer that could
// never show anything -- dead weight on every RPG Maker XP game, including
// the psp/wio targets this code is shared with (see TILEMAP_STRIP_SLOTS's own
// comment on why that budget matters here). Mirrors tilemap_strip's own lazy
// shape: created once, held on the tilemap so the GC keeps it alive, torn
// down by tilemap_dispose exactly as before.
void tilemap_ensure_above(mrb_state* M, mrb_value self, int w, int h) {
  const mrb_value existing = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_obj));
  if (mrb_test(existing) && display_node(existing))
    return;

  const mrb_value vp = mrb_iv_get(M, self, MRB_IVSYM(viewport));
  const mrb_value above_obj = mrb_obj_value(
      mrb_data_object_alloc(M, mrb_obj_class(M, self), nullptr, nullptr));
  display_init(M, above_obj, &tilemap_part_type);
  gfx::Node* ac = gfx::sprite_new(parent_object(M, vp));
  gfx::node_set_pos(ac, 0, 0);
  wrap_node(M, above_obj, ac);
  register_zobj(M, above_obj);
  // Sync to whatever this tilemap's own z/visible already are, rather than
  // the fixed z=TILEMAP_ABOVE_Z/always-visible the old eager tilemap_init
  // call hardcoded: that always ran before a script had any chance to touch
  // either, so it was trivially right by construction, but a lazy create can
  // now run well after a script has already set `z=`/`visible=` on the
  // tilemap (its first VX-path refresh, not its construction).
  const mrb_value self_z = mrb_iv_get(M, self, MRB_IVSYM(z));
  const mrb_int z = mrb_test(self_z) ? mrb_as_int(M, self_z) : 0;
  mrb_iv_set(M, above_obj, MRB_IVSYM(z), mrb_fixnum_value(z + TILEMAP_ABOVE_Z));
  const mrb_value self_visible = mrb_iv_get(M, self, MRB_IVSYM(visible));
  if (!mrb_nil_p(self_visible) && !mrb_test(self_visible))
    gfx::node_set_hidden(ac, true);
  update_z(M);

  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value above_canvas_v =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& above_canvas = DataType<Bitmap>::get(M, above_canvas_v);
  std::fill(above_canvas.buffer.begin(), above_canvas.buffer.end(),
            static_cast<uint8_t>(0));
  gfx::sprite_set_pixels(ac, above_canvas.buffer.data(), w, h, kPixelARGB8888);
  mrb_iv_set(M, self, MRB_IVSYM(_tm_above_obj), above_obj);
  mrb_iv_set(M, self, MRB_IVSYM(_tm_above_canvas), above_canvas_v);
}

void tilemap_refresh(mrb_state* M, mrb_value self) {
  gfx::Node* obj = display_node(self);
  if (!obj)
    return;
  const mrb_value canvas_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_canvas));
  if (mrb_nil_p(canvas_v))
    return;
  Bitmap& dst = DataType<Bitmap>::get(M, canvas_v);
  std::fill(dst.buffer.begin(), dst.buffer.end(), static_cast<uint8_t>(0));

  const mrb_value ts_v = mrb_iv_get(M, self, MRB_IVSYM(tileset));
  const mrb_value md_v = mrb_iv_get(M, self, MRB_IVSYM(map_data));

  // RPG Maker VX / VX Ace address their nine sheets through `bitmaps` instead
  // of XP's single `tileset` + `autotiles`, and describe each tile with the
  // `flags` table rather than `priorities`. A tilemap that has been given any
  // sheet is drawn the VX way; everything below stays the XP path.
  const mrb_value bmps_v = mrb_iv_get(M, self, MRB_IVSYM(bitmaps));
  const bool is_vx =
      vx_has_sheets(M, bmps_v) && mrb_test(md_v) && DATA_PTR(md_v);

  // The priority "above" canvas and its display node, so priority tiles can be
  // routed to it and it can be invalidated alongside the ground canvas -- see
  // tilemap_ensure_above's own comment for why this is only ever created for
  // the VX path.
  if (is_vx)
    tilemap_ensure_above(M, self, dst.width, dst.height);
  const mrb_value above_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_canvas));
  Bitmap* above = (mrb_test(above_v) && DATA_PTR(above_v))
                      ? &DataType<Bitmap>::get(M, above_v)
                      : nullptr;
  if (above)
    std::fill(above->buffer.begin(), above->buffer.end(),
              static_cast<uint8_t>(0));
  const mrb_value above_obj_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_obj));
  gfx::Node* above_lv =
      mrb_test(above_obj_v) ? display_node(above_obj_v) : nullptr;

  // Per-tile priority table (0..5 per tile id); tiles with priority >= 1 draw
  // into the above layer. A nil or short table leaves everything at priority 0.
  const mrb_value pr_v = mrb_iv_get(M, self, MRB_IVSYM(priorities));
  Table* pr = (mrb_test(pr_v) && DATA_PTR(pr_v))
                  ? &DataType<Table>::get(M, pr_v)
                  : nullptr;

  if (is_vx) {
    const mrb_value anim_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_anim));
    const bool animated =
        tilemap_refresh_vx(M, self, dst, above, bmps_v, md_v,
                           mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(ox))),
                           mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(oy))),
                           mrb_test(anim_v) ? mrb_as_int(M, anim_v) : 0);
    mrb_iv_set(M, self, MRB_IVSYM(_tm_animated), mrb_bool_value(animated));
    tilemap_apply_viewport_tone(M, self, dst, above);
    dst.dirty = true;
    if (above)
      above->dirty = true;
    gfx::node_invalidate(obj);
    if (above_lv)
      gfx::node_invalidate(above_lv);
    return;
  }

  if (!mrb_test(ts_v) || !DATA_PTR(ts_v) || !mrb_test(md_v) ||
      !DATA_PTR(md_v)) {
    gfx::node_invalidate(obj);
    if (above_lv)
      gfx::node_invalidate(above_lv);
    return;
  }
  Bitmap& ts = DataType<Bitmap>::get(M, ts_v);
  Table& md = DataType<Table>::get(M, md_v);
  const int cols = ts.width >= TILE_SIZE ? ts.width / TILE_SIZE : TILESET_COLS;
  const int mapw = md.xsize, maph = md.ysize;
  const int layers = md.zsize < 3 ? md.zsize : 3;
  const mrb_int ox = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(ox)));
  const mrb_int oy = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(oy)));
  const mrb_value autotiles_v = mrb_iv_get(M, self, MRB_IVSYM(autotiles));
  const bool have_autotiles = mrb_array_p(autotiles_v);

  // Autotile animation: an autotile bitmap wider than one 96px frame holds
  // several animation frames side by side. RMXP shows each of the four frames
  // for 16 ticks (mkxp's atAnimation table), so the current frame is the tick
  // counter / 16, mod 4. `any_anim` records whether this map actually has an
  // animated autotile, so tilemap_update can skip the periodic re-tile when the
  // map is static.
  const mrb_value anim_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_anim));
  const int anim = mrb_test(anim_v) ? mrb_as_int(M, anim_v) : 0;
  const int frame_idx = (anim / 16) % 4;
  bool any_anim = false;

  // Buckets that received a tile this frame. A strip that misses out is hidden
  // rather than freed, so scrolling back does not reallocate it.
  std::vector<int> used_buckets;
  for (const auto& e : tilemap_strips(M, self)) {
    Bitmap& b =
        DataType<Bitmap>::get(M, mrb_iv_get(M, e.second, MRB_IVSYM(_bitmap)));
    std::fill(b.buffer.begin(), b.buffer.end(), static_cast<uint8_t>(0));
  }

  int tx0 = static_cast<int>(ox) / TILE_SIZE;
  int ty0 = static_cast<int>(oy) / TILE_SIZE;
  if (tx0 < 0)
    tx0 = 0;
  if (ty0 < 0)
    ty0 = 0;
  int tx1 = static_cast<int>(ox + dst.width) / TILE_SIZE + 1;
  int ty1 = static_cast<int>(oy + dst.height) / TILE_SIZE + 1;
  if (tx1 > mapw)
    tx1 = mapw;
  if (ty1 > maph)
    ty1 = maph;

  for (int layer = 0; layer < layers; ++layer) {
    for (int ty = ty0; ty < ty1; ++ty) {
      for (int tx = tx0; tx < tx1; ++tx) {
        const int idx = tx + ty * mapw + layer * mapw * maph;
        if (idx < 0 || idx >= static_cast<int>(md.data.size()))
          continue;
        const int id = md.data[idx];
        if (id < 48)  // 0 = empty; 1..47 are the unused blank autotile
          continue;
        const int dx0 = tx * TILE_SIZE - static_cast<int>(ox);
        int dy0 = ty * TILE_SIZE - static_cast<int>(oy);
        // Priority 0 -> ground canvas. Priority 1..5 -> the strip for bucket
        // ty + prio, where it sits at local row (SPAN - prio); the strip itself
        // is placed and z-sorted below, once the whole map has been walked. An
        // out-of-range id or nil table means priority 0, and a priority beyond
        // the 1..5 the editor offers falls back to the ground rather than
        // indexing off the end of a strip.
        const int prio =
            (pr && id >= 0 && id < static_cast<int>(pr->data.size()))
                ? pr->data[id]
                : 0;
        Bitmap* target_p = &dst;
        if (prio >= 1 && prio <= TILEMAP_PRIO_SPAN) {
          const int bucket = ty + prio;
          if (Bitmap* strip = tilemap_strip(M, self, bucket, dst.width)) {
            target_p = strip;
            dy0 = (TILEMAP_PRIO_SPAN - prio) * TILE_SIZE;
            if (std::find(used_buckets.begin(), used_buckets.end(), bucket) ==
                used_buckets.end())
              used_buckets.push_back(bucket);
          }
        }
        Bitmap& target = *target_p;
        if (id < 384) {
          // Autotile: id/48 selects autotiles[0..6], id%48 the 48-shape quad
          // assembly. Uses the first animation frame (x offset 0).
          if (!have_autotiles)
            continue;
          const mrb_value at = mrb_ary_ref(M, autotiles_v, id / 48 - 1);
          if (!mrb_test(at) || !DATA_PTR(at))
            continue;
          Bitmap& ab = DataType<Bitmap>::get(M, at);
          const int shape = id % 48;
          // Animated autotile: shift the source into the current frame's 96px
          // column. A single-frame (96px-wide) autotile stays at offset 0.
          int sx_off = 0;
          if (ab.width > AUTOTILE_FRAME_W) {
            any_anim = true;
            sx_off =
                (frame_idx % (ab.width / AUTOTILE_FRAME_W)) * AUTOTILE_FRAME_W;
          }
          for (int q = 0; q < 4; ++q)
            blit_blend(target, dx0 + AUTOTILE_QUAD_OFF[q][0],
                       dy0 + AUTOTILE_QUAD_OFF[q][1], ab,
                       AUTOTILE_QUADS[shape][q][0] + sx_off,
                       AUTOTILE_QUADS[shape][q][1], 16, 16);
        } else {
          // Regular tile from the tileset.
          const int ti = id - 384;
          blit_blend(target, dx0, dy0, ts, (ti % cols) * TILE_SIZE,
                     (ti / cols) * TILE_SIZE, TILE_SIZE, TILE_SIZE);
        }
      }
    }
  }
  mrb_iv_set(M, self, MRB_IVSYM(_tm_animated), mrb_bool_value(any_anim));
  tilemap_apply_viewport_tone(M, self, dst, above);

  // Place every strip and give it the z its bucket sorts at. Both depend on oy,
  // so both are refreshed here rather than once at creation -- this runs on
  // every scroll, which is exactly when they move.
  const Tone strip_tone =
      viewport_tone(M, mrb_iv_get(M, self, MRB_IVSYM(viewport)));
  for (const auto& e : tilemap_strips(M, self)) {
    gfx::Node* sc = display_node(e.second);
    if (!sc)
      continue;
    const bool used = std::find(used_buckets.begin(), used_buckets.end(),
                                e.first) != used_buckets.end();
    if (!used) {
      gfx::node_set_hidden(sc, true);
      continue;
    }
    gfx::node_set_hidden(sc, false);
    const int top_row = e.first - TILEMAP_PRIO_SPAN;
    gfx::node_set_pos(sc, 0, top_row * TILE_SIZE - static_cast<int>(oy));
    mrb_iv_set(M, e.second, MRB_IVSYM(z),
               mrb_fixnum_value(e.first * TILE_SIZE + TILE_SIZE -
                                static_cast<mrb_int>(oy)));
    Bitmap& sb =
        DataType<Bitmap>::get(M, mrb_iv_get(M, e.second, MRB_IVSYM(_bitmap)));
    if (tone_is_set(strip_tone)) {
      for (int y = 0; y < sb.height; ++y) {
        for (int x = 0; x < sb.width; ++x) {
          int r, g, bl, a;
          bmp_read(sb, x, y, r, g, bl, a);
          if (a == 0)
            continue;
          apply_tone_px(r, g, bl, strip_tone);
          bmp_put(sb, x, y, r, g, bl, a);
        }
      }
    }
    sb.dirty = true;
    gfx::node_invalidate(sc);
  }
  if (!used_buckets.empty())
    update_z(M);

  if (above)
    above->dirty = true;
  gfx::node_invalidate(obj);
  if (above_lv)
    gfx::node_invalidate(above_lv);
}

mrb_value tilemap_init(mrb_state* M, mrb_value self) {
  mrb_value vp = mrb_nil_value();
  mrb_get_args(M, "|o", &vp);

  mrb_int w = 0, h = 0;
  if (mrb_nil_p(vp)) {
    int32_t dw, dh;
    gfx::display_size(get_display(M), dw, dh);
    w = dw;
    h = dh;
  } else {
    Rect& r = DataType<Rect>::get(M, mrb_iv_get(M, vp, MRB_IVSYM(rect)));
    w = r.width;
    h = r.height;
  }
  if (w <= 0)
    w = 1;
  if (h <= 0)
    h = 1;

  display_init(M, self, &tilemap_type);
  gfx::Node* c = gfx::sprite_new(parent_object(M, vp));
  wrap_node(M, self, c);
  register_zobj(M, self);
  gfx::node_set_pos(c, 0, 0);

  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value canvas_v =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& canvas = DataType<Bitmap>::get(M, canvas_v);
  std::fill(canvas.buffer.begin(), canvas.buffer.end(),
            static_cast<uint8_t>(0));
  gfx::sprite_set_pixels(c, canvas.buffer.data(), w, h, kPixelARGB8888);

  mrb_iv_set(M, self, MRB_IVSYM(_tm_canvas), canvas_v);
  mrb_iv_set(M, self, MRB_IVSYM(viewport), vp);
  mrb_iv_set(M, self, MRB_IVSYM(tileset), mrb_nil_value());
  mrb_iv_set(M, self, MRB_IVSYM(map_data), mrb_nil_value());
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(_tm_anim), mrb_fixnum_value(0));

  // Priority "above" layer: no longer created here. It is only ever drawn
  // into by the VX/VX Ace tile model, so it is now allocated lazily on the
  // first VX-path refresh instead -- see tilemap_ensure_above's own comment.
  return self;
}

// Tearing down the tilemap also tears down its companion "above" canvas (a
// separate display node that obj_dispose on the tilemap would otherwise leave
// on screen and in the z-order set).
mrb_value tilemap_dispose(mrb_state* M, mrb_value self) {
  const mrb_value above = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_obj));
  if (mrb_test(above) && display_node(above))
    obj_dispose(M, above);
  // Each priority strip is its own display node in the z set; disposing the
  // tilemap alone would leave them on screen and sorting.
  for (const auto& e : tilemap_strips(M, self))
    obj_dispose(M, e.second);
  mrb_iv_set(M, self, MRB_IVSYM(_tm_strips), mrb_nil_value());
  return obj_dispose(M, self);
}

// Per-frame tick: advance the autotile animation. The counter cycles 0..63 and
// the frame it selects is counter / 16, so only every 16th update crosses a
// frame boundary and needs a re-tile — and only when the map has an animated
// autotile at all (recorded by tilemap_refresh). A static map does no work.
mrb_value tilemap_update(mrb_state* M, mrb_value self) {
  if (!mrb_test(mrb_iv_get(M, self, MRB_IVSYM(_tm_animated))))
    return self;
  const mrb_value anim_v = mrb_iv_get(M, self, MRB_IVSYM(_tm_anim));
  const int anim = mrb_test(anim_v) ? mrb_as_int(M, anim_v) : 0;
  const int next = (anim + 1) % 64;
  mrb_iv_set(M, self, MRB_IVSYM(_tm_anim), mrb_fixnum_value(next));
  if (anim / 16 != next / 16)
    tilemap_refresh(M, self);
  return self;
}

mrb_value tilemap_set_tileset_native_body(mrb_state* M,
                                          mrb_value self,
                                          mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(tileset), v);
  tilemap_refresh(M, self);
  return v;
}

mrb_value tilemap_set_tileset(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return tilemap_set_tileset_native_body(M, self, v);
}

mrb_value tilemap_set_map_data_native_body(mrb_state* M,
                                           mrb_value self,
                                           mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(map_data), v);
  tilemap_refresh(M, self);
  return v;
}

mrb_value tilemap_set_map_data(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return tilemap_set_map_data_native_body(M, self, v);
}

// Native so assigning the priority table (usually right after map_data=)
// re-renders the ground/above split. A plain attr_writer would not.
mrb_value tilemap_set_priorities_native_body(mrb_state* M,
                                             mrb_value self,
                                             mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(priorities), v);
  tilemap_refresh(M, self);
  return v;
}

mrb_value tilemap_set_priorities(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return tilemap_set_priorities_native_body(M, self, v);
}

// RGSS2/RGSS3 `Tilemap#bitmaps`: the nine sheets (A1-A5, then B, C, D, E),
// addressed by index. The scripts assign into it — `@tilemap.bitmaps[i] =
// Cache.tileset(name)` — so hand back the same Array every time and let the
// next refresh pick the change up (Spriteset_Map calls #update every frame).
mrb_value tilemap_bitmaps(mrb_state* M, mrb_value self) {
  mrb_value a = mrb_iv_get(M, self, MRB_IVSYM(bitmaps));
  if (!mrb_array_p(a)) {
    a = mrb_ary_new_capa(M, 9);
    for (int i = 0; i < 9; ++i)
      mrb_ary_push(M, a, mrb_nil_value());
    mrb_iv_set(M, self, MRB_IVSYM(bitmaps), a);
  }
  return a;
}

// RGSS2/RGSS3 `Tilemap#flags=`: RPG::Tileset#flags, one word per tile id
// (0x10 = draw above the characters, 0x80 = an A2 table tile, plus the
// passage/terrain bits the game logic reads).
mrb_value tilemap_set_flags_native_body(mrb_state* M,
                                        mrb_value self,
                                        mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(flags), v);
  tilemap_refresh(M, self);
  return v;
}

mrb_value tilemap_set_flags(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return tilemap_set_flags_native_body(M, self, v);
}

// Tilemap.vx_tile_quads(tile_id, frame = 0, table = false) -> [[sheet, sx, sy,
// dx, dy, w, h], ...]
//
// The VX / VX Ace tile geometry, exposed so it can be pinned by unit tests: the
// drawing needs a display the headless test binary has not got, but the decode
// is pure arithmetic. Answers an empty Array for an id that draws nothing.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value tilemap_vx_tile_quads(mrb_state* M, mrb_value self) {
  mrb_int tile_id = 0, frame = 0;
  mrb_bool table = FALSE;
  mrb_get_args(M, "i|ib", &tile_id, &frame, &table);
  VXQuad quads[8];
  const int n = vx_tile_quads(static_cast<int>(tile_id),
                              static_cast<int>(frame), table != 0, quads);
  mrb_value out = mrb_ary_new_capa(M, n);
  for (int i = 0; i < n; ++i) {
    const VXQuad& q = quads[i];
    mrb_value row = mrb_ary_new_capa(M, 7);
    mrb_ary_push(M, row, mrb_fixnum_value(q.sheet));
    mrb_ary_push(M, row, mrb_fixnum_value(q.sx));
    mrb_ary_push(M, row, mrb_fixnum_value(q.sy));
    mrb_ary_push(M, row, mrb_fixnum_value(q.dx));
    mrb_ary_push(M, row, mrb_fixnum_value(q.dy));
    mrb_ary_push(M, row, mrb_fixnum_value(q.w));
    mrb_ary_push(M, row, mrb_fixnum_value(q.h));
    mrb_ary_push(M, out, row);
  }
  return out;
}
#endif  // !defined(WIO_TERMINAL)

// Tilemap.vx_table_leg_quads(tile_id) -> [[sheet, sx, sy, dx, dy, w, h], ...]
//
// The A2 table-tile "leg" that spills into the row below (see
// vx_table_leg_quads above), exposed the same way vx_tile_quads is: pure
// arithmetic, pinned without needing the display the headless test binary
// has not got.
#if !defined(WIO_TERMINAL)  // dead weight on wio: no Ruby path reaches it
mrb_value tilemap_vx_table_leg_quads_native_body(mrb_state* M,
                                                 mrb_value self,
                                                 mrb_int tile_id) {
  VXQuad legs[2];
  const int n = vx_table_leg_quads(static_cast<int>(tile_id), legs);
  mrb_value out = mrb_ary_new_capa(M, n);
  for (int i = 0; i < n; ++i) {
    const VXQuad& q = legs[i];
    mrb_value row = mrb_ary_new_capa(M, 7);
    mrb_ary_push(M, row, mrb_fixnum_value(q.sheet));
    mrb_ary_push(M, row, mrb_fixnum_value(q.sx));
    mrb_ary_push(M, row, mrb_fixnum_value(q.sy));
    mrb_ary_push(M, row, mrb_fixnum_value(q.dx));
    mrb_ary_push(M, row, mrb_fixnum_value(q.dy));
    mrb_ary_push(M, row, mrb_fixnum_value(q.w));
    mrb_ary_push(M, row, mrb_fixnum_value(q.h));
    mrb_ary_push(M, out, row);
  }
  return out;
}

mrb_value tilemap_vx_table_leg_quads(mrb_state* M, mrb_value self) {
  mrb_int tile_id = 0;
  mrb_get_args(M, "i", &tile_id);
  return tilemap_vx_table_leg_quads_native_body(M, self, tile_id);
}
#endif  // !defined(WIO_TERMINAL)

// Show/hide the tilemap, propagating to the priority "above" layer so a hidden
// tilemap hides its roofs too (the above canvas is a separate display node that
// obj_set_visible on the tilemap alone would leave showing).
mrb_value tilemap_set_visible(mrb_state* M, mrb_value self) {
  mrb_bool v;
  mrb_get_args(M, "b", &v);
  return rgss::tilemap_visible_set_direct(M, self, v);
}

// Sets the tilemap's own z and keeps the priority "above" layer pinned
// TILEMAP_ABOVE_Z higher than it, the same z= propagation
// tilemap_set_visible already does for visibility. The generic obj_set_z
// only ever touched `self`'s own `@z`; the above canvas (`@_tm_above_obj`,
// a separate display node of its own -- see tilemap_init) was left at its
// construction-time z forever, so a script that ever reassigned a
// tilemap's z (moving it behind/above some other z-managed object) lost
// the "above sorts over characters" relationship the two layers are
// supposed to keep in lockstep, since only the ground canvas actually
// moved.
mrb_value tilemap_set_z(mrb_state* M, mrb_value self) {
  mrb_int z;
  mrb_get_args(M, "i", &z);
  return rgss::tilemap_z_set_direct(M, self, z);
}

// Real RGSS treats `ox`/`oy` as a cheap, hardware-composited draw offset --
// stock Spriteset_Map#update reassigns it every single frame regardless of
// whether the camera actually moved. This engine instead re-composites the
// whole visible tile grid into a CPU-side canvas on every assignment, so
// without a same-value guard, a stationary camera still pays a full refresh
// every frame -- observed via a real VX Ace game's boot hanging for minutes
// on hundreds of consecutive `ox=`/`oy=` calls, each to the exact same
// value already stored, before the game's own script host ever reaches its
// first Graphics.update.
mrb_value tilemap_set_ox_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(ox));
  if (mrb_fixnum_p(cur) && mrb_fixnum(cur) == v)
    return self;
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(v));
  tilemap_refresh(M, self);
  return self;
}

mrb_value tilemap_set_ox(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return tilemap_set_ox_native_body(M, self, v);
}

mrb_value tilemap_set_oy_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(oy));
  if (mrb_fixnum_p(cur) && mrb_fixnum(cur) == v)
    return self;
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(v));
  tilemap_refresh(M, self);
  return self;
}

mrb_value tilemap_set_oy(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return tilemap_set_oy_native_body(M, self, v);
}

// ---- Window ---------------------------------------------------------------

mrb_value make_rect(mrb_state* M, mrb_int x, mrb_int y, mrb_int w, mrb_int h);
uint64_t vp_tone_key(const Tone& t);
static mrb_int clamp_opacity(mrb_state* M, mrb_value self, const char* iv);

// RGSS insets a window's contents 16px from its frame on every side, so the
// drawable content area is (width - 32) x (height - 32).
static const int WINDOW_PADDING = 16;

// (Re)allocate the window's canvas Bitmap to w x h when the size changes and
// point the canvas node at it. Held in @_win_canvas so the GC keeps it alive.
Bitmap& window_ensure_canvas(mrb_state* M,
                             mrb_value self,
                             mrb_int w,
                             mrb_int h) {
  if (w < 1)
    w = 1;
  if (h < 1)
    h = 1;
  // Unlike window_refresh/window_update's own "already gone, nothing to
  // paint" early return, a size change is driven by explicit width=/height=
  // assignments -- so a disposed window here raises the same way the other
  // explicit Sprite/Viewport/Window setters do (obj_require), rather than
  // silently doing nothing.
  gfx::Node* obj = obj_require(M, self);
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(_win_canvas));
  if (!mrb_nil_p(cur)) {
    Bitmap& c = DataType<Bitmap>::get(M, cur);
    if (c.width == w && c.height == h)
      return c;
  }
  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value cv =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  Bitmap& c = DataType<Bitmap>::get(M, cv);
  gfx::sprite_set_pixels(obj, c.buffer.data(), w, h, kPixelARGB8888);
  gfx::node_set_size(obj, w, h);
  mrb_iv_set(M, self, MRB_IVSYM(_win_canvas), cv);
  return c;
}

// Whether a window is two layers, as in RPG Maker XP (RGSS1): the background
// and frame at its z, and the cursor, contents and pause arrow at z + 2.
// Scripts put a sprite between them, such as a gauge under a status window's
// numbers. RPG Maker VX and VX Ace draw a window as one.
static bool g_window_layers = false;

mrb_value rgss_split_window_layers(mrb_state* M, V) {
  mrb_bool on;
  mrb_get_args(M, "b", &on);
  g_window_layers = on;
  return mrb_nil_value();
}

// The upper layer's canvas, w x h, as window_ensure_canvas keeps the lower's.
mrb_value window_ensure_front(mrb_state* M,
                              mrb_value front,
                              mrb_int w,
                              mrb_int h) {
  const mrb_value cur = mrb_iv_get(M, front, MRB_IVSYM(_bitmap));
  if (!mrb_nil_p(cur)) {
    const Bitmap& c = DataType<Bitmap>::get(M, cur);
    if (c.width == w && c.height == h)
      return cur;
  }
  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value cv =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  gfx::Node* obj = display_node(front);
  gfx::sprite_set_pixels(obj, DataType<Bitmap>::get(M, cv).buffer.data(), w, h,
                         kPixelARGB8888);
  gfx::node_set_size(obj, w, h);
  mrb_iv_set(M, front, MRB_IVSYM(_bitmap), cv);
  return cv;
}

// (Re)allocate the window's *structural* composite -- background and frame,
// i.e. what window_refresh draws below the blinking cursor, the contents and
// the pause arrow -- to w x h when the size changes. Held in
// @_win_structural so the GC keeps it alive across frames: a window with an
// active cursor redraws that furniture every frame (window_update), but the
// background and frame underneath it only actually change when their
// own inputs do (window_structural_dirty), so this buffer lets window_refresh
// cache that work instead of recompositing the whole skin every frame just to
// blink a cursor.
mrb_value window_ensure_structural(mrb_state* M,
                                   mrb_value self,
                                   mrb_int w,
                                   mrb_int h) {
  if (w < 1)
    w = 1;
  if (h < 1)
    h = 1;
  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(_win_structural));
  if (!mrb_nil_p(cur)) {
    Bitmap& c = DataType<Bitmap>::get(M, cur);
    if (c.width == w && c.height == h)
      return cur;
  }
  RClass* bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value sv =
      DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
  mrb_iv_set(M, self, MRB_IVSYM(_win_structural), sv);
  return sv;
}

// Whether the window's structural composite (background + frame) needs to be
// rebuilt this frame: any of its inputs changed since the last check. The key
// is a flat string of every input rather than several ivars so one string
// compare covers the lot; @_win_struct_key is GC-owned like @_tone_key already
// is for window_sync_tone.
//
// This also clears contents.dirty: the contents are drawn at every refresh, and
// nothing else reads the flag of a Window's bitmap.
static bool window_structural_dirty(mrb_state* M,
                                    mrb_value self,
                                    mrb_int w,
                                    mrb_int h) {
  const mrb_value skin = mrb_iv_get(M, self, MRB_IVSYM(windowskin));
  const mrb_int op = clamp_opacity(M, self, "@opacity");
  const mrb_int back = clamp_opacity(M, self, "@back_opacity");
  const mrb_value st = mrb_iv_get(M, self, MRB_IVSYM(stretch));
  const bool stretch = mrb_nil_p(st) ? true : mrb_test(st);
  const mrb_value tv = mrb_iv_get(M, self, MRB_IVSYM(tone));
  const uint64_t tone_key = (mrb_test(tv) && DATA_PTR(tv))
                                ? vp_tone_key(DataType<Tone>::get(M, tv))
                                : 0;
  const mrb_value cont = mrb_iv_get(M, self, MRB_IVSYM(contents));
  if (mrb_test(cont) && DATA_PTR(cont))
    DataType<Bitmap>::get(M, cont).dirty = false;

  char buf[256];
  std::snprintf(buf, sizeof(buf), "%p|%lld|%lld|%lld|%lld|%d|%llu",
                mrb_test(skin) ? DATA_PTR(skin) : nullptr, (long long)w,
                (long long)h, (long long)op, (long long)back, stretch ? 1 : 0,
                (unsigned long long)tone_key);

  const mrb_value prev = mrb_iv_get(M, self, MRB_IVSYM(_win_struct_key));
  const bool key_changed =
      !mrb_string_p(prev) || std::strcmp(RSTRING_PTR(prev), buf) != 0;
  if (key_changed) {
    mrb_iv_set(M, self, MRB_IVSYM(_win_struct_key), mrb_str_new_cstr(M, buf));
  }
  return key_changed;
}

// An integer ivar, or `dflt` when it was never assigned. The RGSS2/RGSS3-only
// window attributes are plain state the scripts drive, so a window that
// predates them -- an RGSS1 one, or a VX one before its first `openness=` --
// has no such ivar at all.
static mrb_int iv_int_or(mrb_state* M,
                         mrb_value self,
                         const char* iv,
                         mrb_int dflt) {
  const mrb_value v = mrb_iv_get(M, self, mrb_intern_cstr(M, iv));
  return mrb_nil_p(v) ? dflt : mrb_as_int(M, v);
}

// RGSS2/RGSS3 Window#tone: a colour tone over the window's *background*, not
// its frame and not its contents. Applied to the whole canvas right after the
// background is laid down and before anything is drawn on top, which is what
// confines it to the background without a second buffer.
//
// Unlike Viewport#tone this is not folded in by each child: a window composites
// itself, so it tones its own pixels. The per-pixel maths is the shared
// apply_tone_px, so the three tone paths cannot drift apart.
static void window_apply_tone(mrb_state* M, mrb_value self, Bitmap& canvas) {
  const mrb_value tv = mrb_iv_get(M, self, MRB_IVSYM(tone));
  if (!mrb_test(tv) || !DATA_PTR(tv))
    return;
  const Tone& tn = DataType<Tone>::get(M, tv);
  if (!tone_is_set(tn))
    return;
  for (int y = 0; y < canvas.height; ++y) {
    for (int x = 0; x < canvas.width; ++x) {
      int r, g, b, a;
      bmp_read(canvas, x, y, r, g, b, a);
      if (a == 0)
        continue;
      apply_tone_px(r, g, b, tn);
      bmp_put(canvas, x, y, r, g, b, a);
    }
  }
  canvas.dirty = true;
}

// An opacity ivar clamped to 0..255, defaulting to RGSS's 255 when the script
// never assigned one. It used to read the ivar unconditionally, so setting a
// windowskin on a window whose opacity had not been set was a TypeError on nil
// -- window_init sets @contents_opacity but not @opacity or @back_opacity.
// Nothing hit it while RGSS::Window was unreachable (see the note on
// RPG2k::Window); it raises on the first real use once it is not.
static mrb_int clamp_opacity(mrb_state* M, mrb_value self, const char* iv) {
  const mrb_value raw = mrb_iv_get(M, self, mrb_intern_cstr(M, iv));
  if (mrb_nil_p(raw))
    return 255;
  const mrb_int v = mrb_as_int(M, raw);
  if (v < 0)
    return 0;
  if (v > 255)
    return 255;
  return v;
}

// Repaint the window canvas: draw the windowskin background + 9-slice frame
// (if a windowskin is set) into a cached *structural* composite, copy that onto
// the visible canvas, and draw the blinking cursor, the contents bitmap (inset
// by WINDOW_PADDING, scrolled by ox/oy) and the pause arrow on top. The
// compositing reuses the tested Bitmap#clear/#stretch_blt/#blt methods via
// mrb_funcall; only the RMXP windowskin source rects are new here (the 128x128
// background at (0,0) and the 64x64 frame at (128,0) with 16px corners).
//
// The contents bitmap's draw generation, 0 without one. window_refresh records
// the one it copied; window_update redraws when a later draw moved it, since a
// script draws on the contents and then only calls update.
static uint64_t window_contents_gen(mrb_state* M, mrb_value cont) {
  return (mrb_test(cont) && DATA_PTR(cont))
             ? DataType<Bitmap>::get(M, cont).dirty.gen
             : 0;
}

// window_update calls this every frame a window has an active cursor or is
// paused, so the blink alone used to force a full skin+contents recomposite
// (background tile, 9-slice frame, contents blit -- up to a dozen Bitmap#blt
// calls) every single frame. window_structural_dirty gates that work behind
// whether the background and frame inputs actually changed; the common
// case -- an open menu with nothing but a blinking cursor -- now redraws just
// the cursor and the contents (and the cached composite's one-shot copy onto
// the canvas) per frame instead.
void window_refresh(mrb_state* M, mrb_value self) {
  gfx::Node* obj = display_node(self);
  if (!obj)
    return;
  const mrb_int w = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(width)));
  const mrb_int full_h = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(height)));
  // RGSS2/RGSS3 openness: the window unrolls from its horizontal centre line,
  // so it is drawn at a fraction of its height and shifted down by half of what
  // it lost. Every VX window opens and closes this way (`Window_Base#open`
  // steps openness by 48 a frame), and RGSS hides the contents until it is
  // fully open. 255 -- the default, and every RGSS1 window -- is the ordinary
  // full draw.
  const mrb_int openness = std::min<mrb_int>(
      255, std::max<mrb_int>(0, iv_int_or(M, self, "@openness", 255)));
  const mrb_int h = full_h * openness / 255;
  gfx::node_set_y(obj,
                  (int32_t)(iv_int_or(M, self, "@y", 0) + (full_h - h) / 2));
  if (h <= 0) {
    // Fully closed: nothing to draw, and a zero-height canvas is not a valid
    // buffer, so size the node away instead.
    gfx::node_set_size(obj, (int32_t)w, 0);
    gfx::node_invalidate(obj);
    const mrb_value front = window_front(M, self);
    if (!mrb_nil_p(front) && display_node(front)) {
      // Forget the canvas too, so that opening again sizes the node back.
      gfx::node_set_size(display_node(front), (int32_t)w, 0);
      mrb_iv_set(M, front, MRB_IVSYM(_bitmap), mrb_nil_value());
    }
    return;
  }
  window_ensure_canvas(M, self, w, h);
  mrb_value canvas = mrb_iv_get(M, self, MRB_IVSYM(_win_canvas));
  // With two layers the window's own canvas is the structural composite, and
  // the rest goes to the upper layer's.
  const mrb_value front = window_front(M, self);
  gfx::Node* top_layer = mrb_nil_p(front) ? obj : display_node(front);
  const mrb_sym blt = MRB_SYM(blt);
  const mrb_sym sblt = MRB_SYM(stretch_blt);
  // The compositing allocates transient Rect values; drop them off the GC arena
  // when done (canvas/skin/contents stay alive via their ivars on self).
  const int arena = mrb_gc_arena_save(M);

  const bool structural_dirty = window_structural_dirty(M, self, w, h);
  const mrb_value structural =
      mrb_nil_p(front) ? window_ensure_structural(M, self, w, h) : canvas;
  const mrb_value skin = mrb_iv_get(M, self, MRB_IVSYM(windowskin));
  const mrb_int b = WINDOW_PADDING;

  if (structural_dirty) {
    mrb_funcall_argv(M, structural, MRB_SYM(clear), 0, nullptr);

    if (mrb_test(skin) && DATA_PTR(skin)) {
      const mrb_int op = clamp_opacity(M, self, "@opacity");
      const mrb_int back = op * clamp_opacity(M, self, "@back_opacity") / 255;
      // Background from the 128x128 tile at (0,0). RMXP's `stretch` (default
      // true) scales that tile over the whole window; when false it is tiled
      // at 1:1, repeating across the window (edge tiles clip against the
      // canvas).
      const mrb_value st = mrb_iv_get(M, self, MRB_IVSYM(stretch));
      const bool stretch = mrb_nil_p(st) ? true : mrb_test(st);
      if (stretch) {
        const mrb_value bg[] = {make_rect(M, 0, 0, w, h), skin,
                                make_rect(M, 0, 0, 128, 128),
                                mrb_fixnum_value(back)};
        mrb_funcall_argv(M, structural, sblt, 4, bg);
      } else {
        for (mrb_int ty = 0; ty < h; ty += 128) {
          for (mrb_int tx = 0; tx < w; tx += 128) {
            const mrb_value bg[] = {mrb_fixnum_value(tx), mrb_fixnum_value(ty),
                                    skin, make_rect(M, 0, 0, 128, 128),
                                    mrb_fixnum_value(back)};
            mrb_funcall_argv(M, structural, blt, 5, bg);
          }
        }
      }
      // The tone tints the background only, so it goes on before the frame
      // and the contents are drawn over it.
      window_apply_tone(M, self, DataType<Bitmap>::get(M, structural));
      // Frame: the 64x64 border at (128,0), a 9-slice with 16px
      // corners/margins. The corner shrinks vertically with a part-open
      // window, so a half-unrolled one keeps a frame instead of drawing its
      // top and bottom borders over each other (h is the *drawn* height --
      // see openness above).
      const mrb_int bv = std::min<mrb_int>(b, h / 2);
      if (bv > 0) {
        const mrb_value tl[] = {mrb_fixnum_value(0), mrb_fixnum_value(0), skin,
                                make_rect(M, 128, 0, b, bv),
                                mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, blt, 5, tl);
        const mrb_value tr[] = {mrb_fixnum_value(w - b), mrb_fixnum_value(0),
                                skin, make_rect(M, 176, 0, b, bv),
                                mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, blt, 5, tr);
        const mrb_value bl[] = {mrb_fixnum_value(0), mrb_fixnum_value(h - bv),
                                skin, make_rect(M, 128, 64 - bv, b, bv),
                                mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, blt, 5, bl);
        const mrb_value br[] = {
            mrb_fixnum_value(w - b), mrb_fixnum_value(h - bv), skin,
            make_rect(M, 176, 64 - bv, b, bv), mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, blt, 5, br);
        const mrb_value top[] = {make_rect(M, b, 0, w - 2 * b, bv), skin,
                                 make_rect(M, 144, 0, 32, bv),
                                 mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, sblt, 4, top);
        const mrb_value bottom[] = {make_rect(M, b, h - bv, w - 2 * b, bv),
                                    skin, make_rect(M, 144, 64 - bv, 32, bv),
                                    mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, sblt, 4, bottom);
      }
      if (h > 2 * bv) {
        const mrb_value left[] = {make_rect(M, 0, bv, b, h - 2 * bv), skin,
                                  make_rect(M, 128, 16, b, 32),
                                  mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, sblt, 4, left);
        const mrb_value right[] = {make_rect(M, w - b, bv, b, h - 2 * bv), skin,
                                   make_rect(M, 176, 16, b, 32),
                                   mrb_fixnum_value(op)};
        mrb_funcall_argv(M, structural, sblt, 4, right);
      }
    } else {
      // No windowskin: the tone still applies to whatever background there
      // is.
      window_apply_tone(M, self, DataType<Bitmap>::get(M, structural));
    }
  }

  // Copy the (possibly cached) structural composite onto the visible canvas
  // -- one full-size blit standing in for the whole background+frame
  // recomposite above whenever it was skipped this frame.
  if (mrb_nil_p(front)) {
    mrb_funcall_argv(M, canvas, MRB_SYM(clear), 0, nullptr);
    const mrb_value full[] = {mrb_fixnum_value(0), mrb_fixnum_value(0),
                              structural, make_rect(M, 0, 0, w, h),
                              mrb_fixnum_value(255)};
    mrb_funcall_argv(M, canvas, blt, 5, full);
  } else {
    if (structural_dirty)
      gfx::node_invalidate(obj);
    canvas = window_ensure_front(M, front, w, h);
    mrb_funcall_argv(M, canvas, MRB_SYM(clear), 0, nullptr);
  }

  // Everything below -- cursor, contents, pause arrow -- RGSS hides entirely
  // while a window is opening or closing.
  if (openness < 255) {
    mrb_gc_arena_restore(M, arena);
    gfx::node_invalidate(top_layer);
    return;
  }

  const mrb_int anim = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(_anim)));
  // Cursor: a blinking highlight from the windowskin cursor region (128,64,
  // 32,32) drawn at cursor_rect (content coords, offset by the padding), when
  // the window is active. It is a 9-slice with 2px corners (matching
  // RMXP/mkxp's buildFrame): the four 2x2 corners are copied 1:1, the four
  // edges are stretched along one axis and the centre fills the rest. The blink
  // alpha oscillates with @_anim. Redrawn each frame by Window#update because
  // scripts mutate cursor_rect in place.
  const mrb_value cr_v = mrb_iv_get(M, self, MRB_IVSYM(cursor_rect));
  const mrb_value active_v = mrb_iv_get(M, self, MRB_IVSYM(active));
  const bool active = mrb_nil_p(active_v) ? true : mrb_test(active_v);
  if (mrb_test(skin) && DATA_PTR(skin) && active && mrb_test(cr_v) &&
      DATA_PTR(cr_v)) {
    Rect& cr = DataType<Rect>::get(M, cr_v);
    if (cr.width > 0 && cr.height > 0) {
      const mrb_int phase = ((anim % 32) + 32) % 32;
      const mrb_int level = phase < 16 ? phase : 32 - phase;  // 0..16
      const mrb_int calpha = 255 - level * 8;                 // 255..127
      const mrb_value op = mrb_fixnum_value(calpha);
      const mrb_int dx = b + cr.x, dy = b + cr.y, dw = cr.width, dh = cr.height;
      // The cursor skin region and its 2px 9-slice corner size.
      const int sx = 128, sy = 64, ss = 32, k = 2;
      if (dw >= 2 * k && dh >= 2 * k) {
        // Corners (blt, 1:1). {tl, tr, bl, br} as {dstx, dsty, srcx, srcy}.
        const mrb_int corners[4][4] = {
            {dx, dy, sx, sy},
            {dx + dw - k, dy, sx + ss - k, sy},
            {dx, dy + dh - k, sx, sy + ss - k},
            {dx + dw - k, dy + dh - k, sx + ss - k, sy + ss - k}};
        for (const auto& c : corners) {
          const mrb_value a[] = {mrb_fixnum_value(c[0]), mrb_fixnum_value(c[1]),
                                 skin, make_rect(M, c[2], c[3], k, k), op};
          mrb_funcall_argv(M, canvas, blt, 5, a);
        }
        // Edges (stretch_blt) as {dstRect..., srcRect...}: top, bottom, left,
        // right. Top/bottom stretch horizontally, left/right vertically.
        const mrb_int edges[4][8] = {
            {dx + k, dy, dw - 2 * k, k, sx + k, sy, ss - 2 * k, k},
            {dx + k, dy + dh - k, dw - 2 * k, k, sx + k, sy + ss - k,
             ss - 2 * k, k},
            {dx, dy + k, k, dh - 2 * k, sx, sy + k, k, ss - 2 * k},
            {dx + dw - k, dy + k, k, dh - 2 * k, sx + ss - k, sy + k, k,
             ss - 2 * k}};
        for (const auto& e : edges) {
          const mrb_value a[] = {make_rect(M, e[0], e[1], e[2], e[3]), skin,
                                 make_rect(M, e[4], e[5], e[6], e[7]), op};
          mrb_funcall_argv(M, canvas, sblt, 4, a);
        }
        // Centre (stretch_blt).
        const mrb_value ctr[] = {
            make_rect(M, dx + k, dy + k, dw - 2 * k, dh - 2 * k), skin,
            make_rect(M, sx + k, sy + k, ss - 2 * k, ss - 2 * k), op};
        mrb_funcall_argv(M, canvas, sblt, 4, ctr);
      } else {
        // Rect too small for the 9-slice: fall back to a plain stretch.
        const mrb_value cur[] = {make_rect(M, dx, dy, dw, dh), skin,
                                 make_rect(M, sx, sy, ss, ss), op};
        mrb_funcall_argv(M, canvas, sblt, 4, cur);
      }
    }
  }
  // The scrolled contents, inset by WINDOW_PADDING. They go over the cursor, as
  // in RGSS: under it, an opaque cursor skin hides the selected entry's text.
  const mrb_value cont = mrb_iv_get(M, self, MRB_IVSYM(contents));
  mrb_iv_set(M, self, MRB_IVSYM(_contents_gen),
             rgss::key_value(M, window_contents_gen(M, cont)));
  if (mrb_test(cont) && DATA_PTR(cont)) {
    const mrb_int cop = clamp_opacity(M, self, "@contents_opacity");
    const mrb_int ox = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(ox)));
    const mrb_int oy = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(oy)));
    const mrb_value c[] = {mrb_fixnum_value(b), mrb_fixnum_value(b), cont,
                           make_rect(M, ox, oy, w - 2 * b, h - 2 * b),
                           mrb_fixnum_value(cop)};
    mrb_funcall_argv(M, canvas, blt, 5, c);
  }
  // Pause arrow: one of four 16x16 frames at (160,64) cycled by @_anim, drawn
  // centred on the bottom edge when the window is paused.
  if (mrb_test(skin) && DATA_PTR(skin) &&
      mrb_test(mrb_iv_get(M, self, MRB_IVSYM(pause)))) {
    const mrb_int f = (anim / 8) % 4;
    const mrb_value pa[] = {
        mrb_fixnum_value(w / 2 - 8), mrb_fixnum_value(h - 16), skin,
        make_rect(M, 160 + (f % 2) * 16, 64 + (f / 2) * 16, 16, 16),
        mrb_fixnum_value(255)};
    mrb_funcall_argv(M, canvas, blt, 5, pa);
  }
  mrb_gc_arena_restore(M, arena);
  gfx::node_invalidate(top_layer);
}

mrb_value window_init(mrb_state* M, mrb_value self) {
  mrb_value vp = mrb_nil_value();
  mrb_get_args(M, "|o", &vp);
  display_init(M, self, &window_type);
  gfx::Node* c = gfx::sprite_new(parent_object(M, vp));
  wrap_node(M, self, c);
  register_zobj(M, self);
  gfx::node_set_pos(c, 0, 0);
  mrb_iv_set(M, self, MRB_IVSYM(viewport), vp);
  // RGSS3's own stock Window_Base#create_contents (every VX Ace project ships
  // it unmodified) calls `contents.dispose` unconditionally as its first line
  // -- real RGSS never leaves a freshly constructed Window's `contents` nil,
  // it starts as a real (if trivial) Bitmap so that always-safe first dispose
  // has something to act on.
  RClass* initial_contents_bmp_class = mrb_class_get_under_id(
      M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
  const mrb_value initial_contents = DataType<Bitmap>::make(
      M, initial_contents_bmp_class, 1, 1, kPixelARGB8888);
  mrb_iv_set(M, self, MRB_IVSYM(contents), initial_contents);
  mrb_iv_set(M, self, MRB_IVSYM(width), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(height), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(contents_opacity), mrb_fixnum_value(255));
  mrb_iv_set(M, self, MRB_IVSYM(_anim), mrb_fixnum_value(0));
  if (g_window_layers) {
    const mrb_value front = mrb_obj_value(
        mrb_data_object_alloc(M, mrb_obj_class(M, self), nullptr, nullptr));
    display_init(M, front, &window_front_type);
    gfx::Node* f = gfx::sprite_new(parent_object(M, vp));
    gfx::node_set_pos(f, 0, 0);
    wrap_node(M, front, f);
    mrb_iv_set(M, self, MRB_IVSYM(_win_front), front);
    register_zobj(M, front);
    mrb_iv_set(M, front, MRB_IVSYM(z), mrb_fixnum_value(WINDOW_FRONT_Z));
    window_ensure_front(M, front, 1, 1);
  }
  window_ensure_canvas(M, self, 1, 1);
  return self;
}

mrb_value window_set_contents(mrb_state* M, mrb_value self) {
  mrb_value bmp;
  mrb_get_args(M, "o", &bmp);
  return rgss::window_contents_set_direct(M, self, bmp);
}

mrb_value window_set_width(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return rgss::window_width_set_direct(M, self, v);
}

mrb_value window_set_height(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return rgss::window_height_set_direct(M, self, v);
}

mrb_value window_set_ox_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_ox(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_ox_native_body(M, self, v);
}

mrb_value window_set_oy_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_oy(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_oy_native_body(M, self, v);
}

// RGSS keeps a window's opacities within 0..255, and scripts wait for the ends:
// the stock message window adds 24 a frame until contents_opacity == 255.
static mrb_int clamp_byte(mrb_int v) {
  return v < 0 ? 0 : v > 255 ? 255 : v;
}

mrb_value window_set_contents_opacity_native_body(mrb_state* M,
                                                  mrb_value self,
                                                  mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(contents_opacity),
             mrb_fixnum_value(clamp_byte(v)));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_contents_opacity(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_contents_opacity_native_body(M, self, v);
}

mrb_value window_set_skin(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return rgss::window_windowskin_set_direct(M, self, v);
}

mrb_value window_set_opacity_native_body(mrb_state* M,
                                         mrb_value self,
                                         mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(opacity), mrb_fixnum_value(clamp_byte(v)));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_opacity(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_opacity_native_body(M, self, v);
}

mrb_value window_set_back_opacity_native_body(mrb_state* M,
                                              mrb_value self,
                                              mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(back_opacity), mrb_fixnum_value(clamp_byte(v)));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_back_opacity(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_back_opacity_native_body(M, self, v);
}

mrb_value window_set_cursor_rect(mrb_state* M, mrb_value self) {
  mrb_value v;
  mrb_get_args(M, "o", &v);
  return rgss::window_cursor_rect_set_direct(M, self, v);
}

mrb_value window_set_active(mrb_state* M, mrb_value self) {
  mrb_bool v;
  mrb_get_args(M, "b", &v);
  return rgss::window_active_set_direct(M, self, v);
}

mrb_value window_set_pause(mrb_state* M, mrb_value self) {
  mrb_bool v;
  mrb_get_args(M, "b", &v);
  return rgss::window_pause_set_direct(M, self, v);
}

mrb_value window_set_stretch_native_body(mrb_state* M,
                                         mrb_value self,
                                         mrb_bool v) {
  mrb_iv_set(M, self, MRB_IVSYM(stretch), mrb_bool_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_set_stretch(mrb_state* M, mrb_value self) {
  mrb_bool v;
  mrb_get_args(M, "b", &v);
  return window_set_stretch_native_body(M, self, v);
}

// RGSS3 (VX Ace) added `Window#viewport=`: a window can be (re)assigned to a
// Viewport after construction, the same way Scene_Battle's stock windows are,
// so they clip and scroll with the battle viewport instead of the screen.
// `window_init` already threads an optional viewport through to
// `parent_object` at construction time, matching Sprite's own constructor --
// but nothing reassigns it afterward, which is what real games actually call
// (VX Ace's `Window.new(x, y, width, height)` never passes one). Reparenting
// the display node is the whole mechanism: the window's canvas becomes a child
// of the new viewport's (clipped, scrollable) content layer -- or the root
// screen for `nil`, via the same `parent_object` construction uses -- and
// `gfx_update`'s z-sort already groups by each object's live display parent
// every frame, so no further z-order or compositing change is needed.
mrb_value window_set_viewport_native_body(mrb_state* M,
                                          mrb_value self,
                                          mrb_value vp) {
  gfx::Node* obj = obj_require(M, self);
  gfx::node_reparent(obj, parent_object(M, vp));
  const mrb_value front = window_front(M, self);
  if (!mrb_nil_p(front))
    gfx::node_reparent(display_node(front), parent_object(M, vp));
  mrb_iv_set(M, self, MRB_IVSYM(viewport), vp);
  update_z(M);
  return vp;
}

mrb_value window_set_viewport(mrb_state* M, mrb_value self) {
  mrb_value vp;
  mrb_get_args(M, "o", &vp);
  return window_set_viewport_native_body(M, self, vp);
}

// A single number standing for a Tone's four channels, so a change can be
// spotted with one comparison. Shared with the viewport's tone tracking.
uint64_t vp_tone_key(const Tone& t);

// RGSS2/RGSS3 Window#openness: 0 (closed) .. 255 (open). Native rather than
// plain state because assigning it has to redraw -- the frame is drawn at a
// fraction of its height (see window_refresh), which *is* the open/close
// animation. `Window_Base#open` steps this by 48 a frame.
mrb_value window_set_openness_body(mrb_state* M, mrb_value self, mrb_int v);

mrb_value window_set_openness_native_body(mrb_state* M,
                                          mrb_value self,
                                          mrb_int v) {
  return window_set_openness_body(M, self, v);
}

mrb_value window_set_openness(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return window_set_openness_native_body(M, self, v);
}

mrb_value window_set_openness_body(mrb_state* M, mrb_value self, mrb_int v) {
  v = std::min<mrb_int>(255, std::max<mrb_int>(0, v));
  mrb_iv_set(M, self, MRB_IVSYM(openness), mrb_fixnum_value(v));
  window_refresh(M, self);
  return mrb_fixnum_value(v);
}

// RGSS2/RGSS3 Window#tone, created on first read like the viewport's so
// `window.tone.set(...)` has something to mutate.
mrb_value window_tone(mrb_state* M, mrb_value self) {
  mrb_value t = mrb_iv_get(M, self, MRB_IVSYM(tone));
  if (mrb_nil_p(t)) {
    const mrb_value args[] = {mrb_fixnum_value(0), mrb_fixnum_value(0),
                              mrb_fixnum_value(0), mrb_fixnum_value(0)};
    t = mrb_obj_new(M,
                    mrb_class_get_under_id(
                        M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Tone)),
                    4, args);
    mrb_iv_set(M, self, MRB_IVSYM(tone), t);
  }
  return t;
}

mrb_value window_set_tone_body(mrb_state* M, mrb_value self, mrb_value t);

mrb_value window_set_tone_native_body(mrb_state* M,
                                      mrb_value self,
                                      mrb_value t) {
  return window_set_tone_body(M, self, t);
}

mrb_value window_set_tone(mrb_state* M, mrb_value self) {
  mrb_value t;
  mrb_get_args(M, "o", &t);
  return window_set_tone_native_body(M, self, t);
}

mrb_value window_set_tone_body(mrb_state* M, mrb_value self, mrb_value t) {
  mrb_iv_set(M, self, MRB_IVSYM(tone), t);
  window_refresh(M, self);
  return t;
}

// Whether the tone changed since the last check. The scripts mutate the Tone
// *in place* (`window.tone.set(...)`) and call update every frame, so
// assignment alone is not enough to notice -- the same reason Viewport#tone is
// re-checked from its own update. One comparison when it did not move.
bool window_sync_tone(mrb_state* M, mrb_value self) {
  const mrb_value tv = mrb_iv_get(M, self, MRB_IVSYM(tone));
  const uint64_t key = (mrb_test(tv) && DATA_PTR(tv))
                           ? vp_tone_key(DataType<Tone>::get(M, tv))
                           : 0.0;
  const mrb_value prev = mrb_iv_get(M, self, MRB_IVSYM(_tone_key));
  if (rgss::key_is(M, prev, key))
    return false;
  mrb_iv_set(M, self, MRB_IVSYM(_tone_key), rgss::key_value(M, key));
  return true;
}

// Per-frame tick: advance the blink/pause animation and, when the window has a
// visible cursor or is paused, redraw so the animation and any in-place
// cursor_rect mutation show. Windows without a cursor or pause need no
// per-frame work beyond the tone and contents checks, one comparison each.
mrb_value window_update(mrb_state* M, mrb_value self) {
  const mrb_int anim = mrb_as_int(M, mrb_iv_get(M, self, MRB_IVSYM(_anim)));
  mrb_iv_set(M, self, MRB_IVSYM(_anim), mrb_fixnum_value(anim + 1));
  const mrb_value cr = mrb_iv_get(M, self, MRB_IVSYM(cursor_rect));
  const mrb_value active_v = mrb_iv_get(M, self, MRB_IVSYM(active));
  const bool active = mrb_nil_p(active_v) ? true : mrb_test(active_v);
  const bool has_cursor = active && mrb_test(cr) && DATA_PTR(cr) &&
                          DataType<Rect>::get(M, cr).width > 0;
  const bool paused = mrb_test(mrb_iv_get(M, self, MRB_IVSYM(pause)));
  const bool tone_moved = window_sync_tone(M, self);
  const bool drawn = !rgss::key_is(
      M, mrb_iv_get(M, self, MRB_IVSYM(_contents_gen)),
      window_contents_gen(M, mrb_iv_get(M, self, MRB_IVSYM(contents))));
  if (has_cursor || paused || tone_moved || drawn)
    window_refresh(M, self);
  return self;
}

#endif  // !defined(WIO_TERMINAL)

// ---- Viewport -------------------------------------------------------------

// Build an RGSS::Rect value.
mrb_value make_rect(mrb_state* M, mrb_int x, mrb_int y, mrb_int w, mrb_int h) {
  const mrb_value args[] = {mrb_fixnum_value(x), mrb_fixnum_value(y),
                            mrb_fixnum_value(w), mrb_fixnum_value(h)};
  return mrb_obj_new(M,
                     mrb_class_get_under_id(
                         M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Rect)),
                     4, args);
}

// Repaint the viewport's colour/flash overlay (defined with the rest of the
// overlay below; declared here because a rect change has to resize it).
void vp_refresh_overlay(mrb_state* M, mrb_value self);

// Push the stored @rect / @ox / @oy onto the underlying display nodes: the
// outer frame takes the rect's position and size (and clips to it), while the
// inner content layer is shifted by (-ox, -oy) to scroll its sprites.
void vp_apply(mrb_state* M, mrb_value self) {
  gfx::Node* outer = display_node(self);
  if (!outer)
    return;
  Rect& r = DataType<Rect>::get(M, mrb_iv_get(M, self, MRB_IVSYM(rect)));
  const mrb_int w = std::max<mrb_int>(r.width, 0);
  const mrb_int h = std::max<mrb_int>(r.height, 0);
  gfx::node_set_pos(outer, r.x, r.y);
  gfx::node_set_size(outer, w, h);

  gfx::Node* inner = gfx::viewport_content(outer);
  const mrb_value ox = mrb_iv_get(M, self, MRB_IVSYM(ox));
  const mrb_value oy = mrb_iv_get(M, self, MRB_IVSYM(oy));
  gfx::node_set_pos(inner, -(mrb_fixnum_p(ox) ? mrb_fixnum(ox) : 0),
                    -(mrb_fixnum_p(oy) ? mrb_fixnum(oy) : 0));
  gfx::node_set_size(inner, w, h);

  // The colour overlay covers the frame, so a resized viewport resizes it.
  vp_refresh_overlay(M, self);
}

mrb_value vp_init(mrb_state* M, mrb_value self) {
  // Viewport.new(x, y, width, height) | Viewport.new(rect) | Viewport.new
  // (the last covering the whole screen, matching RGSS).
  mrb_int x = 0, y = 0, w = 0, h = 0;
  const mrb_int argc = mrb_get_argc(M);
  if (argc == 1) {
    mrb_value rv;
    mrb_get_args(M, "o", &rv);
    Rect& r = DataType<Rect>::get(M, rv);
    x = r.x;
    y = r.y;
    w = r.width;
    h = r.height;
  } else if (argc >= 4) {
    mrb_get_args(M, "iiii", &x, &y, &w, &h);
  } else {
    int32_t dw, dh;
    gfx::display_size(get_display(M), dw, dh);
    w = dw;
    h = dh;
  }

  display_init(M, self, &viewport_type);
  gfx::Node* outer = gfx::viewport_new(game_root(get_display(M)));
  wrap_node(M, self, outer);
  register_zobj(M, self);
  mrb_iv_set(M, self, MRB_IVSYM(rect), make_rect(M, x, y, w, h));
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(0));
  mrb_iv_set(M, self, MRB_IVSYM(visible), mrb_true_value());
  vp_apply(M, self);
  return self;
}

mrb_value vp_rect(mrb_state* M, mrb_value self) {
  return mrb_iv_get(M, self, MRB_IVSYM(rect));
}

mrb_value vp_set_rect_native_body(mrb_state* M, mrb_value self, mrb_value rv) {
  Rect& r = DataType<Rect>::get(M, rv);
  mrb_iv_set(M, self, MRB_IVSYM(rect),
             make_rect(M, r.x, r.y, r.width, r.height));
  vp_apply(M, self);
  return rv;
}

mrb_value vp_set_rect(mrb_state* M, mrb_value self) {
  mrb_value rv;
  mrb_get_args(M, "o", &rv);
  return vp_set_rect_native_body(M, self, rv);
}

mrb_value vp_ox(mrb_state* M, mrb_value self) {
  return mrb_iv_get(M, self, MRB_IVSYM(ox));
}

mrb_value vp_oy(mrb_state* M, mrb_value self) {
  return mrb_iv_get(M, self, MRB_IVSYM(oy));
}

mrb_value vp_set_ox_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(ox), mrb_fixnum_value(v));
  vp_apply(M, self);
  return mrb_fixnum_value(v);
}

mrb_value vp_set_ox(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return vp_set_ox_native_body(M, self, v);
}

mrb_value vp_set_oy_native_body(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(oy), mrb_fixnum_value(v));
  vp_apply(M, self);
  return mrb_fixnum_value(v);
}

mrb_value vp_set_oy(mrb_state* M, mrb_value self) {
  mrb_int v;
  mrb_get_args(M, "i", &v);
  return vp_set_oy_native_body(M, self, v);
}

// ---- Viewport colour overlay ----------------------------------------------
//
// RGSS's `Viewport#color` is a flat colour laid over everything the viewport
// draws, and `#flash` is the same thing on a countdown. VX / VX Ace do every
// screen effect this way — `Spriteset_Map` fades with
// `@viewport3.color.set(0, 0, 0, 255 - brightness)` and flashes with
// `@viewport2.color.set(...)` — and the RPG2000 runtime wants the same
// mechanism for its screen fade/flash.
//
// The compositor cannot tint a container, but it can draw one more child on top
// of one: the overlay is a canvas the size of the viewport, filled with the
// effective colour, held as the outer frame's last child so it composites above
// the content layer. The z sweep in gfx_update only reorders *registered*
// objects, which all live inside that content layer, so the overlay stays on
// top without taking part in z ordering. This is the same "screen-sized colour
// at an opacity" measured working for the RPG2000 fade, moved into the viewport
// so it clips, scrolls and hides with it.
//
// Note the overlay is refreshed from `#update`, not only on assignment: the
// stock scripts mutate the colour *in place* (`viewport.color.set(...)`) and
// call `viewport.update` every frame, so re-reading it per frame is what makes
// an in-place change visible. The fill is skipped unless the effective colour
// actually changed, so a static viewport costs one comparison a frame.

// The overlay, created on demand and found again through the frame, so no
// pointer to it is kept alive across a GC.
gfx::Node* vp_overlay(mrb_state* M, mrb_value self, bool create) {
  gfx::Node* outer = display_node(self);
  if (!outer)
    return nullptr;
  return gfx::viewport_overlay(outer, create);
}

// The colour the overlay should show: the viewport's `color`, with the flash
// colour composited over it (src-over) while a flash is running. RGSS fades a
// flash out linearly over its duration.
Color vp_effective_color(mrb_state* M, mrb_value self) {
  Color out{0, 0, 0, 0};
  const mrb_value color_v = mrb_iv_get(M, self, MRB_IVSYM(color));
  if (mrb_test(color_v) && DATA_PTR(color_v))
    out = DataType<Color>::get(M, color_v);

  const mrb_value count_v = mrb_iv_get(M, self, MRB_IVSYM(flash_count));
  const mrb_value flash_v = mrb_iv_get(M, self, MRB_IVSYM(flash_color));
  const mrb_int count = mrb_fixnum_p(count_v) ? mrb_fixnum(count_v) : 0;
  if (count > 0 && mrb_test(flash_v) && DATA_PTR(flash_v)) {
    const mrb_value dur_v = mrb_iv_get(M, self, MRB_IVSYM(flash_duration));
    const mrb_int duration = mrb_fixnum_p(dur_v) ? mrb_fixnum(dur_v) : count;
    const Color f = DataType<Color>::get(M, flash_v);
    const rgss::Real fade = duration > 0 ? static_cast<rgss::Real>(count) /
                                               static_cast<rgss::Real>(duration)
                                         : static_cast<rgss::Real>(1);
    const rgss::Real a = (f.alpha / static_cast<rgss::Real>(255)) * fade;
    out.red = f.red * a + out.red * (static_cast<rgss::Real>(1) - a);
    out.green = f.green * a + out.green * (static_cast<rgss::Real>(1) - a);
    out.blue = f.blue * a + out.blue * (static_cast<rgss::Real>(1) - a);
    out.alpha = static_cast<rgss::Real>(255) * a +
                out.alpha * (static_cast<rgss::Real>(1) - a);
  }
  return out;
}

// Repaint the overlay from the current colour/flash state. Allocates (or
// resizes) its buffer to the viewport rect, and hides it entirely when the
// effective colour is transparent so a viewport with no effect draws nothing
// extra.
void vp_refresh_overlay(mrb_state* M, mrb_value self) {
  gfx::Node* outer = display_node(self);
  if (!outer)
    return;
  const Color c = vp_effective_color(M, self);
  const bool visible = c.alpha > 0.0;
  // The bytes bmp_put would fill the overlay bitmap with.
  if (gfx::viewport_set_color(outer, static_cast<uint8_t>(c.blue),
                              static_cast<uint8_t>(c.green),
                              static_cast<uint8_t>(c.red),
                              visible ? static_cast<uint8_t>(c.alpha) : 0))
    return;
  gfx::Node* ov = vp_overlay(M, self, visible);
  if (!ov)
    return;
  if (!visible) {
    gfx::node_set_hidden(ov, true);
    mrb_iv_set(M, self, MRB_IVSYM(_overlay_key), mrb_nil_value());
    return;
  }

  Rect& r = DataType<Rect>::get(M, mrb_iv_get(M, self, MRB_IVSYM(rect)));
  const mrb_int w = std::max<mrb_int>(r.width, 1);
  const mrb_int h = std::max<mrb_int>(r.height, 1);

  // Skip the fill when neither the colour nor the size changed since the last
  // one: #update runs this every frame. The channels are 0..255, so packing
  // them with the size into two doubles stays exact and allocates nothing.
  const uint64_t color_key =
      (static_cast<uint64_t>(static_cast<uint8_t>(c.red)) << 24) |
      (static_cast<uint64_t>(static_cast<uint8_t>(c.green)) << 16) |
      (static_cast<uint64_t>(static_cast<uint8_t>(c.blue)) << 8) |
      static_cast<uint64_t>(static_cast<uint8_t>(c.alpha));
  const uint64_t size_key = (static_cast<uint64_t>(w) << 16) |
                            static_cast<uint64_t>(static_cast<uint16_t>(h));
  const mrb_value prev_color = mrb_iv_get(M, self, MRB_IVSYM(_overlay_key));
  const mrb_value prev_size = mrb_iv_get(M, self, MRB_IVSYM(_overlay_size));
  if (rgss::key_is(M, prev_color, color_key) &&
      rgss::key_is(M, prev_size, size_key)) {
    gfx::node_set_hidden(ov, false);
    return;
  }

  const mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(_overlay_bmp));
  mrb_value bmp_v = cur;
  if (mrb_nil_p(cur) || DataType<Bitmap>::get(M, cur).width != w ||
      DataType<Bitmap>::get(M, cur).height != h) {
    RClass* bmp_class = mrb_class_get_under_id(
        M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Bitmap));
    bmp_v = DataType<Bitmap>::make(M, bmp_class, w, h, kPixelARGB8888);
    mrb_iv_set(M, self, MRB_IVSYM(_overlay_bmp), bmp_v);
    Bitmap& nb = DataType<Bitmap>::get(M, bmp_v);
    gfx::sprite_set_pixels(ov, nb.buffer.data(), w, h, kPixelARGB8888);
    gfx::node_set_size(ov, w, h);
  }

  Bitmap& b = DataType<Bitmap>::get(M, bmp_v);
  for (mrb_int y = 0; y < h; ++y)
    for (mrb_int x = 0; x < w; ++x)
      bmp_put(b, x, y, c.red, c.green, c.blue, c.alpha);
  b.dirty = true;
  gfx::node_set_hidden(ov, false);
  gfx::node_raise(ov);
  gfx::node_invalidate(ov);
  mrb_iv_set(M, self, MRB_IVSYM(_overlay_key), rgss::key_value(M, color_key));
  mrb_iv_set(M, self, MRB_IVSYM(_overlay_size), rgss::key_value(M, size_key));
}

// Re-composite every display object that lives in this viewport, so a tone
// change reaches what is already on screen. Each object bakes the viewport's
// tone into its own buffer when it composites (see viewport_tone), and only
// re-composites when something it owns changes -- so the viewport has to poke
// them. The z-order registry is the list of live display objects, and each one
// records the viewport it was created in.
void vp_refresh_children(mrb_state* M, mrb_value self) {
  RClass* rgss = mrb_module_get_id(M, MRB_SYM(RGSS));
  RClass* spr_class = mrb_class_get_under_id(M, rgss, MRB_SYM(Sprite));
#if !defined(WIO_TERMINAL)  // Plane is never registered on wio
  RClass* plane_class = mrb_class_get_under_id(M, rgss, MRB_SYM(Plane));
  RClass* tilemap_class = mrb_class_get_under_id(M, rgss, MRB_SYM(Tilemap));
#endif  // !defined(WIO_TERMINAL)
  const mrb_value objs = zorder_objs(M);
  for (mrb_int i = 0; i < ary_size(objs); ++i) {
    const mrb_value v = ary_items(objs)[i];
    if (!display_node(v))
      continue;
    const mrb_value vp = mrb_iv_get(M, v, MRB_IVSYM(viewport));
    if (!mrb_obj_equal(M, vp, self))
      continue;
    if (mrb_obj_is_kind_of(M, v, spr_class))
      spr_bind_display(M, v, display_node(v));
#if !defined(WIO_TERMINAL)  // Plane and Tilemap: not built on wio
    else if (mrb_obj_is_kind_of(M, v, plane_class))
      plane_retile(M, v);
    else if (mrb_obj_is_kind_of(M, v, tilemap_class))
      tilemap_refresh(M, v);
#endif  // !defined(WIO_TERMINAL)
  }
}

// The tone key the child refresh is gated on: the scripts mutate the Tone in
// place (`viewport.tone.set(...)`) and call #update every frame, so the value
// is re-read per frame and the (expensive) re-composite only runs when it
// actually moved. Channels are -255..255 and gray 0..255, so this packs
// exactly.
uint64_t vp_tone_key(const Tone& t) {
  return (static_cast<uint64_t>(static_cast<int32_t>(std::floor(t.red)) + 255)
          << 27) |
         (static_cast<uint64_t>(static_cast<int32_t>(std::floor(t.green)) + 255)
          << 18) |
         (static_cast<uint64_t>(static_cast<int32_t>(std::floor(t.blue)) + 255)
          << 9) |
         static_cast<uint64_t>(static_cast<int32_t>(std::floor(t.gray)));
}

// Re-composite this viewport's contents when its tone changed since the last
// check. Returns whether anything was refreshed.
bool vp_sync_tone(mrb_state* M, mrb_value self) {
  const Tone tn = viewport_tone(M, self);
  const uint64_t key = vp_tone_key(tn);
  const mrb_value prev = mrb_iv_get(M, self, MRB_IVSYM(_tone_key));
  if (rgss::key_is(M, prev, key))
    return false;
  mrb_iv_set(M, self, MRB_IVSYM(_tone_key), rgss::key_value(M, key));
  vp_refresh_children(M, self);
  return true;
}

// RGSS Viewport#tone: unlike #color (a layer over the viewport's contents), a
// tone *rescales what is drawn* -- desaturate toward luminance, then offset
// each channel -- so it cannot be an overlay. Each display object in the
// viewport folds it into its own composite instead (see viewport_tone), and
// this side makes sure they redo that when it changes.
mrb_value vp_tone(mrb_state* M, mrb_value self) {
  mrb_value t = mrb_iv_get(M, self, MRB_IVSYM(tone));
  if (mrb_nil_p(t)) {
    const mrb_value args[] = {mrb_fixnum_value(0), mrb_fixnum_value(0),
                              mrb_fixnum_value(0), mrb_fixnum_value(0)};
    t = mrb_obj_new(M,
                    mrb_class_get_under_id(
                        M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Tone)),
                    4, args);
    mrb_iv_set(M, self, MRB_IVSYM(tone), t);
  }
  return t;
}

mrb_value vp_set_tone_body(mrb_state* M, mrb_value self, mrb_value t);

mrb_value vp_set_tone_native_body(mrb_state* M, mrb_value self, mrb_value t) {
  return vp_set_tone_body(M, self, t);
}

mrb_value vp_set_tone(mrb_state* M, mrb_value self) {
  mrb_value t;
  mrb_get_args(M, "o", &t);
  return vp_set_tone_native_body(M, self, t);
}

mrb_value vp_set_tone_body(mrb_state* M, mrb_value self, mrb_value t) {
  mrb_iv_set(M, self, MRB_IVSYM(tone), t);
  vp_sync_tone(M, self);
  return t;
}

mrb_value vp_color(mrb_state* M, mrb_value self) {
  mrb_value c = mrb_iv_get(M, self, MRB_IVSYM(color));
  if (mrb_nil_p(c)) {
    const mrb_value args[] = {mrb_fixnum_value(0), mrb_fixnum_value(0),
                              mrb_fixnum_value(0), mrb_fixnum_value(0)};
    c = mrb_obj_new(M,
                    mrb_class_get_under_id(
                        M, mrb_module_get_id(M, MRB_SYM(RGSS)), MRB_SYM(Color)),
                    4, args);
    mrb_iv_set(M, self, MRB_IVSYM(color), c);
  }
  return c;
}

mrb_value vp_set_color(mrb_state* M, mrb_value self) {
  mrb_value c;
  mrb_get_args(M, "o", &c);
  return rgss::viewport_color_set_direct(M, self, c);
}

// Viewport#flash(color, duration): show `color` over the viewport, fading out
// over `duration` frames of #update. A nil colour is RGSS's "empty" flash,
// which for a viewport means no overlay at all.
mrb_value vp_flash(mrb_state* M, mrb_value self) {
  mrb_value color;
  mrb_int duration;
  mrb_get_args(M, "oi", &color, &duration);
  return rgss::viewport_flash_direct(M, self, color, duration);
}

// One frame: advance a running flash and repaint the overlay from the current
// colour (which the scripts mutate in place).
mrb_value vp_update(mrb_state* M, mrb_value self) {
  const mrb_value count_v = mrb_iv_get(M, self, MRB_IVSYM(flash_count));
  if (mrb_fixnum_p(count_v) && mrb_fixnum(count_v) > 0)
    mrb_iv_set(M, self, MRB_IVSYM(flash_count),
               mrb_fixnum_value(mrb_fixnum(count_v) - 1));
  vp_refresh_overlay(M, self);
  // The tone is mutated in place by the scripts, so re-read it per frame; the
  // re-composite it triggers is skipped unless the value actually moved.
  vp_sync_tone(M, self);
  return mrb_nil_value();
}

static mrb_value rect_s_load_native_body(mrb_state* M,
                                         mrb_value self,
                                         const char* p,
                                         mrb_int len) {
  int32_t v[4] = {0, 0, 0, 0};
  std::memcpy(v, p, std::min<mrb_int>(len, sizeof(v)));
  return DataType<Rect>::make(M, mrb_class_ptr(self), v[0], v[1], v[2], v[3]);
}

static mrb_value rect_dump_native_body(mrb_state* M, mrb_value self) {
  Rect& r = DataType<Rect>::get(M, self);
  int32_t v[4] = {(int32_t)r.x, (int32_t)r.y, (int32_t)r.width,
                  (int32_t)r.height};
  return mrb_str_new(M, reinterpret_cast<const char*>(v), sizeof(v));
}

static mrb_value rect_to_s_native_body(mrb_state* M, mrb_value self) {
  Rect& r = DataType<Rect>::get(M, self);
  char buf[128];
  std::snprintf(buf, sizeof(buf), "(%d, %d, %d, %d)", (int)r.x, (int)r.y,
                (int)r.width, (int)r.height);
  return mrb_str_new_cstr(M, buf);
}

static mrb_value rect_eq_native_body(mrb_state* M,
                                     mrb_value self,
                                     mrb_value o) {
  if (!mrb_obj_is_kind_of(M, o, mrb_class(M, self)))
    return mrb_false_value();
  Rect& a = DataType<Rect>::get(M, self);
  Rect& b = DataType<Rect>::get(M, o);
  return mrb_bool_value(a.x == b.x && a.y == b.y && a.width == b.width &&
                        a.height == b.height);
}

static mrb_value rect_empty_native_body(mrb_state* M, mrb_value self) {
  DataType<Rect>::get(M, self) = Rect{0, 0, 0, 0};
  return self;
}

static mrb_value rect_init(mrb_state* M, mrb_value self) {
  if (mrb_get_argc(M) == 0) {
    DataType<Rect>::alloc_obj(M, self);
  } else {
    mrb_int x, y, w, h;
    mrb_get_args(M, "iiii", &x, &y, &w, &h);
    DataType<Rect>::alloc_obj(M, self, x, y, w, h);
  }
  return self;
}

static mrb_value rect_set(mrb_state* M, mrb_value self) {
  if (mrb_get_argc(M) == 1) {
    V o;
    mrb_get_args(M, "o", &o);
    DataType<Rect>::get(M, self) = DataType<Rect>::get(M, o);
  } else {
    mrb_int x, y, w, h;
    mrb_get_args(M, "iiii", &x, &y, &w, &h);
    DataType<Rect>::get(M, self) = Rect{x, y, w, h};
  }
  return self;
}

static mrb_value rect_x(mrb_state* M, mrb_value self) {
  return rgss::rect_x_direct(M, self);
}
static mrb_value rect_y(mrb_state* M, mrb_value self) {
  return rgss::rect_y_direct(M, self);
}
static mrb_value rect_width(mrb_state* M, mrb_value self) {
  return rgss::rect_width_direct(M, self);
}
static mrb_value rect_height(mrb_state* M, mrb_value self) {
  return rgss::rect_height_direct(M, self);
}

static mrb_value rect_set_x(mrb_state* M, mrb_value self) {
  mrb_int x;
  mrb_get_args(M, "i", &x);
  return rgss::rect_x_set_direct(M, self, x);
}
static mrb_value rect_set_y(mrb_state* M, mrb_value self) {
  mrb_int x;
  mrb_get_args(M, "i", &x);
  return rgss::rect_y_set_direct(M, self, x);
}
static mrb_value rect_set_width(mrb_state* M, mrb_value self) {
  mrb_int x;
  mrb_get_args(M, "i", &x);
  return rgss::rect_width_set_direct(M, self, x);
}
static mrb_value rect_set_height(mrb_state* M, mrb_value self) {
  mrb_int x;
  mrb_get_args(M, "i", &x);
  return rgss::rect_height_set_direct(M, self, x);
}

static mrb_value rect_eq(mrb_state* M, mrb_value self) {
  V o;
  mrb_get_args(M, "o", &o);
  return rect_eq_native_body(M, self, o);
}

static mrb_value rect_load(mrb_state* M, mrb_value self) {
  const char* p;
  mrb_int len;
  mrb_get_args(M, "s", &p, &len);
  return rect_s_load_native_body(M, self, p, len);
}

// Register the Rect class: accessors, comparison and Marshal hooks.
void define_rect(mrb_state* M, RClass* m) {
  RClass* rect = mrb_define_class_under(M, m, "Rect", M->object_class);
  MRB_SET_INSTANCE_TT(rect, MRB_TT_DATA);
  g_native_rect_class = rect;
#if !defined(WIO_TERMINAL)  // Rect#dup/#clone: unused on wio
  static constexpr mrb_func_t rect_initialize_copy_tmpl = data_init_copy<Rect>;
#endif  // !defined(WIO_TERMINAL)
#define MRB_MT_CLASS RGSS__Rect
  static const mrb_mt_entry rect_methods[] = {
      MRB_MT_ENTRY(rect_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(4) | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)  // Rect#dup/#clone: unused on wio
      MRB_MT_ENTRY(rect_initialize_copy_tmpl, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(rect_set, MRB_SYM(set),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(3))                        //
      MRB_MT_ENTRY(rect_x, MRB_SYM(x), MRB_ARGS_NONE())                      //
      MRB_MT_ENTRY(rect_y, MRB_SYM(y), MRB_ARGS_NONE())                      //
      MRB_MT_ENTRY(rect_width, MRB_SYM(width), MRB_ARGS_NONE())              //
      MRB_MT_ENTRY(rect_height, MRB_SYM(height), MRB_ARGS_NONE())            //
      MRB_MT_ENTRY(rect_set_x, MRB_SYM_E(x), MRB_ARGS_REQ(1))                //
      MRB_MT_ENTRY(rect_set_y, MRB_SYM_E(y), MRB_ARGS_REQ(1))                //
      MRB_MT_ENTRY(rect_set_width, MRB_SYM_E(width), MRB_ARGS_REQ(1))        //
      MRB_MT_ENTRY(rect_set_height, MRB_SYM_E(height), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(rect_eq, MRB_OPSYM(eq), MRB_ARGS_REQ(1))                  //
      MRB_MT_ENTRY(rect_empty_native_body, MRB_SYM(empty), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(rect_to_s_native_body, MRB_SYM(to_s), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(rect_dump_native_body, MRB_SYM(_dump), MRB_ARGS_REQ(1))   //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, rect, rect_methods);
#define MRB_MT_CLASS RGSS__Rect_singleton
  static const mrb_mt_entry rect_class_methods[] = {
      MRB_MT_ENTRY(rect_load, MRB_SYM(_load), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(rect)),
                  rect_class_methods);
}

}  // namespace

// Table#[] and Table#[]= for bc2cpp's closed index helpers: the
// bodies of table_get and table_set with their arguments passed in, and the
// test for the receivers those methods answer.
extern "C" {
mrb_bool rgss_table_p(mrb_value v) {
  return mrb_data_p(v) && DATA_TYPE(v) == &DataType<Table>::data_type;
}

mrb_value rgss_table_aref_impl(mrb_state* M,
                               mrb_value self,
                               mrb_int x,
                               mrb_int y,
                               mrb_int z) {
  return table_get_impl(M, self, x, y, z);
}

mrb_value rgss_table_aset_impl(mrb_state* M,
                               mrb_value self,
                               mrb_int argc,
                               mrb_value a0,
                               mrb_value a1,
                               mrb_value a2,
                               mrb_value a3) {
  return table_set_impl(M, self, argc, a0, a1, a2, a3);
}
}

// Exported Bitmap pixel access (see include/rgss_bitmap.hxx). Defined at file
// scope but still able to reach the anonymous-namespace Bitmap/DataType above,
// which stay visible here within this translation unit.
namespace rgss {

uint8_t* bitmap_pixels(mrb_state* M, mrb_value v, int* w, int* h) {
  if (!mrb_data_p(v))
    return nullptr;
  void* p = mrb_data_check_get_ptr(M, v, &DataType<Bitmap>::data_type);
  if (!p)
    return nullptr;
  // `p` is the shared_ptr<Bitmap> box DataType<Bitmap> now stores (see that
  // struct's own comment), not a Bitmap* -- same double-indirection
  // DataType<Bitmap>::get itself does.
  Bitmap* b = reinterpret_cast<std::shared_ptr<Bitmap>*>(p)->get();
  if (w)
    *w = b->width;
  if (h)
    *h = b->height;
  // The caller writes through this pointer.
  promote_to_direct(*b);
  return b->buffer.data();
}

void bitmap_mark_dirty(mrb_state* M, mrb_value v) {
  if (!mrb_data_p(v))
    return;
  void* p = mrb_data_check_get_ptr(M, v, &DataType<Bitmap>::data_type);
  if (p)
    reinterpret_cast<std::shared_ptr<Bitmap>*>(p)->get()->dirty = true;
}

// bc2cpp's own direct-construct entry points (see include/
// rgss_construct.hxx and tools/bc2cpp/bc2cpp.rb's NATIVE_CONSTRUCT_
// TARGETS). Called directly in place of Class#new's own allocate+
// initialize dispatch when a compiled `.new` call site's receiver is
// provably one of these classes -- the runtime class-identity guard lives
// at the call site, against the matching `native_*_class` accessor
// below (a gem-init-captured RClass*, independent of whatever the
// constant table says right now, so a reassigned constant falls back to
// ordinary `mrb_funcall` rather than misconstructing).
//
// Unwrapped (native C++ typed) parameters, not mrb_value -- the
// generated call site does the same mrb_as_int/mrb_as_float unboxing
// mrb_get_args' own "i"/"f" format specifiers do internally (see
// compile_send's own comment), so a devirtualized `Tone.new(x)` still
// observes identical coercion and identical TypeError-raising to the
// ordinary #initialize dispatch it replaces. `klass` is the guarded
// `mrb_class_ptr(recv)` the call site already computed, passed straight
// through. (`:object`, Sprite's viewport, passes through as a plain
// `mrb_value` -- `spr_init`'s own "|o" never coerces or raises.)
//
// Rect has no clamping at all (plain ints, straight through).
// Color/Tone apply the exact same clamp255/clamp_signed255 calls their
// own #initialize (color_init/tone_init) already does -- not a second
// copy of that logic that could drift, just the same two free functions
// called again in the same field order.
mrb_value rect_new_direct(mrb_state* M,
                          RClass* klass,
                          mrb_int x,
                          mrb_int y,
                          mrb_int w,
                          mrb_int h) {
  return DataType<Rect>::make(M, klass, x, y, w, h);
}

mrb_value color_new_direct(mrb_state* M,
                           RClass* klass,
                           rgss::Real r,
                           rgss::Real g,
                           rgss::Real b,
                           rgss::Real a) {
  return DataType<Color>::make(M, klass, clamp255(r), clamp255(g), clamp255(b),
                               clamp255(a));
}

mrb_value tone_new_direct(mrb_state* M,
                          RClass* klass,
                          rgss::Real r,
                          rgss::Real g,
                          rgss::Real b,
                          rgss::Real gray) {
  return DataType<Tone>::make(M, klass, clamp_signed255(r), clamp_signed255(g),
                              clamp_signed255(b), clamp255(gray));
}

RClass* native_rect_class(void) {
  return g_native_rect_class;
}
RClass* native_color_class(void) {
  return g_native_color_class;
}
RClass* native_tone_class(void) {
  return g_native_tone_class;
}
RClass* native_sprite_class(void) {
  return g_native_sprite_class;
}
RClass* native_bitmap_class(void) {
  return g_native_bitmap_class;
}
RClass* native_table_class(void) {
  return g_native_table_class;
}
RClass* native_window_class(void) {
  return g_native_window_class;
}
RClass* native_viewport_class(void) {
  return g_native_viewport_class;
}
RClass* native_plane_class(void) {
  return g_native_plane_class;
}
RClass* native_tilemap_class(void) {
  return g_native_tilemap_class;
}

mrb_value bitmap_width_direct(mrb_state* M, mrb_value self) {
  return bmp_width(M, self);
}

mrb_value bitmap_rect_direct(mrb_state* M, mrb_value self) {
  return bmp_rect(M, self);
}

mrb_value bitmap_clear_direct(mrb_state* M, mrb_value self) {
  return bmp_clear(M, self);
}

mrb_value viewport_rect_direct(mrb_state* M, mrb_value self) {
  return vp_rect(M, self);
}

mrb_value bitmap_height_direct(mrb_state* M, mrb_value self) {
  return bmp_height(M, self);
}

mrb_value rect_x_direct(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).x);
}

mrb_value rect_y_direct(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).y);
}

mrb_value rect_width_direct(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).width);
}

mrb_value rect_height_direct(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).height);
}

mrb_value color_red_direct(mrb_state* M, mrb_value self) {
  return component_get<Color, &Color::red>(M, self);
}

mrb_value color_green_direct(mrb_state* M, mrb_value self) {
  return component_get<Color, &Color::green>(M, self);
}

mrb_value color_blue_direct(mrb_state* M, mrb_value self) {
  return component_get<Color, &Color::blue>(M, self);
}

mrb_value color_alpha_direct(mrb_state* M, mrb_value self) {
  return component_get<Color, &Color::alpha>(M, self);
}

mrb_value tone_red_direct(mrb_state* M, mrb_value self) {
  return component_get<Tone, &Tone::red>(M, self);
}

mrb_value tone_green_direct(mrb_state* M, mrb_value self) {
  return component_get<Tone, &Tone::green>(M, self);
}

mrb_value tone_blue_direct(mrb_state* M, mrb_value self) {
  return component_get<Tone, &Tone::blue>(M, self);
}

mrb_value tone_gray_direct(mrb_state* M, mrb_value self) {
  return component_get<Tone, &Tone::gray>(M, self);
}

mrb_value disposed_direct(mrb_state* M, mrb_value self) {
  return obj_disposed(M, self);
}

mrb_value visible_direct(mrb_state* M, mrb_value self) {
  return obj_visible(M, self);
}

mrb_value sprite_update_direct(mrb_state* M, mrb_value self) {
  return spr_update(M, self);
}

mrb_value viewport_update_direct(mrb_state* M, mrb_value self) {
  return vp_update(M, self);
}

mrb_value dispose_direct(mrb_state* M, mrb_value self) {
  return obj_dispose(M, self);
}

// bc2cpp's direct-construct entry point for `Sprite.new` /
// `Sprite.new(viewport)` (NATIVE_CONSTRUCT_TARGETS,
// include/rgss_construct.hxx): the same body as `spr_init`, but the viewport
// arrives pre-resolved and the object is allocated here (Class#new's own
// `self.allocate` step, which the direct path bypasses).
mrb_value sprite_new_direct(mrb_state* M, RClass* klass, mrb_value viewport) {
  mrb_value self = mrb_obj_value(mrb_obj_alloc(M, MRB_TT_DATA, klass));
  display_init(M, self, &sprite_type);
  gfx::Node* p = gfx::sprite_new(parent_object(M, viewport));
  wrap_node(M, self, p);
  register_zobj(M, self);
  mrb_iv_set(M, self, MRB_IVSYM(viewport), viewport);
  return self;
}

// Bitmap's own entry: only the 2-Integer-arg size shape
// (`Bitmap.new(w, h)`, ~105 real sites) -- the (`String`, ...) file-load
// shapes keep ordinary dispatch (see NATIVE_CONSTRUCT_TARGETS' own
// `type_guard` comment for how the call site picks). Reproduces
// `bmp_init_size`'s own body exactly (`mrb_get_args(M, "ii", ...)` then
// `alloc_obj(M, self, w, h, kPixelARGB8888)`), parameterized
// on the already-checked dimensions the same way the other entries
// parameterize on their own unboxed arguments. The Ruby-level
// `Bitmap#initialize(f, s)` dispatches to `_init_size` exactly when its
// first argument is not a String -- both Integer-tagged arguments prove
// that branch, so the direct call observes identical behavior including
// for negative/huge dimensions (whatever `alloc_obj` does with them,
// both paths do equally). `_begin_load`'s own global diagnostics are a
// String-branch-only affair, never touched here.
mrb_value bitmap_new_direct(mrb_state* M, RClass* klass, mrb_int w, mrb_int h) {
  return DataType<Bitmap>::make(M, klass, w, h, kPixelARGB8888, LazyPixels{});
}

mrb_value sprite_bitmap_set_direct(mrb_state* M,
                                   mrb_value self,
                                   mrb_value bitmap) {
  // Another bitmap is shown whole: RGSS sets src_rect to its size. A sprite
  // whose src_rect nobody asked for has none, which means the same.
  if (g_sprite_origin && !mrb_nil_p(bitmap) &&
      !mrb_obj_equal(M, mrb_iv_get(M, self, MRB_IVSYM(bitmap)), bitmap)) {
    const mrb_value rect = mrb_iv_get(M, self, MRB_IVSYM(src_rect));
    if (mrb_test(rect) && DATA_PTR(rect)) {
      const Bitmap& b = DataType<Bitmap>::raw(M, bitmap);
      DataType<Rect>::get(M, rect) = Rect{0, 0, b.width, b.height};
    }
  }
  mrb_iv_set(M, self, MRB_IVSYM(bitmap), bitmap);
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return bitmap;
}

mrb_value bitmap_fill_rect_direct(mrb_state* M,
                                  mrb_value self,
                                  mrb_value x_value,
                                  mrb_value y_value,
                                  mrb_value w_value,
                                  mrb_value h_value,
                                  mrb_value color) {
  const mrb_int x = mrb_as_int(M, x_value);
  const mrb_int y = mrb_as_int(M, y_value);
  const mrb_int w = mrb_as_int(M, w_value);
  const mrb_int h = mrb_as_int(M, h_value);
  Bitmap& b = bmp_raw(M, self);
  fill_pixels(b, x, y, w, h, DataType<Color>::get(M, color));
  b.dirty = true;
  return self;
}

// `rc_fields` non-null stands in for `source_rect` (STACK_RECT).
// An opaque blt of an indexed src covering the whole of a still blank dst
// leaves the palette form: each pixel is its palette entry, or transparent
// black where the entry is transparent. Only a palette whose alphas are all 0
// or 255 qualifies (a partial alpha blends onto the blank instead).
static bool blt_lift_indexed(Bitmap& dst,
                             const Bitmap& sb,
                             mrb_int x,
                             mrb_int y,
                             const Rect& rc,
                             mrb_int opacity) {
  if (!dst.lazy || dst.deferred || !sb.indexed() || &sb == &dst ||
      opacity < 255 || x != 0 || y != 0 || rc.x < 0 || rc.y < 0 ||
      rc.width != dst.width || rc.height != dst.height ||
      rc.x + rc.width > sb.width || rc.y + rc.height > sb.height ||
      pixel_size(dst.format) != 4)
    return false;
  const uint8_t* sp = sb.pal();
  for (size_t i = 0; i < 256; ++i)
    if (sp[i * 4 + 3] != 0 && sp[i * 4 + 3] != 255)
      return false;
  std::vector<uint8_t> indices, pal;
  const size_t w = static_cast<size_t>(rc.width);
  pixel_alloc(w * rc.height, [&] { indices.resize(w * rc.height); });
  pixel_alloc(256 * 4, [&] { pal.assign(sp, sp + 256 * 4); });
  for (mrb_int row = 0; row < rc.height; ++row)
    std::memcpy(indices.data() + row * w,
                sb.px() + static_cast<size_t>(rc.y + row) * sb.width + rc.x, w);
  for (size_t i = 0; i < 256; ++i)
    if (pal[i * 4 + 3] == 0)
      std::memset(pal.data() + i * 4, 0, 4);
  become_indexed(dst, std::move(indices), std::move(pal));
  return true;
}

static mrb_value blt_rect(mrb_state* M,
                          mrb_value self,
                          mrb_value x_value,
                          mrb_value y_value,
                          mrb_value source,
                          mrb_value source_rect,
                          const Rect* rc_fields,
                          mrb_value opacity_value,
                          mrb_bool opacity_given) {
  const mrb_int x = mrb_as_int(M, x_value);
  const mrb_int y = mrb_as_int(M, y_value);
  void* source_data = mrb_data_get_ptr(M, source, &DataType<Bitmap>::data_type);
  Bitmap& dst = bmp_raw(M, self);
  const Rect& rc = rc_fields ? *rc_fields : DataType<Rect>::get(M, source_rect);
  mrb_int opacity = opacity_given ? mrb_as_int(M, opacity_value) : 255;
  if (opacity < 0)
    opacity = 0;
  if (opacity > 255)
    opacity = 255;
  if (!dst.deferred ||
      !deferred_record(dst, bmp_require_shared(M, source_data), x, y, rc,
                       static_cast<int>(opacity), false)) {
    Bitmap& sb = bmp_require(M, source_data);
    if (!blt_lift_indexed(dst, sb, x, y, rc, opacity))
      blt_pixels(bmp_self(M, self), sb, x, y, rc, opacity);
  }
  dst.dirty = true;
  return self;
}

mrb_value bitmap_blt_direct(mrb_state* M,
                            mrb_value self,
                            mrb_value x_value,
                            mrb_value y_value,
                            mrb_value source,
                            mrb_value source_rect,
                            mrb_value opacity_value,
                            mrb_bool opacity_given) {
  return blt_rect(M, self, x_value, y_value, source, source_rect, nullptr,
                  opacity_value, opacity_given);
}

static Rect rect_of(const RectFields& f) {
  Rect r;
  r.x = f.x;
  r.y = f.y;
  r.width = f.width;
  r.height = f.height;
  return r;
}

mrb_value bitmap_blt_rects_direct(mrb_state* M,
                                  mrb_value self,
                                  mrb_value x_value,
                                  mrb_value y_value,
                                  mrb_value source,
                                  const RectFields& source_rect,
                                  mrb_value opacity_value,
                                  mrb_bool opacity_given) {
  const Rect rc = rect_of(source_rect);
  return blt_rect(M, self, x_value, y_value, source, mrb_nil_value(), &rc,
                  opacity_value, opacity_given);
}

mrb_value bitmap_stretch_blt_rects_direct(mrb_state* M,
                                          mrb_value self,
                                          mrb_value destination_rect,
                                          const RectFields* destination_fields,
                                          mrb_value source,
                                          mrb_value source_rect,
                                          const RectFields* source_fields,
                                          mrb_value opacity,
                                          mrb_bool opacity_given) {
  void* source_data = mrb_data_get_ptr(M, source, &DataType<Bitmap>::data_type);
  Rect dr, sr;
  if (destination_fields)
    dr = rect_of(*destination_fields);
  if (source_fields)
    sr = rect_of(*source_fields);
  return stretch_blt_rects(M, self, destination_rect,
                           destination_fields ? &dr : nullptr, source_data,
                           source_rect, source_fields ? &sr : nullptr, opacity,
                           opacity_given);
}

mrb_value bitmap_copy_blt_rects_direct(mrb_state* M,
                                       mrb_value self,
                                       mrb_value x,
                                       mrb_value y,
                                       mrb_value source,
                                       const RectFields& source_rect) {
  mrb_int dx = mrb_as_int(M, x);
  mrb_int dy = mrb_as_int(M, y);
  void* source_data = mrb_data_get_ptr(M, source, &DataType<Bitmap>::data_type);
  const Rect rc = rect_of(source_rect);
  return copy_blt_rect(M, self, dx, dy, source_data, mrb_nil_value(), &rc);
}

mrb_value bitmap_stretch_blt_direct(mrb_state* M,
                                    mrb_value self,
                                    mrb_value destination_rect,
                                    mrb_value source,
                                    mrb_value source_rect,
                                    mrb_value opacity,
                                    mrb_bool opacity_given) {
  void* source_data = mrb_data_get_ptr(M, source, &DataType<Bitmap>::data_type);
  return bmp_stretch_blt_body(M, self, destination_rect, source_data,
                              source_rect, opacity, opacity_given);
}

mrb_value bitmap_draw_text_direct(mrb_state* M,
                                  mrb_value self,
                                  mrb_int argc,
                                  const mrb_value* argv) {
  mrb_int x, y, w, h, align = 0;
  mrb_value text;
  if (argc <= 3) {
    Rect& rect = DataType<Rect>::get(M, argv[0]);
    x = rect.x;
    y = rect.y;
    w = rect.width;
    h = rect.height;
    text = argv[1];
    if (argc == 3)
      align = mrb_as_int(M, argv[2]);
  } else {
    x = mrb_as_int(M, argv[0]);
    y = mrb_as_int(M, argv[1]);
    w = mrb_as_int(M, argv[2]);
    h = mrb_as_int(M, argv[3]);
    text = argv[4];
    if (argc == 6)
      align = mrb_as_int(M, argv[5]);
  }
  return bmp_draw_text_body(M, self, x, y, w, h, text, align);
}

mrb_value bitmap_copy_blt_direct(mrb_state* M,
                                 mrb_value self,
                                 mrb_value x,
                                 mrb_value y,
                                 mrb_value source,
                                 mrb_value source_rect) {
  mrb_int dx = mrb_as_int(M, x);
  mrb_int dy = mrb_as_int(M, y);
  void* source_data = mrb_data_get_ptr(M, source, &DataType<Bitmap>::data_type);
  return bmp_copy_blt_body(M, self, dx, dy, source_data, source_rect);
}

mrb_value bitmap_text_size_direct(mrb_state* M,
                                  mrb_value self,
                                  mrb_value text) {
  text = mrb_ensure_string_type(M, text);
  return bmp_text_size_body(M, self, RSTRING_PTR(text), RSTRING_LEN(text));
}

mrb_value sprite_opacity_set_direct(mrb_state* M,
                                    mrb_value self,
                                    mrb_value opacity) {
  return spr_set_opacity_body(M, self, mrb_as_int(M, opacity));
}

mrb_value sprite_tone_set_direct(mrb_state* M, mrb_value self, mrb_value tone) {
  return spr_set_tone_body(M, self, tone);
}

mrb_value viewport_tone_set_direct(mrb_state* M,
                                   mrb_value self,
                                   mrb_value tone) {
  return vp_set_tone_body(M, self, tone);
}

// Native setters/getters shared by the mrb_define_method bindings (which unpack
// mrb_get_args and forward here) and by bc2cpp's exact-class-guarded calls, so
// the two paths cannot drift. Arguments arrive already typed: the generated
// call site checks mrb_integer_p before calling an mrb_int entry point and
// otherwise dispatches, leaving the coercion and TypeError to the binding.
// Raising on a disposed receiver (obj_require) is unchanged.
mrb_value object_x_set_direct(mrb_state* M, mrb_value self, mrb_int x) {
  gfx::Node* obj = obj_require(M, self);
  // Same-value skip: render code repositions sprites every frame (the player
  // tracks the camera whether or not it moved) and the backend's setter
  // invalidates without comparing. The mirrored ivar is authoritative -- every
  // write passes through here.
  mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(x));
  if (!mrb_fixnum_p(cur) || mrb_fixnum(cur) != x) {
    gfx::node_set_x(obj, x - iv_int(M, self, MRB_IVSYM(_origin_x)));
    mrb_iv_set(M, self, MRB_IVSYM(x), mrb_fixnum_value(x));
    const mrb_value front = window_front(M, self);
    if (!mrb_nil_p(front))
      object_x_set_direct(M, front, x);
  }
  return self;
}

mrb_value object_y_set_direct(mrb_state* M, mrb_value self, mrb_int y) {
  gfx::Node* obj = obj_require(M, self);
  // Same-value skip, see object_x_set_direct.
  mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(y));
  if (!mrb_fixnum_p(cur) || mrb_fixnum(cur) != y) {
    gfx::node_set_y(obj, y - iv_int(M, self, MRB_IVSYM(_origin_y)));
    mrb_iv_set(M, self, MRB_IVSYM(y), mrb_fixnum_value(y));
    const mrb_value front = window_front(M, self);
    if (!mrb_nil_p(front))
      object_y_set_direct(M, front, y);
  }
  return self;
}

mrb_value object_z_set_direct(mrb_state* M, mrb_value self, mrb_int z) {
  mrb_iv_set(M, self, MRB_IVSYM(z), mrb_fixnum_value(z));
  const mrb_value front = window_front(M, self);
  if (!mrb_nil_p(front))
    mrb_iv_set(M, front, MRB_IVSYM(z), mrb_fixnum_value(z + WINDOW_FRONT_Z));
  update_z(M);
  return self;
}

mrb_value object_visible_set_direct(mrb_state* M, mrb_value self, mrb_bool v) {
  gfx::Node* obj = obj_require(M, self);
  // Same-value skip, see object_x_set_direct: visibility is re-asserted every
  // frame by several draw paths (pictures, vehicles, the battle gate). An unset
  // ivar (fresh sprite) must apply: display nodes start visible, and nil here
  // means "never poked", not "hidden".
  mrb_value cur = mrb_iv_get(M, self, MRB_IVSYM(visible));
  if (mrb_nil_p(cur) || mrb_test(cur) != v) {
    if (v)
      gfx::node_set_hidden(obj, false);
    else
      gfx::node_set_hidden(obj, true);
    mrb_iv_set(M, self, MRB_IVSYM(visible), mrb_bool_value(v));
    const mrb_value front = window_front(M, self);
    if (!mrb_nil_p(front))
      object_visible_set_direct(M, front, v);
  }
  return self;
}

mrb_value sprite_color_set_direct(mrb_state* M, mrb_value self, mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(color), v);
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return v;
}

mrb_value sprite_flash_direct(mrb_state* M,
                              mrb_value self,
                              mrb_value color,
                              mrb_int duration) {
  mrb_iv_set(M, self, MRB_IVSYM(flash_color), color);
  mrb_iv_set(M, self, MRB_IVSYM(flash_duration), mrb_fixnum_value(duration));
  mrb_iv_set(M, self, MRB_IVSYM(flash_count), mrb_fixnum_value(duration));
  gfx::Node* obj = obj_require(M, self);
  spr_bind_display(M, self, obj);
  return mrb_nil_value();
}

mrb_value viewport_color_set_direct(mrb_state* M, mrb_value self, mrb_value c) {
  mrb_iv_set(M, self, MRB_IVSYM(color), c);
  vp_refresh_overlay(M, self);
  return c;
}

mrb_value viewport_flash_direct(mrb_state* M,
                                mrb_value self,
                                mrb_value color,
                                mrb_int duration) {
  mrb_iv_set(M, self, MRB_IVSYM(flash_color), color);
  mrb_iv_set(M, self, MRB_IVSYM(flash_duration), mrb_fixnum_value(duration));
  mrb_iv_set(M, self, MRB_IVSYM(flash_count),
             mrb_fixnum_value(mrb_nil_p(color) ? 0 : duration));
  vp_refresh_overlay(M, self);
  return mrb_nil_value();
}

mrb_value viewport_tone_direct(mrb_state* M, mrb_value self) {
  return vp_tone(M, self);
}

mrb_value viewport_color_direct(mrb_state* M, mrb_value self) {
  return vp_color(M, self);
}

mrb_value rect_x_set_direct(mrb_state* M, mrb_value self, mrb_int x) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).x = x);
}

mrb_value rect_y_set_direct(mrb_state* M, mrb_value self, mrb_int y) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).y = y);
}

mrb_value rect_width_set_direct(mrb_state* M, mrb_value self, mrb_int w) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).width = w);
}

mrb_value rect_height_set_direct(mrb_state* M, mrb_value self, mrb_int h) {
  return mrb_fixnum_value(DataType<Rect>::get(M, self).height = h);
}

#if !defined(WIO_TERMINAL)
// Window, Tilemap and Plane bodies exist only off wio.
mrb_value window_update_direct(mrb_state* M, mrb_value self) {
  return window_update(M, self);
}

mrb_value tilemap_dispose_direct(mrb_state* M, mrb_value self) {
  return tilemap_dispose(M, self);
}

mrb_value window_openness_set_direct(mrb_state* M,
                                     mrb_value self,
                                     mrb_value openness) {
  return window_set_openness_body(M, self, mrb_as_int(M, openness));
}

mrb_value window_tone_set_direct(mrb_state* M, mrb_value self, mrb_value tone) {
  return window_set_tone_body(M, self, tone);
}

mrb_value window_tone_direct(mrb_state* M, mrb_value self) {
  return window_tone(M, self);
}

mrb_value window_contents_set_direct(mrb_state* M,
                                     mrb_value self,
                                     mrb_value bmp) {
  mrb_iv_set(M, self, MRB_IVSYM(contents), bmp);
  window_refresh(M, self);
  return bmp;
}

mrb_value window_width_set_direct(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(width), mrb_fixnum_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_height_set_direct(mrb_state* M, mrb_value self, mrb_int v) {
  mrb_iv_set(M, self, MRB_IVSYM(height), mrb_fixnum_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_windowskin_set_direct(mrb_state* M,
                                       mrb_value self,
                                       mrb_value skin) {
  mrb_iv_set(M, self, MRB_IVSYM(windowskin), skin);
  window_refresh(M, self);
  return skin;
}

mrb_value window_cursor_rect_set_direct(mrb_state* M,
                                        mrb_value self,
                                        mrb_value rect) {
  mrb_iv_set(M, self, MRB_IVSYM(cursor_rect), rect);
  window_refresh(M, self);
  return rect;
}

mrb_value window_active_set_direct(mrb_state* M, mrb_value self, mrb_bool v) {
  mrb_iv_set(M, self, MRB_IVSYM(active), mrb_bool_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value window_pause_set_direct(mrb_state* M, mrb_value self, mrb_bool v) {
  mrb_iv_set(M, self, MRB_IVSYM(pause), mrb_bool_value(v));
  window_refresh(M, self);
  return self;
}

mrb_value tilemap_z_set_direct(mrb_state* M, mrb_value self, mrb_int z) {
  mrb_iv_set(M, self, MRB_IVSYM(z), mrb_fixnum_value(z));
  const mrb_value above = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_obj));
  if (mrb_test(above))
    mrb_iv_set(M, above, MRB_IVSYM(z), mrb_fixnum_value(z + TILEMAP_ABOVE_Z));
  update_z(M);
  return self;
}

mrb_value tilemap_visible_set_direct(mrb_state* M, mrb_value self, mrb_bool v) {
  gfx::Node* obj = obj_require(M, self);
  const mrb_value above = mrb_iv_get(M, self, MRB_IVSYM(_tm_above_obj));
  gfx::Node* al = mrb_test(above) ? display_node(above) : nullptr;
  if (v) {
    gfx::node_set_hidden(obj, false);
    if (al)
      gfx::node_set_hidden(al, false);
  } else {
    gfx::node_set_hidden(obj, true);
    if (al)
      gfx::node_set_hidden(al, true);
  }
  mrb_iv_set(M, self, MRB_IVSYM(visible), mrb_bool_value(v));
  return self;
}

mrb_value plane_color_set_direct(mrb_state* M, mrb_value self, mrb_value v) {
  mrb_iv_set(M, self, MRB_IVSYM(color), v);
  plane_retile(M, self);
  return v;
}
#else   // defined(WIO_TERMINAL)
// The classes are never instantiated on wio, so their exact-class guards are
// never true; these only satisfy the link of generated call sites.
static mrb_value compiled_out_direct(mrb_state* M, mrb_value self) {
  mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NotImplementedError)),
             "%C is not compiled into the Wio Terminal build (ADR 0220)",
             mrb_obj_class(M, self));
  return self;
}

mrb_value window_update_direct(mrb_state* M, mrb_value self) {
  return compiled_out_direct(M, self);
}
mrb_value tilemap_dispose_direct(mrb_state* M, mrb_value self) {
  return compiled_out_direct(M, self);
}
mrb_value window_openness_set_direct(mrb_state* M, mrb_value self, mrb_value) {
  return compiled_out_direct(M, self);
}
mrb_value window_tone_set_direct(mrb_state* M, mrb_value self, mrb_value) {
  return compiled_out_direct(M, self);
}
mrb_value window_tone_direct(mrb_state* M, mrb_value self) {
  return compiled_out_direct(M, self);
}
mrb_value window_contents_set_direct(mrb_state* M, mrb_value self, mrb_value) {
  return compiled_out_direct(M, self);
}
mrb_value window_width_set_direct(mrb_state* M, mrb_value self, mrb_int) {
  return compiled_out_direct(M, self);
}
mrb_value window_height_set_direct(mrb_state* M, mrb_value self, mrb_int) {
  return compiled_out_direct(M, self);
}
mrb_value window_windowskin_set_direct(mrb_state* M,
                                       mrb_value self,
                                       mrb_value) {
  return compiled_out_direct(M, self);
}
mrb_value window_cursor_rect_set_direct(mrb_state* M,
                                        mrb_value self,
                                        mrb_value) {
  return compiled_out_direct(M, self);
}
mrb_value window_active_set_direct(mrb_state* M, mrb_value self, mrb_bool) {
  return compiled_out_direct(M, self);
}
mrb_value window_pause_set_direct(mrb_state* M, mrb_value self, mrb_bool) {
  return compiled_out_direct(M, self);
}
mrb_value tilemap_z_set_direct(mrb_state* M, mrb_value self, mrb_int) {
  return compiled_out_direct(M, self);
}
mrb_value tilemap_visible_set_direct(mrb_state* M, mrb_value self, mrb_bool) {
  return compiled_out_direct(M, self);
}
mrb_value plane_color_set_direct(mrb_state* M, mrb_value self, mrb_value) {
  return compiled_out_direct(M, self);
}
#endif  // !defined(WIO_TERMINAL)

mrb_value table_new_direct(mrb_state* M,
                           RClass* klass,
                           mrb_int argc,
                           mrb_int x,
                           mrb_int y,
                           mrb_int z) {
  auto table = DataType<Table>::make_owned(M, int32_t{1}, int32_t{0},
                                           int32_t{1}, int32_t{1});
  table_initialize_fields(*table, argc, x, y, z);
  return DataType<Table>::make_direct(M, klass, std::move(table));
}

}  // namespace rgss

// The port's display (rgss_set_display in the backend) is RGSS::_display.
void rgss::gfx::display_attached(mrb_state* M, Display* display) {
  mrb_assert(
      !mrb_const_defined(M, mrb_obj_value(mrb_module_get_id(M, MRB_SYM(RGSS))),
                         MRB_SYM(_display)));
  mrb_const_set(M, mrb_obj_value(mrb_module_get(M, "RGSS")),
                mrb_intern_lit(M, "_display"), mrb_cptr_value(M, display));
}

// RGSS.mouse_x / mouse_y / mouse_pressed? — the pointer state captured by the
// SDL backend (see input_bridge.cxx). Read by MV's TouchInput bridge.
static mrb_value mouse_x_m(mrb_state* M, mrb_value) {
  (void)M;
  return mrb_fixnum_value(rgss_mouse_x());
}
static mrb_value mouse_y_m(mrb_state* M, mrb_value) {
  (void)M;
  return mrb_fixnum_value(rgss_mouse_y());
}
static mrb_value mouse_pressed_m(mrb_state* M, mrb_value) {
  (void)M;
  return mrb_bool_value(rgss_mouse_pressed() != 0);
}

#if !defined(WIO_TERMINAL)
// RGSS._vkey(vk, take): a Windows virtual key's bits, 1 held, 2 hit since last
// taken, 4 toggled; nil while no keyboard has sent any key. From 256 on, the
// gamepad's left, right, up, down and buttons 1 to 12: 1 held.
static mrb_value vkey_m(mrb_state* M, mrb_value) {
  mrb_int vk;
  mrb_bool take;
  mrb_get_args(M, "ib", &vk, &take);
  const int bits =
      vk < 0 || vk > 271 ? 0 : rgss_vkey(static_cast<int>(vk), take);
  return bits < 0 ? mrb_nil_value() : mrb_fixnum_value(bits);
}

// RGSS._show_cursor(shown): the mouse pointer over the window.
static mrb_value show_cursor_m(mrb_state* M, mrb_value) {
  mrb_bool shown;
  mrb_get_args(M, "b", &shown);
  rgss_cursor_show(shown);
  return mrb_nil_value();
}

// The sums of zlib: `crc` its CRC-32, otherwise Adler-32.
uint32_t zlib_checksum(const char* bytes, size_t size, uint32_t sum, bool crc) {
  const auto* p = reinterpret_cast<const uint8_t*>(bytes);
  if (!crc) {
    uint32_t a = sum & 0xFFFF, b = sum >> 16;
    for (size_t i = 0; i < size; ++i) {
      a = (a + p[i]) % 65521;
      b = (b + a) % 65521;
    }
    return b << 16 | a;
  }
  sum = ~sum;
  uint32_t table[256];
  for (uint32_t i = 0; i < 256; ++i) {
    table[i] = i;
    for (int bit = 0; bit < 8; ++bit)
      table[i] = table[i] >> 1 ^ (table[i] & 1 ? 0xEDB88320u : 0);
  }
  for (size_t i = 0; i < size; ++i)
    sum = sum >> 8 ^ table[(sum ^ p[i]) & 0xFF];
  return ~sum;
}

void put_be32(std::string& out, uint32_t value) {
  for (int shift = 24; shift >= 0; shift -= 8)
    out.push_back(static_cast<char>(value >> shift));
}

// RGSS._checksum(bytes, sum, crc) -> the sum of the bytes after those `sum` is
// of; both as four bytes, the highest first (mruby-rpgxp/mrblib/zlib.rb).
mrb_value checksum_m(mrb_state* M, V) {
  const char *bytes, *start;
  mrb_int size, start_size;
  mrb_bool crc;
  mrb_get_args(M, "ssb", &bytes, &size, &start, &start_size, &crc);
  uint32_t sum = 0;
  for (mrb_int i = 0; i < start_size && i < 4; ++i)
    sum = sum << 8 | static_cast<uint8_t>(start[i]);
  std::string out;
  put_be32(out, zlib_checksum(bytes, static_cast<size_t>(size), sum, crc));
  return mrb_str_new(M, out.data(), out.size());
}

// RGSS._deflate(bytes, level) -> a zlib stream of them. The builds without an
// encoder only wrap them, which any zlib reads as well.
mrb_value deflate_m(mrb_state* M, V) {
  const char* bytes;
  mrb_int size, level;
  mrb_get_args(M, "si", &bytes, &size, &level);
#if !defined(PSP_BUILD) && !defined(MAIX_BUILD)
  const std::string out =
      rgss_deflate(bytes, static_cast<size_t>(size), static_cast<int>(level));
#else
  std::string out = "\x78\x01";
  mrb_int at = 0;
  do {
    const mrb_int part = std::min<mrb_int>(size - at, 0xFFFF);
    out.push_back(at + part == size ? 1 : 0);
    for (const mrb_int n : {part, part ^ 0xFFFF}) {
      out.push_back(static_cast<char>(n));
      out.push_back(static_cast<char>(n >> 8));
    }
    out.append(bytes + at, static_cast<size_t>(part));
    at += part;
  } while (at < size);
  put_be32(out, zlib_checksum(bytes, static_cast<size_t>(size), 1, false));
#endif
  return mrb_str_new(M, out.data(), out.size());
}

// RGSS._message_box(text, title, type) -> the number of the button the player
// chose, as MessageBox gives it, or nil where no box can be shown.
mrb_value message_box_m(mrb_state* M, mrb_value) {
  const char *text, *title;
  mrb_int type;
  mrb_get_args(M, "zzi", &text, &title, &type);
  const int answer = rgss_message_box(text, title, static_cast<int>(type));
  return answer > 0 ? mrb_fixnum_value(answer) : mrb_nil_value();
}

// RGSS._window(request, w, h): 0 sizes the program's window, 1 turns full
// screen on or off, 2 asks for the screen's size. [w, h], or nil where there
// is no window to ask.
static mrb_value window_m(mrb_state* M, mrb_value) {
  mrb_int request, w, h;
  mrb_get_args(M, "iii", &request, &w, &h);
  int size[2] = {static_cast<int>(w), static_cast<int>(h)};
  if (!rgss_window_request(static_cast<int>(request), &size[0], &size[1]))
    return mrb_nil_value();
  mrb_value out = mrb_ary_new_capa(M, 2);
  mrb_ary_push(M, out, mrb_fixnum_value(size[0]));
  mrb_ary_push(M, out, mrb_fixnum_value(size[1]));
  return out;
}
#endif

// Where a bridged log line was written: the Ruby file and line, or file =
// nullptr when the call stack cannot say.
struct ScriptLocation {
  const char* file;
  int line;
};

// True for a frame that only *carried* the message rather than writing it.
// RGSS::ErrorReport's tee (Tee#write / #puts / .record / .push, all of
// error_report.rb) sits between every logging site and this binding, and
// RGSS.warn_once / .warn_stub are the engine's own forwarders on top of it --
// stamping the log with any of them would just name the plumbing on every
// line, which is the same uselessness as naming log_bridge.cxx.
#if !(defined(RPGMAKER_MRBBC) && MRBBC_SOURCE_POSITIONS)
static bool log_forwarder_frame(mrb_state* M,
                                const mrb_callinfo* ci,
                                const char* file) {
  const char* base = file;
  for (const char* p = file; *p != '\0'; ++p) {
    if (*p == '/' || *p == '\\')
      base = p + 1;
  }
  if (std::strcmp(base, "error_report.rb") == 0)
    return true;
  if (ci->mid == 0)
    return false;
  const char* mid = mrb_sym_name(M, ci->mid);
  return mid != nullptr && (std::strcmp(mid, "warn_once") == 0 ||
                            std::strcmp(mid, "warn_stub") == 0);
}
#endif

// The script location the innermost non-forwarder Ruby frame is at. Walks the
// interpreter's call stack the way mruby's own backtrace does (see
// pack_backtrace in mruby's src/backtrace.c): each frame's proc carries the
// irep it runs, and the irep's debug info maps the frame's program counter to
// a file and line. Frames with no debug info are skipped rather than reported
// as unknown, so a build compiled without -g (or a C function in the middle of
// the stack) falls back to the next frame that can answer, and only a stack
// that can answer nowhere gives up.
static bool script_location(mrb_state* M, ScriptLocation* out) {
#if defined(RPGMAKER_MRBBC) && MRBBC_SOURCE_POSITIONS
  // mrbbc: the lowered frames' positions (mrbbc_lower --source-positions); the
  // forwarders are skipped by their file, as there are no method names to tell
  // warn_once and warn_stub by
  (void)M;
  const char* files[32];
  long lines[32];
  const long n = mrbbc_source_positions(files, lines, 32);
  for (long i = 0; i < n; ++i) {
    const char* base = files[i];
    for (const char* p = files[i]; *p != '\0'; ++p) {
      if (*p == '/' || *p == '\\')
        base = p + 1;
    }
    if (std::strcmp(base, "error_report.rb") == 0)
      continue;
    out->file = files[i];
    out->line = static_cast<int>(lines[i]);
    return true;
  }
  out->file = nullptr;
  out->line = 0;
  return false;
#else
  for (const mrb_callinfo* ci = M->c->ci; ci >= M->c->cibase; --ci) {
    const struct RProc* proc = ci->proc;
    if (proc == nullptr || MRB_PROC_CFUNC_P(proc))
      continue;
    const mrb_irep* irep = proc->body.irep;
    if (irep == nullptr || ci->pc == nullptr)
      continue;
    // ci->pc is the *next* instruction to run, so the call being made is the
    // one before it -- the same -1 mruby's backtrace applies.
    const uint32_t idx = static_cast<uint32_t>(ci->pc - 1 - irep->iseq);
    int32_t line = -1;
    const char* file = nullptr;
    if (!mrb_debug_get_position(M, irep, idx, &line, &file))
      continue;
    if (file == nullptr || line < 0)
      continue;
    if (log_forwarder_frame(M, ci, file))
      continue;
    out->file = file;
    out->line = static_cast<int>(line);
    return true;
  }
  out->file = nullptr;
  out->line = 0;
  return false;
#endif
}

// RGSS.__log_bridge_write(line) -- called by RGSS::ErrorReport.push
// (mruby-rgss/mrblib/error_report.rb) for every $stderr line it buffers. See
// include/terminal.hxx's "Stderr log bridge" section.
//
// The line is forwarded together with the script location it was written at,
// so the engine's log names the script that logged ("Scene_Map:120") instead
// of stamping every bridged line with this bridge's own C++ call site. Returns
// that location as "file:line", or nil when the stack could not say -- what
// RGSS::ErrorReport.last_location exposes, and what the mrbtest build (which
// installs no hook, so nothing else about the forward is observable) checks.
static mrb_value log_bridge_write_m(mrb_state* M, mrb_value) {
  const char* msg;
  mrb_int len;
  mrb_get_args(M, "s", &msg, &len);
  ScriptLocation loc = {nullptr, 0};
  script_location(M, &loc);
  log_bridge_write(msg, static_cast<size_t>(len), loc.file, loc.line);
  if (loc.file == nullptr)
    return mrb_nil_value();
  return mrb_format(M, "%s:%d", loc.file, loc.line);
}

// RGSS.window_title = "..." -- the running game's own title, set by each
// maker's boot once its database says what the game is called (see
// include/terminal.hxx's "Window title bridge" section). nil clears it back to
// the empty string rather than raising: a project with no title of its own is
// a normal state, not an error.
static mrb_value window_title_set_m_native_body(mrb_state* M,
                                                mrb_value,
                                                mrb_value title) {
  if (mrb_nil_p(title)) {
    window_title_set("");
    return mrb_nil_value();
  }
  const mrb_value str = mrb_obj_as_string(M, title);
  window_title_set(mrb_str_to_cstr(M, str));
  return title;
}

static mrb_value window_title_set_m(mrb_state* M, mrb_value self) {
  mrb_value title = mrb_nil_value();
  mrb_get_args(M, "o", &title);
  return window_title_set_m_native_body(M, self, title);
}

// RGSS.window_title -- the last title set, or nil when none was. Reads the
// gem's own record rather than the window, so it answers under every backend.
static mrb_value window_title_get_m(mrb_state* M, mrb_value) {
  const std::string& title = window_title_get();
  return title.empty() ? mrb_nil_value()
                       : mrb_str_new(M, title.data(), title.size());
}

// RGSS.video_*: a video file's frames into a Bitmap, through the decoder the
// executable installed (include/rgss_video.hxx). Without one -- every build but
// the desktop program with FFmpeg -- video_open answers nil.
static RgssVideoBackend g_video = {};

extern "C" void rgss_video_install_backend(const RgssVideoBackend* backend) {
  g_video = backend ? *backend : RgssVideoBackend{};
}

// RGSS.video_open(path) -> [handle, width, height, frames per 1000 seconds],
// or nil.
static mrb_value video_open_m(mrb_state* M, mrb_value) {
  const char* path;
  mrb_get_args(M, "z", &path);
  if (g_video.open == nullptr)
    return mrb_nil_value();
  int w = 0, h = 0, fps = 0;
  const int handle = g_video.open(path, &w, &h, &fps);
  if (handle <= 0)
    return mrb_nil_value();
  mrb_value out = mrb_ary_new_capa(M, 4);
  mrb_ary_push(M, out, mrb_fixnum_value(handle));
  mrb_ary_push(M, out, mrb_fixnum_value(w));
  mrb_ary_push(M, out, mrb_fixnum_value(h));
  mrb_ary_push(M, out, mrb_fixnum_value(fps));
  return out;
}

// RGSS.video_frame(handle, bitmap, mask = nil) -> true when the next frame was
// drawn over the whole bitmap, false once the video has ended. mask gives the
// frame its alpha from a second picture's red: another video's handle, or true
// when the mask is the right half of this video's own frames.
static mrb_value video_frame_m(mrb_state* M, mrb_value) {
  mrb_int handle;
  mrb_value bitmap;
  mrb_value mask = mrb_nil_value();
  mrb_get_args(M, "io|o", &handle, &bitmap, &mask);
  int w = 0, h = 0;
  uint8_t* px = rgss::bitmap_pixels(M, bitmap, &w, &h);
  if (g_video.frame == nullptr || px == nullptr || w <= 0 || h <= 0)
    return mrb_false_value();
  static std::vector<uint8_t> scratch;
  const size_t count = static_cast<size_t>(w) * static_cast<size_t>(h);
  if (mrb_true_p(mask)) {
    // Both halves in one decode, at twice the width.
    scratch.resize(count * 8);
    if (g_video.frame(static_cast<int>(handle), scratch.data(), w * 2, h) == 0)
      return mrb_false_value();
    for (int y = 0; y < h; ++y) {
      const uint8_t* row = scratch.data() + static_cast<size_t>(y) * w * 8;
      uint8_t* out = px + static_cast<size_t>(y) * w * 4;
      for (int x = 0; x < w; ++x) {
        out[x * 4 + 0] = row[x * 4 + 0];
        out[x * 4 + 1] = row[x * 4 + 1];
        out[x * 4 + 2] = row[x * 4 + 2];
        out[x * 4 + 3] = row[(w + x) * 4 + 2];
      }
    }
  } else {
    if (g_video.frame(static_cast<int>(handle), px, w, h) == 0)
      return mrb_false_value();
    if (mrb_integer_p(mask)) {
      scratch.resize(count * 4);
      // A mask that ended before the picture leaves its last alpha in place.
      if (g_video.frame(static_cast<int>(mrb_integer(mask)), scratch.data(), w,
                        h) != 0) {
        for (size_t i = 0; i < count; ++i)
          px[i * 4 + 3] = scratch[i * 4 + 2];
      }
    }
  }
  rgss::bitmap_mark_dirty(M, bitmap);
  return mrb_true_value();
}

// RGSS.video_rewind(handle) -> whether the video is back at its first frame.
static mrb_value video_rewind_m(mrb_state* M, mrb_value) {
  mrb_int handle;
  mrb_get_args(M, "i", &handle);
  return mrb_bool_value(g_video.rewind != nullptr &&
                        g_video.rewind(static_cast<int>(handle)) != 0);
}

// RGSS.video_audio(path, wav_path) -> whether the video's sound was written
// to wav_path.
static mrb_value video_audio_m(mrb_state* M, mrb_value) {
  const char* path;
  const char* wav;
  mrb_get_args(M, "zz", &path, &wav);
  return mrb_bool_value(g_video.audio != nullptr &&
                        g_video.audio(path, wav) != 0);
}

// RGSS.video_close(handle)
static mrb_value video_close_m(mrb_state* M, mrb_value) {
  mrb_int handle;
  mrb_get_args(M, "i", &handle);
  if (g_video.close != nullptr)
    g_video.close(static_cast<int>(handle));
  return mrb_nil_value();
}

#if defined(WIO_TERMINAL)
// RGSS::Tilemap / RGSS::Window on wio: fail loudly rather than
// hand back an object that never draws.
static mrb_value not_compiled_init(mrb_state* M, mrb_value self) {
  mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NotImplementedError)),
             "%C is not compiled into the Wio Terminal build (ADR 0220)",
             mrb_obj_class(M, self));
  return self;
}
#endif

static mrb_value table_dim_native_body(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Table>::get(M, self).dim);
}

static mrb_value table_zsize_native_body(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Table>::get(M, self).zsize);
}

static mrb_value table_ysize_native_body(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Table>::get(M, self).ysize);
}

static mrb_value table_xsize_native_body(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(DataType<Table>::get(M, self).xsize);
}

// BEGIN native-binding-split (ADR 0263, generated)
namespace rgss {

[[maybe_unused]] static mrb_value native_split_compiled_out(mrb_state* M,
                                                            mrb_value self) {
  mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NotImplementedError)),
             "%C is not compiled into this build (ADR 0263)",
             mrb_obj_class(M, self));
  return self;
}

mrb_value bmp_begin_load_direct(mrb_state* M, mrb_value self) {
  return bmp_begin_load(M, self);
}

#if !defined(WIO_TERMINAL)
mrb_value bmp_blur_direct(mrb_state* M, mrb_value self) {
  return bmp_blur(M, self);
}
#else
mrb_value bmp_blur_direct(mrb_state* M, mrb_value self) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value bmp_decoder_ran_direct(mrb_state* M, mrb_value self) {
  return bmp_decoder_ran(M, self);
}

mrb_value bmp_init_size_direct(mrb_state* M,
                               mrb_value self,
                               mrb_int w,
                               mrb_int h) {
  return bmp_init_size_native_body(M, self, w, h);
}

mrb_value bmp_load_error_direct(mrb_state* M, mrb_value self) {
  return bmp_load_error(M, self);
}

#if !defined(WIO_TERMINAL)
mrb_value bmp_s_pixel_bytes_direct(mrb_state* M, mrb_value self) {
  return bmp_s_pixel_bytes(M, self);
}
#else
mrb_value bmp_s_pixel_bytes_direct(mrb_state* M, mrb_value self) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value bmp_stbi_error_direct(mrb_state* M, mrb_value self) {
  return bmp_stbi_error(M, self);
}

mrb_value bmp_text_size_direct(mrb_state* M,
                               mrb_value self,
                               const char* s,
                               mrb_int len) {
  return bmp_text_size_native_body(M, self, s, len);
}

mrb_value color_dump_direct(mrb_state* M, mrb_value self) {
  return color_dump(M, self);
}

mrb_value color_eq_direct(mrb_state* M, mrb_value self, mrb_value o) {
  return color_eq_native_body(M, self, o);
}

mrb_value color_load_direct(mrb_state* M,
                            mrb_value self,
                            const char* p,
                            mrb_int len) {
  return color_load_native_body(M, self, p, len);
}

mrb_value color_to_s_direct(mrb_state* M, mrb_value self) {
  return color_to_s(M, self);
}

mrb_value default_font_path_m_direct(mrb_state* M, mrb_value self) {
  return default_font_path_m(M, self);
}

#if !defined(WIO_TERMINAL)
mrb_value gfx_frame_reset_direct(mrb_state* M, mrb_value self) {
  return gfx_frame_reset(M, self);
}
#else
mrb_value gfx_frame_reset_direct(mrb_state* M, mrb_value self) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value gfx_snap_to_bitmap_direct(mrb_state* M, mrb_value self) {
  return gfx_snap_to_bitmap(M, self);
}

mrb_value input_push_direct(mrb_state* M,
                            mrb_value self,
                            mrb_int key,
                            mrb_bool press) {
  return input_push_native_body(M, self, key, press);
}

mrb_value mouse_pressed_m_direct(mrb_state* M, mrb_value self) {
  return mouse_pressed_m(M, self);
}

mrb_value mouse_x_m_direct(mrb_state* M, mrb_value self) {
  return mouse_x_m(M, self);
}

mrb_value mouse_y_m_direct(mrb_state* M, mrb_value self) {
  return mouse_y_m(M, self);
}

#if !defined(WIO_TERMINAL)
mrb_value plane_set_bmp_direct(mrb_state* M, mrb_value self, mrb_value bmp) {
  return plane_set_bmp_native_body(M, self, bmp);
}
#else
mrb_value plane_set_bmp_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value plane_set_ox_direct(mrb_state* M, mrb_value self, mrb_int ox) {
  return plane_set_ox_native_body(M, self, ox);
}
#else
mrb_value plane_set_ox_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value plane_set_oy_direct(mrb_state* M, mrb_value self, mrb_int oy) {
  return plane_set_oy_native_body(M, self, oy);
}
#else
mrb_value plane_set_oy_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value plane_set_tone_direct(mrb_state* M, mrb_value self, mrb_value v) {
  return plane_set_tone_native_body(M, self, v);
}
#else
mrb_value plane_set_tone_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value rect_dump_direct(mrb_state* M, mrb_value self) {
  return rect_dump_native_body(M, self);
}

mrb_value rect_empty_direct(mrb_state* M, mrb_value self) {
  return rect_empty_native_body(M, self);
}

mrb_value rect_eq_direct(mrb_state* M, mrb_value self, mrb_value o) {
  return rect_eq_native_body(M, self, o);
}

mrb_value rect_s_load_direct(mrb_state* M,
                             mrb_value self,
                             const char* p,
                             mrb_int len) {
  return rect_s_load_native_body(M, self, p, len);
}

mrb_value rect_to_s_direct(mrb_state* M, mrb_value self) {
  return rect_to_s_native_body(M, self);
}

mrb_value spr_set_blend_type_direct(mrb_state* M, mrb_value self, mrb_int t) {
  return spr_set_blend_type_native_body(M, self, t);
}

mrb_value spr_set_bush_depth_direct(mrb_state* M, mrb_value self, mrb_int d) {
  return spr_set_bush_depth_native_body(M, self, d);
}

mrb_value spr_set_mirror_direct(mrb_state* M, mrb_value self, mrb_bool m) {
  return spr_set_mirror_native_body(M, self, m);
}

mrb_value spr_set_opacity_direct(mrb_state* M, mrb_value self, mrb_int opa) {
  return spr_set_opacity_native_body(M, self, opa);
}

mrb_value spr_set_src_rect_direct(mrb_state* M, mrb_value self, mrb_value v) {
  return spr_set_src_rect_native_body(M, self, v);
}

mrb_value spr_set_tone_direct(mrb_state* M, mrb_value self, mrb_value v) {
  return spr_set_tone_native_body(M, self, v);
}

mrb_value table_dim_direct(mrb_state* M, mrb_value self) {
  return table_dim_native_body(M, self);
}

mrb_value table_dump_direct(mrb_state* M, mrb_value self) {
  return table_dump(M, self);
}

mrb_value table_load_direct(mrb_state* M,
                            mrb_value self,
                            const char* p,
                            mrb_int len) {
  return table_load_native_body(M, self, p, len);
}

mrb_value table_xsize_direct(mrb_state* M, mrb_value self) {
  return table_xsize_native_body(M, self);
}

mrb_value table_ysize_direct(mrb_state* M, mrb_value self) {
  return table_ysize_native_body(M, self);
}

mrb_value table_zsize_direct(mrb_state* M, mrb_value self) {
  return table_zsize_native_body(M, self);
}

#if !defined(WIO_TERMINAL)
mrb_value tilemap_bitmaps_direct(mrb_state* M, mrb_value self) {
  return tilemap_bitmaps(M, self);
}
#else
mrb_value tilemap_bitmaps_direct(mrb_state* M, mrb_value self) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_flags_direct(mrb_state* M, mrb_value self, mrb_value v) {
  return tilemap_set_flags_native_body(M, self, v);
}
#else
mrb_value tilemap_set_flags_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_map_data_direct(mrb_state* M,
                                      mrb_value self,
                                      mrb_value v) {
  return tilemap_set_map_data_native_body(M, self, v);
}
#else
mrb_value tilemap_set_map_data_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_ox_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return tilemap_set_ox_native_body(M, self, v);
}
#else
mrb_value tilemap_set_ox_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_oy_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return tilemap_set_oy_native_body(M, self, v);
}
#else
mrb_value tilemap_set_oy_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_priorities_direct(mrb_state* M,
                                        mrb_value self,
                                        mrb_value v) {
  return tilemap_set_priorities_native_body(M, self, v);
}
#else
mrb_value tilemap_set_priorities_direct(mrb_state* M,
                                        mrb_value self,
                                        mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_set_tileset_direct(mrb_state* M,
                                     mrb_value self,
                                     mrb_value v) {
  return tilemap_set_tileset_native_body(M, self, v);
}
#else
mrb_value tilemap_set_tileset_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value tilemap_update_direct(mrb_state* M, mrb_value self) {
  return tilemap_update(M, self);
}
#else
mrb_value tilemap_update_direct(mrb_state* M, mrb_value self) {
  return native_split_compiled_out(M, self);
}
#endif

#if (!defined(WIO_TERMINAL)) && (!defined(WIO_TERMINAL))
mrb_value tilemap_vx_table_leg_quads_direct(mrb_state* M,
                                            mrb_value self,
                                            mrb_int tile_id) {
  return tilemap_vx_table_leg_quads_native_body(M, self, tile_id);
}
#else
mrb_value tilemap_vx_table_leg_quads_direct(mrb_state* M,
                                            mrb_value self,
                                            mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value tone_dump_direct(mrb_state* M, mrb_value self) {
  return tone_dump(M, self);
}

mrb_value tone_eq_direct(mrb_state* M, mrb_value self, mrb_value o) {
  return tone_eq_native_body(M, self, o);
}

mrb_value tone_load_direct(mrb_state* M,
                           mrb_value self,
                           const char* p,
                           mrb_int len) {
  return tone_load_native_body(M, self, p, len);
}

mrb_value tone_to_s_direct(mrb_state* M, mrb_value self) {
  return tone_to_s(M, self);
}

mrb_value vp_ox_direct(mrb_state* M, mrb_value self) {
  return vp_ox(M, self);
}

mrb_value vp_oy_direct(mrb_state* M, mrb_value self) {
  return vp_oy(M, self);
}

mrb_value vp_set_ox_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return vp_set_ox_native_body(M, self, v);
}

mrb_value vp_set_oy_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return vp_set_oy_native_body(M, self, v);
}

mrb_value vp_set_rect_direct(mrb_state* M, mrb_value self, mrb_value rv) {
  return vp_set_rect_native_body(M, self, rv);
}

mrb_value vp_set_tone_direct(mrb_state* M, mrb_value self, mrb_value t) {
  return vp_set_tone_native_body(M, self, t);
}

#if !defined(WIO_TERMINAL)
mrb_value window_set_back_opacity_direct(mrb_state* M,
                                         mrb_value self,
                                         mrb_int v) {
  return window_set_back_opacity_native_body(M, self, v);
}
#else
mrb_value window_set_back_opacity_direct(mrb_state* M,
                                         mrb_value self,
                                         mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_contents_opacity_direct(mrb_state* M,
                                             mrb_value self,
                                             mrb_int v) {
  return window_set_contents_opacity_native_body(M, self, v);
}
#else
mrb_value window_set_contents_opacity_direct(mrb_state* M,
                                             mrb_value self,
                                             mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_opacity_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return window_set_opacity_native_body(M, self, v);
}
#else
mrb_value window_set_opacity_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_openness_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return window_set_openness_native_body(M, self, v);
}
#else
mrb_value window_set_openness_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_ox_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return window_set_ox_native_body(M, self, v);
}
#else
mrb_value window_set_ox_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_oy_direct(mrb_state* M, mrb_value self, mrb_int v) {
  return window_set_oy_native_body(M, self, v);
}
#else
mrb_value window_set_oy_direct(mrb_state* M, mrb_value self, mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_stretch_direct(mrb_state* M, mrb_value self, mrb_bool v) {
  return window_set_stretch_native_body(M, self, v);
}
#else
mrb_value window_set_stretch_direct(mrb_state* M, mrb_value self, mrb_bool) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_tone_direct(mrb_state* M, mrb_value self, mrb_value t) {
  return window_set_tone_native_body(M, self, t);
}
#else
mrb_value window_set_tone_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

#if !defined(WIO_TERMINAL)
mrb_value window_set_viewport_direct(mrb_state* M,
                                     mrb_value self,
                                     mrb_value vp) {
  return window_set_viewport_native_body(M, self, vp);
}
#else
mrb_value window_set_viewport_direct(mrb_state* M, mrb_value self, mrb_value) {
  return native_split_compiled_out(M, self);
}
#endif

mrb_value window_title_get_m_direct(mrb_state* M, mrb_value self) {
  return window_title_get_m(M, self);
}

mrb_value window_title_set_m_direct(mrb_state* M,
                                    mrb_value self,
                                    mrb_value title) {
  return window_title_set_m_native_body(M, self, title);
}

#if !defined(WIO_TERMINAL)
mrb_value zlib_inflate_direct(mrb_state* M,
                              mrb_value self,
                              const char* ptr,
                              mrb_int len) {
  return zlib_inflate_native_body(M, self, ptr, len);
}
#else
mrb_value zlib_inflate_direct(mrb_state* M,
                              mrb_value self,
                              const char*,
                              mrb_int) {
  return native_split_compiled_out(M, self);
}
#endif

}  // namespace rgss
// END native-binding-split

#ifdef MRB_VM_FREE
// Closed (VM-free) build: Class.new has no engine caller. Warn on each call to
// measure whether anything reaches it, then run the original.
static mrb_func_t class_new_orig;
static mrb_value class_new_warn(mrb_state* M, mrb_value self) {
  fprintf(stderr,
          "[RGSS] warning: Class.new called at runtime in the closed build\n");
  return class_new_orig(M, self);
}
#endif

// Array#_rgss_native_sort! is the core sort! as it stands before mrblib
// installs the comparator-normalizing wrapper. A row calling the captured C
// function is what the alias of that C method copied: same function, same
// receiver and block, no heap method entry.
static mrb_func_t native_sort_orig;
static mrb_value native_sort_bang(mrb_state* M, mrb_value self) {
  return native_sort_orig(M, self);
}

extern "C" void mrb_mruby_rgss_gem_init(mrb_state* M) {
  g_pixel_mrb = M;
  // mruby cross builds (wasm/android/...) define no RUBY_PLATFORM; expose the
  // compile-time host so Ren'Py's renpy.emscripten/android/... booleans
  // resolve.
  mrb_define_const(M, M->object_class, "RUBY_PLATFORM",
                   mrb_str_new_cstr(M,
#if defined(__EMSCRIPTEN__)
                                    "emscripten"
#elif defined(__ANDROID__)
                                    "android"
#elif defined(_WIN32)
                                    "windows"
#elif defined(__APPLE__)
                                    "macintosh"
#else
                                    "linux"
#endif
                                    ));
  g_pixel_gc_base = pixel_bytes_live();
  mrb_method_t sort_bang =
      mrb_method_search(M, M->array_class, MRB_SYM_B(sort));
  if (!MRB_METHOD_FUNC_P(sort_bang)) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(RuntimeError)),
              "Array#sort! is not a C function");
  }
  native_sort_orig = MRB_METHOD_FUNC(sort_bang);
#define MRB_MT_CLASS Array
  static const mrb_mt_entry array_methods[] = {
      MRB_MT_ENTRY(native_sort_bang, MRB_SYM_B(_rgss_native_sort),
                   MRB_ARGS_NONE())  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, M->array_class, array_methods);
#ifdef MRB_VM_FREE
  // The metaclass of Class holds the core Class.new. A singleton-class call
  // here would mark this file a singleton maker
  // (ClosedWorld::NATIVE_SINGLETON).
  mrb_method_t class_new =
      mrb_method_search(M, M->class_class->c, MRB_SYM(new));
  if (MRB_METHOD_FUNC_P(class_new)) {
    class_new_orig = MRB_METHOD_FUNC(class_new);
    // A run-time registration, not a row: the closed world's owner map reads
    // this call as Class.singleton#new, and a ROM table installed into the
    // metaclass names no class it can resolve.
    mrb_define_class_method(M, M->class_class, "new", class_new_warn,
                            MRB_ARGS_ANY());
  }
#endif
  RClass* m = mrb_define_module(M, "RGSS");
#define MRB_MT_CLASS RGSS_singleton
  static const mrb_mt_entry m_module_functions[] = {
      MRB_MT_ENTRY(to_nfd, MRB_SYM(to_nfd), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(default_font_path_m, MRB_SYM(default_font_path),
                   MRB_ARGS_NONE())  //
#if !defined(WIO_TERMINAL)           // unused on wio
      MRB_MT_ENTRY(zlib_inflate, MRB_SYM(zlib_inflate), MRB_ARGS_REQ(1))  //
#endif  // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(mouse_x_m, MRB_SYM(mouse_x), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(mouse_y_m, MRB_SYM(mouse_y), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(mouse_pressed_m, MRB_SYM_Q(mouse_pressed),
                   MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(log_bridge_write_m, MRB_SYM(__log_bridge_write),
                   MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_title_set_m, MRB_SYM_E(window_title),
                   MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_title_get_m, MRB_SYM(window_title),
                   MRB_ARGS_NONE())                                          //
      MRB_MT_ENTRY(video_open_m, MRB_SYM(video_open), MRB_ARGS_REQ(1))       //
      MRB_MT_ENTRY(video_frame_m, MRB_SYM(video_frame), MRB_ARGS_ARG(2, 1))  //
      MRB_MT_ENTRY(video_rewind_m, MRB_SYM(video_rewind),
                   MRB_ARGS_REQ(1))                                       //
      MRB_MT_ENTRY(video_audio_m, MRB_SYM(video_audio), MRB_ARGS_REQ(2))  //
      MRB_MT_ENTRY(video_close_m, MRB_SYM(video_close), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(m)),
                  m_module_functions);
#define MRB_MT_CLASS RGSS
  static const mrb_mt_entry m_module_functions_private[] = {
      MRB_MT_ENTRY(to_nfd, MRB_SYM(to_nfd),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(default_font_path_m, MRB_SYM(default_font_path),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)                            // unused on wio
      MRB_MT_ENTRY(zlib_inflate, MRB_SYM(zlib_inflate),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(mouse_x_m, MRB_SYM(mouse_x),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(mouse_y_m, MRB_SYM(mouse_y),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(mouse_pressed_m, MRB_SYM_Q(mouse_pressed),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(log_bridge_write_m, MRB_SYM(__log_bridge_write),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(window_title_set_m, MRB_SYM_E(window_title),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(window_title_get_m, MRB_SYM(window_title),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(video_open_m, MRB_SYM(video_open),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(video_frame_m, MRB_SYM(video_frame),
                   MRB_ARGS_ARG(2, 1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(video_rewind_m, MRB_SYM(video_rewind),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(video_audio_m, MRB_SYM(video_audio),
                   MRB_ARGS_REQ(2) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(video_close_m, MRB_SYM(video_close),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, m, m_module_functions_private);

  mrb_const_set(M, mrb_obj_value(m), mrb_intern_lit(M, "_game_start"),
                mrb_fixnum_value(gfx::tick_ms()));
  mrb_const_set(M, mrb_obj_value(m), mrb_intern_lit(M, "_zobjs"),
                mrb_ary_new(M));

  RClass* vp = mrb_define_class_under(M, m, "Viewport", M->object_class);
  MRB_SET_INSTANCE_TT(vp, MRB_TT_DATA);
  g_native_viewport_class = vp;
#define MRB_MT_CLASS RGSS__Viewport
  static const mrb_mt_entry vp_methods[] = {
      MRB_MT_ENTRY(vp_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(4) | MRB_MT_PRIVATE)                      //
      MRB_MT_ENTRY(vp_rect, MRB_SYM(rect), MRB_ARGS_NONE())               //
      MRB_MT_ENTRY(vp_set_rect, MRB_SYM_E(rect), MRB_ARGS_REQ(1))         //
      MRB_MT_ENTRY(vp_ox, MRB_SYM(ox), MRB_ARGS_NONE())                   //
      MRB_MT_ENTRY(vp_oy, MRB_SYM(oy), MRB_ARGS_NONE())                   //
      MRB_MT_ENTRY(vp_set_ox, MRB_SYM_E(ox), MRB_ARGS_REQ(1))             //
      MRB_MT_ENTRY(vp_set_oy, MRB_SYM_E(oy), MRB_ARGS_REQ(1))             //
      MRB_MT_ENTRY(obj_set_z, MRB_SYM_E(z), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(obj_visible, MRB_SYM(visible), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_set_visible, MRB_SYM_E(visible), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(vp_update, MRB_SYM(update), MRB_ARGS_NONE())           //
      // RGSS2/RGSS3 do every screen effect through the viewport: a flat colour
      // over everything it draws, and a timed flash. See vp_refresh_overlay.
      MRB_MT_ENTRY(vp_color, MRB_SYM(color), MRB_ARGS_NONE())           //
      MRB_MT_ENTRY(vp_set_color, MRB_SYM_E(color), MRB_ARGS_REQ(1))     //
      MRB_MT_ENTRY(vp_tone, MRB_SYM(tone), MRB_ARGS_NONE())             //
      MRB_MT_ENTRY(vp_set_tone, MRB_SYM_E(tone), MRB_ARGS_REQ(1))       //
      MRB_MT_ENTRY(vp_flash, MRB_SYM(flash), MRB_ARGS_REQ(2))           //
      MRB_MT_ENTRY(obj_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, vp, vp_methods);

  RClass* spr = mrb_define_class_under(M, m, "Sprite", M->object_class);
  MRB_SET_INSTANCE_TT(spr, MRB_TT_DATA);
  g_native_sprite_class = spr;
#define MRB_MT_CLASS RGSS__Sprite
  static const mrb_mt_entry spr_methods[] = {
      MRB_MT_ENTRY(spr_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(1) | MRB_MT_PRIVATE)                        //
      MRB_MT_ENTRY(spr_set_bmp, MRB_SYM_E(bitmap), MRB_ARGS_REQ(1))         //
      MRB_MT_ENTRY(obj_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())          //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(obj_set_x, MRB_SYM_E(x), MRB_ARGS_REQ(1))                //
      MRB_MT_ENTRY(obj_set_y, MRB_SYM_E(y), MRB_ARGS_REQ(1))                //
      MRB_MT_ENTRY(spr_set_ox, MRB_SYM_E(ox), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(spr_set_oy, MRB_SYM_E(oy), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(obj_set_z, MRB_SYM_E(z), MRB_ARGS_REQ(1))                //
      MRB_MT_ENTRY(obj_visible, MRB_SYM(visible), MRB_ARGS_NONE())          //
      MRB_MT_ENTRY(obj_set_visible, MRB_SYM_E(visible), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(spr_set_opacity, MRB_SYM_E(opacity), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(spr_set_zoom_x, MRB_SYM_E(zoom_x), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(spr_set_zoom_y, MRB_SYM_E(zoom_y), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(spr_set_angle, MRB_SYM_E(angle), MRB_ARGS_REQ(1))        //
      MRB_MT_ENTRY(spr_set_mirror, MRB_SYM_E(mirror), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(spr_set_tone, MRB_SYM_E(tone), MRB_ARGS_REQ(1))          //
      MRB_MT_ENTRY(spr_set_color, MRB_SYM_E(color), MRB_ARGS_REQ(1))        //
      MRB_MT_ENTRY(spr_set_src_rect, MRB_SYM_E(src_rect), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(spr_update, MRB_SYM(update), MRB_ARGS_NONE())            //
      MRB_MT_ENTRY(spr_set_blend_type, MRB_SYM_E(blend_type),
                   MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(spr_set_bush_depth, MRB_SYM_E(bush_depth),
                   MRB_ARGS_REQ(1))                                        //
      MRB_MT_ENTRY(spr_flash, MRB_SYM(flash), MRB_ARGS_REQ(2))             //
      MRB_MT_ENTRY(spr_set_nearest, MRB_SYM_E(_nearest), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, spr, spr_methods);

#if !defined(WIO_TERMINAL)  // Plane: never instantiated by wio's Ruby
  RClass* plane = mrb_define_class_under(M, m, "Plane", M->object_class);
  g_native_plane_class = plane;
  MRB_SET_INSTANCE_TT(plane, MRB_TT_DATA);
#define MRB_MT_CLASS RGSS__Plane
  static const mrb_mt_entry plane_methods[] = {
      MRB_MT_ENTRY(plane_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(1) | MRB_MT_PRIVATE)                      //
      MRB_MT_ENTRY(plane_set_bmp, MRB_SYM_E(bitmap), MRB_ARGS_REQ(1))     //
      MRB_MT_ENTRY(plane_set_ox, MRB_SYM_E(ox), MRB_ARGS_REQ(1))          //
      MRB_MT_ENTRY(plane_set_oy, MRB_SYM_E(oy), MRB_ARGS_REQ(1))          //
      MRB_MT_ENTRY(spr_set_opacity, MRB_SYM_E(opacity), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(plane_set_tone, MRB_SYM_E(tone), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(plane_set_color, MRB_SYM_E(color), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(plane_set_zoom_x, MRB_SYM_E(zoom_x), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(plane_set_zoom_y, MRB_SYM_E(zoom_y), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(spr_set_blend_type, MRB_SYM_E(blend_type),
                   MRB_ARGS_REQ(1))                                       //
      MRB_MT_ENTRY(obj_set_z, MRB_SYM_E(z), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(obj_visible, MRB_SYM(visible), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_set_visible, MRB_SYM_E(visible), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(obj_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())    //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, plane, plane_methods);
#endif  // !defined(WIO_TERMINAL)

#if defined(WIO_TERMINAL)  // Tilemap is not compiled on wio
  {
    RClass* tilemap = mrb_define_class_under(M, m, "Tilemap", M->object_class);
#define MRB_MT_CLASS RGSS__Tilemap
    static const mrb_mt_entry tilemap_methods[] = {
        MRB_MT_ENTRY(not_compiled_init, MRB_SYM(initialize),
                     MRB_ARGS_ANY() | MRB_MT_PRIVATE)  //
    };
#undef MRB_MT_CLASS
    MRB_MT_INIT_ROM(M, tilemap, tilemap_methods);
    RClass* window = mrb_define_class_under(M, m, "Window", M->object_class);
#define MRB_MT_CLASS RGSS__Window
    static const mrb_mt_entry window_methods[] = {
        MRB_MT_ENTRY(not_compiled_init, MRB_SYM(initialize),
                     MRB_ARGS_ANY() | MRB_MT_PRIVATE)  //
    };
#undef MRB_MT_CLASS
    MRB_MT_INIT_ROM(M, window, window_methods);
  }
#else
  RClass* tilemap = mrb_define_class_under(M, m, "Tilemap", M->object_class);
  g_native_tilemap_class = tilemap;
  MRB_SET_INSTANCE_TT(tilemap, MRB_TT_DATA);
#define MRB_MT_CLASS RGSS__Tilemap
  static const mrb_mt_entry tilemap_methods[] = {
      MRB_MT_ENTRY(tilemap_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(1) | MRB_MT_PRIVATE)                          //
      MRB_MT_ENTRY(tilemap_set_tileset, MRB_SYM_E(tileset), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(tilemap_set_map_data, MRB_SYM_E(map_data),
                   MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(tilemap_set_priorities, MRB_SYM_E(priorities),
                   MRB_ARGS_REQ(1))  //
      // RGSS2 / RGSS3 (VX, VX Ace): nine sheets addressed by index plus the
      // tileset flags table, in place of XP's single tileset + autotiles +
      // priorities.
      MRB_MT_ENTRY(tilemap_bitmaps, MRB_SYM(bitmaps), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(tilemap_set_flags, MRB_SYM_E(flags), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(tilemap_set_ox, MRB_SYM_E(ox), MRB_ARGS_REQ(1))            //
      MRB_MT_ENTRY(tilemap_set_oy, MRB_SYM_E(oy), MRB_ARGS_REQ(1))            //
      MRB_MT_ENTRY(tilemap_update, MRB_SYM(update), MRB_ARGS_NONE())          //
      MRB_MT_ENTRY(tilemap_set_z, MRB_SYM_E(z), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(obj_visible, MRB_SYM(visible), MRB_ARGS_NONE())            //
      MRB_MT_ENTRY(tilemap_set_visible, MRB_SYM_E(visible), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(tilemap_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())        //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, tilemap, tilemap_methods);
#define MRB_MT_CLASS RGSS__Tilemap_singleton
  static const mrb_mt_entry tilemap_class_methods[] = {
#if !defined(WIO_TERMINAL)  // VX-only tilemap rendering; wio ships no
                            // mruby-rpgvx
      MRB_MT_ENTRY(tilemap_vx_tile_quads, MRB_SYM(vx_tile_quads),
                   MRB_ARGS_ARG(1, 2))  //
      MRB_MT_ENTRY(tilemap_vx_table_leg_quads, MRB_SYM(vx_table_leg_quads),
                   MRB_ARGS_REQ(1))  //
#endif                      // !defined(WIO_TERMINAL)
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(tilemap)),
                  tilemap_class_methods);

  RClass* window = mrb_define_class_under(M, m, "Window", M->object_class);
  MRB_SET_INSTANCE_TT(window, MRB_TT_DATA);
  g_native_window_class = window;
#define MRB_MT_CLASS RGSS__Window
  static const mrb_mt_entry window_methods[] = {
      MRB_MT_ENTRY(window_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(1) | MRB_MT_PRIVATE)  //
      // The Ruby initializer delegates the RGSS1 viewport form here: the
      // alias of initialize, private as initialize is.
      MRB_MT_ENTRY(window_init, MRB_SYM(_rgss1_initialize),
                   MRB_ARGS_OPT(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(window_set_contents, MRB_SYM_E(contents),
                   MRB_ARGS_REQ(1))                                        //
      MRB_MT_ENTRY(obj_set_x, MRB_SYM_E(x), MRB_ARGS_REQ(1))               //
      MRB_MT_ENTRY(obj_set_y, MRB_SYM_E(y), MRB_ARGS_REQ(1))               //
      MRB_MT_ENTRY(window_set_width, MRB_SYM_E(width), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(window_set_height, MRB_SYM_E(height), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_set_ox, MRB_SYM_E(ox), MRB_ARGS_REQ(1))          //
      MRB_MT_ENTRY(window_set_oy, MRB_SYM_E(oy), MRB_ARGS_REQ(1))          //
      MRB_MT_ENTRY(window_set_contents_opacity, MRB_SYM_E(contents_opacity),
                   MRB_ARGS_REQ(1))                                          //
      MRB_MT_ENTRY(window_set_skin, MRB_SYM_E(windowskin), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_set_opacity, MRB_SYM_E(opacity), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_set_back_opacity, MRB_SYM_E(back_opacity),
                   MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_set_cursor_rect, MRB_SYM_E(cursor_rect),
                   MRB_ARGS_REQ(1))                                          //
      MRB_MT_ENTRY(window_set_active, MRB_SYM_E(active), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(window_set_pause, MRB_SYM_E(pause), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(window_set_stretch, MRB_SYM_E(stretch), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(window_set_viewport, MRB_SYM_E(viewport),
                   MRB_ARGS_REQ(1))                                  //
      MRB_MT_ENTRY(window_update, MRB_SYM(update), MRB_ARGS_NONE())  //
      // RGSS2 / RGSS3 (VX, VX Ace): the open/close animation and the background
      // tone. Native because both have to redraw -- and so they must NOT be
      // redefined in mrblib, which loads after this and would shadow them.
      MRB_MT_ENTRY(window_set_openness, MRB_SYM_E(openness),
                   MRB_ARGS_REQ(1))                                       //
      MRB_MT_ENTRY(window_tone, MRB_SYM(tone), MRB_ARGS_NONE())           //
      MRB_MT_ENTRY(window_set_tone, MRB_SYM_E(tone), MRB_ARGS_REQ(1))     //
      MRB_MT_ENTRY(obj_set_z, MRB_SYM_E(z), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(obj_visible, MRB_SYM(visible), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_set_visible, MRB_SYM_E(visible), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(obj_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())    //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, window, window_methods);
#endif  // defined(WIO_TERMINAL)

  RClass* bmp = mrb_define_class_under(M, m, "Bitmap", M->object_class);
  MRB_SET_INSTANCE_TT(bmp, MRB_TT_DATA);
  g_native_bitmap_class = bmp;
#define MRB_MT_CLASS RGSS__Bitmap
  static const mrb_mt_entry bmp_methods[] = {
      MRB_MT_ENTRY(bmp_init_size, MRB_SYM(_init_size), MRB_ARGS_REQ(2))  //
      // Decode from bytes already in hand — how an asset packed into an
      // encrypted RGSSAD archive is loaded (mrblib/lib.rb's Bitmap#initialize
      // falls back to it when no loose file matches).
      MRB_MT_ENTRY(bmp_init_memory, MRB_SYM(_init_memory),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(1))  //
      MRB_MT_ENTRY(bmp_init_file, MRB_SYM(_init_file),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(1))  //
#if !defined(WIO_TERMINAL)
      // #clone / #dup: a real pixel copy, which RPG::Cache's hue variants need
      // -- an XP-only consumer (mruby-rpgxp), not shipped on wio; unused there.
      MRB_MT_ENTRY(bmp_init_copy, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      // One frame of Graphics.transition's transition-graphic form; answers
      // false when this bitmap cannot carry the dissolve, so the caller can
      // plain-fade.
      MRB_MT_ENTRY(bmp_transition_alpha, MRB_SYM(_transition_alpha),
                   MRB_ARGS_REQ(3))                               //
      MRB_MT_ENTRY(bmp_width, MRB_SYM(width), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(bmp_height, MRB_SYM(height), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(bmp_rect, MRB_SYM(rect), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(bmp_clear, MRB_SYM(clear), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(bmp_fill_rect, MRB_SYM(fill_rect),
                   MRB_ARGS_REQ(2) | MRB_ARGS_OPT(3))  //
#if !defined(WIO_TERMINAL)
      // gradient_fill_rect/hue_change/blur/radial_blur/set_pixel: RGSS2/RGSS3
      // Bitmap effects the stock XP/VX scripts use (title background, animation
      // effects, RPG::Cache hue variants) -- none of mruby-rpg2k's own Ruby
      // calls them, and wio ships no XP/VX/Wolf gem that would. Unused on wio.
      MRB_MT_ENTRY(bmp_gradient_fill_rect, MRB_SYM(gradient_fill_rect),
                   MRB_ARGS_REQ(3) | MRB_ARGS_OPT(4))                       //
      MRB_MT_ENTRY(bmp_hue_change, MRB_SYM(hue_change), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(bmp_blur, MRB_SYM(blur), MRB_ARGS_NONE())                //
      MRB_MT_ENTRY(bmp_radial_blur, MRB_SYM(radial_blur), MRB_ARGS_REQ(2))  //
#endif  // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(bmp_get_pixel, MRB_SYM(get_pixel), MRB_ARGS_REQ(2))  //
#if !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(bmp_set_pixel, MRB_SYM(set_pixel), MRB_ARGS_REQ(3))  //
#endif  // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(bmp_blt, MRB_SYM(blt), MRB_ARGS_REQ(4) | MRB_ARGS_OPT(1))  //
      MRB_MT_ENTRY(bmp_blt_quads, MRB_SYM(blt_quads), MRB_ARGS_REQ(4))        //
      MRB_MT_ENTRY(bmp_tile_grid, MRB_SYM(tile_grid), MRB_ARGS_REQ(7))        //
      MRB_MT_ENTRY(bmp_copy_blt, MRB_SYM(copy_blt), MRB_ARGS_REQ(4))          //
      MRB_MT_ENTRY(bmp_defer, MRB_SYM(_defer), MRB_ARGS_OPT(1))               //
      MRB_MT_ENTRY(bmp_changed_rows, MRB_SYM(_changed_rows),
                   MRB_ARGS_NONE())                                   //
      MRB_MT_ENTRY(bmp_pack, MRB_SYM(_pack), MRB_ARGS_NONE())         //
      MRB_MT_ENTRY(bmp_tone_blt, MRB_SYM(tone_blt), MRB_ARGS_REQ(2))  //
#if !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(bmp_matrix_blt, MRB_SYM(_matrix_blt), MRB_ARGS_REQ(17))  //
      MRB_MT_ENTRY(bmp_blur_blt, MRB_SYM(_blur_blt), MRB_ARGS_REQ(2))       //
      MRB_MT_ENTRY(bmp_shader_blt, MRB_SYM(_shader_blt), MRB_ARGS_REQ(5))   //
      MRB_MT_ENTRY(bmp_warp_blt, MRB_SYM(_warp_blt), MRB_ARGS_REQ(16))      //
      MRB_MT_ENTRY(bmp_mesh_blt, MRB_SYM(_mesh_blt), MRB_ARGS_ARG(3, 1))    //
      MRB_MT_ENTRY(bmp_shade_meshes, MRB_SYM(_shade_meshes),
                   MRB_ARGS_REQ(4))                                      //
      MRB_MT_ENTRY(bmp_depth_cut, MRB_SYM(_depth_cut), MRB_ARGS_REQ(3))  //
#endif
      MRB_MT_ENTRY(bmp_stretch_blt, MRB_SYM(stretch_blt),
                   MRB_ARGS_REQ(3) | MRB_ARGS_OPT(1))                     //
      MRB_MT_ENTRY(bmp_mosaic_blt, MRB_SYM(mosaic_blt), MRB_ARGS_REQ(2))  //
      MRB_MT_ENTRY(bmp_wave_blt, MRB_SYM(wave_blt), MRB_ARGS_REQ(3))      //
      // Both RGSS forms: (x, y, width, height, str[, align]) and (rect, str[,
      // align]).
      MRB_MT_ENTRY(bmp_draw_text, MRB_SYM(draw_text),
                   MRB_ARGS_REQ(2) | MRB_ARGS_OPT(4))  //
      MRB_MT_ENTRY(bmp_blend_text, MRB_SYM(blend_text),
                   MRB_ARGS_REQ(10) | MRB_ARGS_OPT(1))                  //
      MRB_MT_ENTRY(bmp_text_size, MRB_SYM(text_size), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(obj_dispose, MRB_SYM(dispose), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(obj_disposed, MRB_SYM_Q(disposed), MRB_ARGS_NONE())  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, bmp, bmp_methods);
#define MRB_MT_CLASS RGSS__Bitmap_singleton
  static const mrb_mt_entry bmp_class_methods[] = {
      MRB_MT_ENTRY(bmp_load_error, MRB_SYM(_load_error), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(bmp_stbi_error, MRB_SYM(_stbi_error), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(bmp_begin_load, MRB_SYM(_begin_load), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(bmp_decoder_ran, MRB_SYM_Q(_decoder_ran),
                   MRB_ARGS_NONE())  //
#if !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(bmp_s_pixel_bytes, MRB_SYM(_pixel_bytes),
                   MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(bmp_s_rom_bitmaps, MRB_SYM(_rom_bitmaps),
                   MRB_ARGS_REQ(2))  //
      MRB_MT_ENTRY(bmp_s_rom_bitmap_source, MRB_SYM(_rom_bitmap_source),
                   MRB_ARGS_REQ(3))  //
      MRB_MT_ENTRY(bmp_s_rom_bitmap_pins, MRB_SYM(_rom_bitmap_pins),
                   MRB_ARGS_NONE())  //
#endif
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(bmp)),
                  bmp_class_methods);

  RClass* color = mrb_define_class_under(M, m, "Color", M->object_class);
  MRB_SET_INSTANCE_TT(color, MRB_TT_DATA);
  g_native_color_class = color;
#if !defined(WIO_TERMINAL)
  static constexpr mrb_func_t color_initialize_copy_tmpl =
      data_init_copy<Color>;
#endif  // !defined(WIO_TERMINAL)
  static constexpr mrb_func_t color_red_get = component_get<Color, &Color::red>;
  static constexpr mrb_func_t color_red_set =
      component_set<Color, &Color::red, 0, 255>;
  static constexpr mrb_func_t color_green_get =
      component_get<Color, &Color::green>;
  static constexpr mrb_func_t color_green_set =
      component_set<Color, &Color::green, 0, 255>;
  static constexpr mrb_func_t color_blue_get =
      component_get<Color, &Color::blue>;
  static constexpr mrb_func_t color_blue_set =
      component_set<Color, &Color::blue, 0, 255>;
  static constexpr mrb_func_t color_alpha_get =
      component_get<Color, &Color::alpha>;
  static constexpr mrb_func_t color_alpha_set =
      component_set<Color, &Color::alpha, 0, 255>;
#define MRB_MT_CLASS RGSS__Color
  static const mrb_mt_entry color_methods[] = {
      MRB_MT_ENTRY(color_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(4) | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)
      // #clone / #dup, which a game's scripts use on these constantly --
      // checked against wio's own Ruby specifically: no real .dup/.clone target
      // is ever a Color there, so unused on wio.
      MRB_MT_ENTRY(color_initialize_copy_tmpl, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(color_set, MRB_SYM(set),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(3))                   //
      MRB_MT_ENTRY(color_eq, MRB_OPSYM(eq), MRB_ARGS_REQ(1))            //
      MRB_MT_ENTRY(color_to_s, MRB_SYM(to_s), MRB_ARGS_NONE())          //
      MRB_MT_ENTRY(color_dump, MRB_SYM(_dump), MRB_ARGS_REQ(1))         //
      MRB_MT_ENTRY(color_red_get, MRB_SYM(red), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(color_green_get, MRB_SYM(green), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(color_blue_get, MRB_SYM(blue), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(color_alpha_get, MRB_SYM(alpha), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(color_red_set, MRB_SYM_E(red), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(color_green_set, MRB_SYM_E(green), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(color_blue_set, MRB_SYM_E(blue), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(color_alpha_set, MRB_SYM_E(alpha), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, color, color_methods);
#define MRB_MT_CLASS RGSS__Color_singleton
  static const mrb_mt_entry color_class_methods[] = {
      MRB_MT_ENTRY(color_load, MRB_SYM(_load), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(color)),
                  color_class_methods);

  RClass* tone = mrb_define_class_under(M, m, "Tone", M->object_class);
  MRB_SET_INSTANCE_TT(tone, MRB_TT_DATA);
  g_native_tone_class = tone;
#if !defined(WIO_TERMINAL)  // Tone#dup/#clone: unused on wio
  static constexpr mrb_func_t tone_initialize_copy_tmpl = data_init_copy<Tone>;
#endif  // !defined(WIO_TERMINAL)
  static constexpr mrb_func_t tone_red_get = component_get<Tone, &Tone::red>;
  static constexpr mrb_func_t tone_red_set =
      component_set<Tone, &Tone::red, -255, 255>;
  static constexpr mrb_func_t tone_green_get =
      component_get<Tone, &Tone::green>;
  static constexpr mrb_func_t tone_green_set =
      component_set<Tone, &Tone::green, -255, 255>;
  static constexpr mrb_func_t tone_blue_get = component_get<Tone, &Tone::blue>;
  static constexpr mrb_func_t tone_blue_set =
      component_set<Tone, &Tone::blue, -255, 255>;
  static constexpr mrb_func_t tone_gray_get = component_get<Tone, &Tone::gray>;
#if !defined(WIO_TERMINAL)  // Tone#gray=: unused on wio
  static constexpr mrb_func_t tone_gray_set =
      component_set<Tone, &Tone::gray, 0, 255>;
#endif  // !defined(WIO_TERMINAL)
#define MRB_MT_CLASS RGSS__Tone
  static const mrb_mt_entry tone_methods[] = {
      MRB_MT_ENTRY(tone_init, MRB_SYM(initialize),
                   MRB_ARGS_OPT(4) | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)  // Tone#dup/#clone: unused on wio
      MRB_MT_ENTRY(tone_initialize_copy_tmpl, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(tone_set, MRB_SYM(set),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(3))                  //
      MRB_MT_ENTRY(tone_eq, MRB_OPSYM(eq), MRB_ARGS_REQ(1))            //
      MRB_MT_ENTRY(tone_to_s, MRB_SYM(to_s), MRB_ARGS_NONE())          //
      MRB_MT_ENTRY(tone_dump, MRB_SYM(_dump), MRB_ARGS_REQ(1))         //
      MRB_MT_ENTRY(tone_red_get, MRB_SYM(red), MRB_ARGS_NONE())        //
      MRB_MT_ENTRY(tone_green_get, MRB_SYM(green), MRB_ARGS_NONE())    //
      MRB_MT_ENTRY(tone_blue_get, MRB_SYM(blue), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(tone_gray_get, MRB_SYM(gray), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(tone_red_set, MRB_SYM_E(red), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(tone_green_set, MRB_SYM_E(green), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(tone_blue_set, MRB_SYM_E(blue), MRB_ARGS_REQ(1))    //
#if !defined(WIO_TERMINAL)  // Tone#gray=: unused on wio
      MRB_MT_ENTRY(tone_gray_set, MRB_SYM_E(gray), MRB_ARGS_REQ(1))  //
#endif  // !defined(WIO_TERMINAL)
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, tone, tone_methods);
#define MRB_MT_CLASS RGSS__Tone_singleton
  static const mrb_mt_entry tone_class_methods[] = {
      MRB_MT_ENTRY(tone_load, MRB_SYM(_load), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(tone)),
                  tone_class_methods);

  RClass* table = mrb_define_class_under(M, m, "Table", M->object_class);
  MRB_SET_INSTANCE_TT(table, MRB_TT_DATA);
  g_native_table_class = table;
#if !defined(WIO_TERMINAL)  // Table#dup/#clone: unused on wio
  static constexpr mrb_func_t table_initialize_copy_tmpl =
      data_init_copy<Table>;
#endif  // !defined(WIO_TERMINAL)
#define MRB_MT_CLASS RGSS__Table
  static const mrb_mt_entry table_methods[] = {
      MRB_MT_ENTRY(table_init, MRB_SYM(initialize),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(2) | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)  // Table#dup/#clone: unused on wio
      MRB_MT_ENTRY(table_initialize_copy_tmpl, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
      MRB_MT_ENTRY(table_get, MRB_OPSYM(aref),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(2))  //
      MRB_MT_ENTRY(table_set, MRB_OPSYM(aset),
                   MRB_ARGS_REQ(2) | MRB_ARGS_OPT(2))  //
      MRB_MT_ENTRY(table_resize, MRB_SYM(resize),
                   MRB_ARGS_REQ(1) | MRB_ARGS_OPT(2))                         //
      MRB_MT_ENTRY(table_shift, MRB_SYM(_shift), MRB_ARGS_REQ(2))             //
      MRB_MT_ENTRY(table_xsize_native_body, MRB_SYM(xsize), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(table_ysize_native_body, MRB_SYM(ysize), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(table_zsize_native_body, MRB_SYM(zsize), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(table_dim_native_body, MRB_SYM(dim), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(table_dump, MRB_SYM(_dump), MRB_ARGS_REQ(1))               //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, table, table_methods);
#define MRB_MT_CLASS RGSS__Table_singleton
  static const mrb_mt_entry table_class_methods[] = {
      MRB_MT_ENTRY(table_load, MRB_SYM(_load), MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(table)),
                  table_class_methods);

  // RGSS::Input is otherwise pure Ruby (mrblib/lib.rb reopens this module); the
  // two native hooks are the backend drain Input.update calls and the test-side
  // push that stands in for a keyboard.
  RClass* input = mrb_define_module_under(M, m, "Input");
#define MRB_MT_CLASS RGSS__Input_singleton
  static const mrb_mt_entry input_module_functions[] = {
      MRB_MT_ENTRY(input_poll, MRB_SYM(_poll), MRB_ARGS_NONE())  //
      MRB_MT_ENTRY(input_push, MRB_SYM(_push), MRB_ARGS_REQ(2))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(input)),
                  input_module_functions);
#define MRB_MT_CLASS RGSS__Input
  static const mrb_mt_entry input_module_functions_private[] = {
      MRB_MT_ENTRY(input_poll, MRB_SYM(_poll),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(input_push, MRB_SYM(_push),
                   MRB_ARGS_REQ(2) | MRB_MT_PRIVATE)  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, input, input_module_functions_private);

  RClass* gfx = mrb_define_module_under(M, m, "Graphics");
#define MRB_MT_CLASS RGSS__Graphics_singleton
  static const mrb_mt_entry gfx_module_functions[] = {
      MRB_MT_ENTRY(gfx_update, MRB_SYM(update), MRB_ARGS_NONE())  //
      // RGSS2+: the rendered screen as a Bitmap. Graphics.freeze/transition are
      // built on it (mrblib/lib.rb), and RGSS.effect_probe measures with it.
      MRB_MT_ENTRY(gfx_snap_to_bitmap, MRB_SYM(snap_to_bitmap),
                   MRB_ARGS_NONE())  //
#if !defined(WIO_TERMINAL)           // unused on wio
      MRB_MT_ENTRY(gfx_frame_reset, MRB_SYM(frame_reset), MRB_ARGS_NONE())  //
#endif  // !defined(WIO_TERMINAL)
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(gfx)),
                  gfx_module_functions);
#define MRB_MT_CLASS RGSS__Graphics
  static const mrb_mt_entry gfx_module_functions_private[] = {
      MRB_MT_ENTRY(gfx_update, MRB_SYM(update),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(gfx_snap_to_bitmap, MRB_SYM(snap_to_bitmap),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
#if !defined(WIO_TERMINAL)                            // unused on wio
      MRB_MT_ENTRY(gfx_frame_reset, MRB_SYM(frame_reset),
                   MRB_ARGS_NONE() | MRB_MT_PRIVATE)  //
#endif                                                // !defined(WIO_TERMINAL)
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, gfx, gfx_module_functions_private);

  profiler_init(M);

  rgss_audio_define(M, m);
  rgss_tts_define(M, m);
  rgss_plugin_host::define(M, m);
  mrb_define_module_function(M, m, "_sleep", rgss_sleep, MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "_ignore_sprite_origin",
                             rgss_ignore_sprite_origin, MRB_ARGS_NONE());
#if !defined(WIO_TERMINAL)
  mrb_define_module_function(M, m, "_pgothic_widths", rgss_pgothic_widths,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "_vkey", vkey_m, MRB_ARGS_REQ(2));
  mrb_define_module_function(M, m, "_show_cursor", show_cursor_m,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "_split_window_layers",
                             rgss_split_window_layers, MRB_ARGS_REQ(1));
#endif
#if !defined(WIO_TERMINAL)
  mrb_define_module_function(M, m, "bitmap_blend", bmp_tktk_blend,
                             MRB_ARGS_REQ(10));
  mrb_define_module_function(M, m, "bitmap_invert", bmp_tktk_invert,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "bitmap_copy", bmp_trgssx_copy,
                             MRB_ARGS_REQ(10));
  mrb_define_module_function(M, m, "bitmap_skew", bmp_trgssx_skew,
                             MRB_ARGS_REQ(11));
  mrb_define_module_function(M, m, "bitmap_fill_polygon", bmp_trgssx_fill,
                             MRB_ARGS_REQ(7));
  mrb_define_module_function(M, m, "bitmap_draw_polygon", bmp_trgssx_stroke,
                             MRB_ARGS_REQ(6));
  mrb_define_module_function(M, m, "bitmap_bmp", bmp_file_bytes,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "bitmap_bits", bmp_bits, MRB_ARGS_REQ(5));
  mrb_define_module_function(M, m, "bitmap_set_bits", bmp_set_bits,
                             MRB_ARGS_REQ(6));
  mrb_define_module_function(M, m, "bitmap_image", bmp_image_bytes,
                             MRB_ARGS_REQ(2));
  mrb_define_module_function(M, m, "_window", window_m, MRB_ARGS_REQ(3));
  mrb_define_module_function(M, m, "_message_box", message_box_m,
                             MRB_ARGS_REQ(3));
  mrb_define_module_function(M, m, "_checksum", checksum_m, MRB_ARGS_REQ(3));
  mrb_define_module_function(M, m, "_deflate", deflate_m, MRB_ARGS_REQ(2));
  // Graphics.snap_to_bitmap, which a game's scripts may have replaced with one
  // that asks Windows for the screen (mruby-rpgxp/mrblib/gdi32.rb).
  mrb_define_module_function(M, m, "_snap", gfx_snap_to_bitmap,
                             MRB_ARGS_NONE());
#endif
#ifdef RPGMAKER_MRBBC
  mrb_define_module_function(M, m, "builtin_pack", rgss_pack, MRB_ARGS_REQ(2));
  mrb_define_module_function(M, m, "builtin_encode", rgss_encode,
                             MRB_ARGS_REQ(4));
  mrb_define_module_function(M, m, "builtin_unpack", rgss_unpack,
                             MRB_ARGS_REQ(2));
#endif
#ifdef RGSS_PLUGIN_HOST
  mrb_define_module_function(M, m, "bitmap_rgba", bmp_rgba, MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "screen_hex565", rgss_screen_hex565,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, m, "bitmap_put_hex565", bmp_put_hex565,
                             MRB_ARGS_REQ(4));
  mrb_define_module_function(M, m, "bitmap_set_rgba", bmp_set_rgba,
                             MRB_ARGS_REQ(2));
#endif

  define_rect(M, m);
}

extern "C" void mrb_mruby_rgss_gem_final(mrb_state* mrb) {
  // Flush and close a Chrome trace still open at shutdown (native path; the
  // Emscripten loop never returns, but the format tolerates the missing close).
  profiler_trace_stop();
  if (g_pixel_mrb == mrb)
    g_pixel_mrb = nullptr;
  // Defensive only (mrb_close frees every RClass this VM owns, so these
  // would-be-dangling pointers are never actually dereferenced by anything
  // reachable after this point) -- see g_native_*_class's own comment.
  g_native_rect_class = nullptr;
  g_native_color_class = nullptr;
  g_native_tone_class = nullptr;
  g_native_sprite_class = nullptr;
  g_native_bitmap_class = nullptr;
  g_native_table_class = nullptr;
  g_native_window_class = nullptr;
  g_native_viewport_class = nullptr;
  g_native_plane_class = nullptr;
  g_native_tilemap_class = nullptr;
}

// External names for the two dispose bodies that owner calls in other gems
// reach directly. obj_dispose and tilemap_dispose are internal (the anonymous
// namespace above), so these wrappers keep the registrations' behaviour: the
// same body under a name the generated code of another gem can declare.
// OwnerCallDirect (tools/bc2cpp/owner_call_direct.rb) names them;
// scripts/bc2cpp/owner_call_direct_native_check.rb holds them to the
// registrations.
mrb_value rgss_obj_dispose_direct(mrb_state* M, mrb_value self) {
  return obj_dispose(M, self);
}
#if !defined(WIO_TERMINAL)  // LOCAL MEASUREMENT GUARD, not committed
mrb_value rgss_tilemap_dispose_direct(mrb_state* M, mrb_value self) {
  return tilemap_dispose(M, self);
}
#endif  // LOCAL MEASUREMENT GUARD

// OWNER_CALL_DIRECT rows of the other natives an owner call reaches by name
// (NATIVE_ROWS in tools/bc2cpp/owner_call_direct.rb): the body of a ROM entry
// under an exported name, with the entry's own arity and visibility held by
// scripts/bc2cpp-rpg/owner_call_direct_native_check.rb.
#define OWNER_ROW(wrapper, body)                    \
  mrb_value wrapper(mrb_state* M, mrb_value self) { \
    return body(M, self);                           \
  }
OWNER_ROW(rgss_row_sprite_opacity_set, spr_set_opacity)
OWNER_ROW(rgss_row_bitmap_init_memory, bmp_init_memory)
OWNER_ROW(rgss_row_bitmap_init_file, bmp_init_file)
OWNER_ROW(rgss_row_bitmap_transition_alpha, bmp_transition_alpha)
OWNER_ROW(rgss_row_bitmap_get_pixel, bmp_get_pixel)
OWNER_ROW(rgss_row_bitmap_blt_quads, bmp_blt_quads)
OWNER_ROW(rgss_row_bitmap_tone_blt, bmp_tone_blt)
OWNER_ROW(rgss_row_bitmap_mosaic_blt, bmp_mosaic_blt)
OWNER_ROW(rgss_row_bitmap_wave_blt, bmp_wave_blt)
OWNER_ROW(rgss_row_bitmap_blend_text, bmp_blend_text)
OWNER_ROW(rgss_row_input_s_poll, input_poll)
OWNER_ROW(rgss_row_input_poll, input_poll)
#if !defined(WIO_TERMINAL)
OWNER_ROW(rgss_row_plane_opacity_set, spr_set_opacity)
OWNER_ROW(rgss_row_window_opacity_set, window_set_opacity)
OWNER_ROW(rgss_row_bitmap_hue_change, bmp_hue_change)
#else
// The rows above are registered on every target (owner_call_direct.rb), but
// their bodies are compiled out on wio, so the wio link needs a symbol for
// each. A call raises rather than doing nothing, so a game that reaches one
// sees why.
#define WIO_UNAVAILABLE_ROW(wrapper)                             \
  mrb_value wrapper(mrb_state* mrb, mrb_value) {                 \
    mrb_raise(mrb, E_RUNTIME_ERROR,                              \
              #wrapper " is not available on the Wio Terminal"); \
  }
WIO_UNAVAILABLE_ROW(rgss_row_plane_opacity_set)
WIO_UNAVAILABLE_ROW(rgss_row_window_opacity_set)
WIO_UNAVAILABLE_ROW(rgss_row_bitmap_hue_change)
#undef WIO_UNAVAILABLE_ROW
#endif
#undef OWNER_ROW

#ifdef NFCX_MRUBY_COMPAT_H
// Direct frame-free entries for --untyped-natives
// (scripts/wio/untyped_natives.txt).
extern "C" {
void nfcx_shim_rgss_sprite_bitmap_set(MV* ret, MV* self, MV* bmp) {
  nfcx_direct_native(
      ret, [&] { return rgss::sprite_bitmap_set_direct(nfcx_M, *self, *bmp); });
}

void nfcx_shim_rgss_bitmap_text_size(MV* ret, MV* self, MV* str) {
  nfcx_direct_native(ret, [&] {
    mrb_value s =
        mrb_string_p(*str) ? *str : mrb_ensure_string_type(nfcx_M, *str);
    return rgss::bmp_text_size_direct(nfcx_M, *self, RSTRING_PTR(s),
                                      RSTRING_LEN(s));
  });
}

void nfcx_shim_rgss_bitmap_fill_rect_5(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* col) {
  nfcx_direct_native(ret, [&] {
    return rgss::bitmap_fill_rect_direct(nfcx_M, *self, *x, *y, *w, *h, *col);
  });
}

void nfcx_shim_rgss_bitmap_blt_4(MV* ret,
                                 MV* self,
                                 MV* x,
                                 MV* y,
                                 MV* src,
                                 MV* srect) {
  nfcx_direct_native(ret, [&] {
    return rgss::bitmap_blt_direct(nfcx_M, *self, *x, *y, *src, *srect,
                                   mrb_int_value(nfcx_M, 255), false);
  });
}

void nfcx_shim_rgss_bitmap_blt_5(MV* ret,
                                 MV* self,
                                 MV* x,
                                 MV* y,
                                 MV* src,
                                 MV* srect,
                                 MV* opacity) {
  nfcx_direct_native(ret, [&] {
    return rgss::bitmap_blt_direct(nfcx_M, *self, *x, *y, *src, *srect,
                                   *opacity, true);
  });
}

void nfcx_shim_rgss_bitmap_draw_text_5(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* text) {
  nfcx_direct_native(ret, [&] {
    return bmp_draw_text_body(nfcx_M, *self, mrb_as_int(nfcx_M, *x),
                              mrb_as_int(nfcx_M, *y), mrb_as_int(nfcx_M, *w),
                              mrb_as_int(nfcx_M, *h), *text, 0);
  });
}

void nfcx_shim_rgss_bitmap_draw_text_6(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* text,
                                       MV* align) {
  nfcx_direct_native(ret, [&] {
    return bmp_draw_text_body(nfcx_M, *self, mrb_as_int(nfcx_M, *x),
                              mrb_as_int(nfcx_M, *y), mrb_as_int(nfcx_M, *w),
                              mrb_as_int(nfcx_M, *h), *text,
                              mrb_as_int(nfcx_M, *align));
  });
}

void nfcx_shim_rgss_bitmap_stretch_blt_3(MV* ret,
                                         MV* self,
                                         MV* drect,
                                         MV* src,
                                         MV* srect) {
  nfcx_direct_native(ret, [&] {
    void* src_p = mrb_data_get_ptr(nfcx_M, *src, &DataType<Bitmap>::data_type);
    if (!src_p)
      mrb_raise(nfcx_M, E_TYPE_ERROR, "expected RGSS::Bitmap");
    return bmp_stretch_blt_body(nfcx_M, *self, *drect, src_p, *srect,
                                mrb_int_value(nfcx_M, 255), false);
  });
}

void nfcx_shim_rgss_bitmap_stretch_blt_4(MV* ret,
                                         MV* self,
                                         MV* drect,
                                         MV* src,
                                         MV* srect,
                                         MV* opacity) {
  nfcx_direct_native(ret, [&] {
    void* src_p = mrb_data_get_ptr(nfcx_M, *src, &DataType<Bitmap>::data_type);
    if (!src_p)
      mrb_raise(nfcx_M, E_TYPE_ERROR, "expected RGSS::Bitmap");
    return bmp_stretch_blt_body(nfcx_M, *self, *drect, src_p, *srect, *opacity,
                                true);
  });
}
}
#endif
