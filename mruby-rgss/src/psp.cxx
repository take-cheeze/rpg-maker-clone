// PlayStation Portable (Allegrex / pspsdk) display + input HAL. See
// include/psp.hxx for the contract and why this file is a no-op unless
// PSP_BUILD is defined.

#ifdef PSP_BUILD

#include "psp.hxx"

#include <cstddef>
#include <cstring>
#include <vector>

#include <pspctrl.h>
#include <pspdisplay.h>
#include <pspge.h>
#include <pspiofilemgr.h>
#include <pspkernel.h>

namespace {

// The VRAM framebuffer the display controller scans out. Filled in by
// psp_display_create() from the edram base; addressed through the uncached
// mirror (| 0x40000000) so writes are visible to the display without a manual
// cache writeback.
uint16_t* g_fb = nullptr;

// Physical-pixel offset of the logical canvas's (0, 0) origin, set once by
// psp_display_create() from the requested hor_res/ver_res. RPG2k's native
// 320x240 is smaller than the 480x272 panel in both dimensions, so it is
// centered with a positive offset (black bars, no scaling). RPG XP's 640x480
// and RPG VX/VX Ace's 544x416 are each larger than the panel in *both*
// dimensions (they were designed for a desktop window, not a handheld LCD) --
// there is no offset that fits them, so they get a negative offset instead,
// centering a same-scale *window* onto the middle of the game's own canvas:
// content runs at its correct native resolution and everything RGSS-side
// (Graphics.width/height, mouse-free coordinate math) is unaffected, but
// anything drawn near an edge of a XP/VX screen -- a window docked in a
// corner, say -- falls outside the visible 480x272 and is simply never
// flushed. flush clips every row to the panel's bounds either way, so
// this is a real, known limitation (not full-canvas scaling, which would
// need per-pixel resampling this bring-up doesn't attempt) but not a
// correctness or memory-safety one.
int32_t g_offset_x = 0;
int32_t g_offset_y = 0;

// The compositor's strip, in main RAM, sized at display-create time to the
// *logical* canvas rather than the panel (see psp_display_create): RPG2k's
// 320x240 canvas needs ~38 KB (320 * 60 * 2), while the idle 480x272 case
// keeps the full 64 KB and an XP/VX canvas wider than the panel is capped at
// 64 KB by dropping rows. The PSP has ~24 MB of user RAM, so unlike the Wio
// backend this is comfortable -- kept to a strip only to bound peak working
// set.
std::vector<uint16_t> g_strip;

// The display's millisecond clock and delay. The pspsdk system timer is
// microseconds; wrap it so the function-pointer types match exactly
// (sceKernelGetSystemTimeLow returns u32 microseconds).
uint32_t tick_cb(void) {
  return sceKernelGetSystemTimeLow() / 1000u;
}

void delay_cb(uint32_t ms) {
  sceKernelDelayThread(ms * 1000u);
}

// Exchange the red and blue channels of `count` RGB565 pixels while copying,
// turning the compositor's RGB565 into the BGR565 the PSP display controller
// scans out.
// Green (bits 5..10) is common to both and passes through untouched.
void swap_rb_row(uint16_t* dst, const uint16_t* src, int32_t count) {
  int32_t i = 0;
  // The 32-bit path needs both sides 4-byte aligned; a row can start on an odd
  // pixel because of g_offset_x, so peel one pixel when it does.
  if (count > 0 &&
      ((reinterpret_cast<uintptr_t>(dst) | reinterpret_cast<uintptr_t>(src)) &
       3u) != 0u) {
    const uint16_t v = src[0];
    dst[0] = static_cast<uint16_t>(((v & 0x001Fu) << 11) | (v & 0x07E0u) |
                                   ((v >> 11) & 0x001Fu));
    i = 1;
  }
  if (((reinterpret_cast<uintptr_t>(dst + i) |
        reinterpret_cast<uintptr_t>(src + i)) &
       3u) == 0u) {
    for (; i + 1 < count; i += 2) {
      const uint32_t v = *reinterpret_cast<const uint32_t*>(src + i);
      *reinterpret_cast<uint32_t*>(dst + i) = ((v & 0x001F001Fu) << 11) |
                                              (v & 0x07E007E0u) |
                                              ((v >> 11) & 0x001F001Fu);
    }
  }
  for (; i < count; ++i) {
    const uint16_t v = src[i];
    dst[i] = static_cast<uint16_t>(((v & 0x001Fu) << 11) | (v & 0x07E0u) |
                                   ((v >> 11) & 0x001Fu));
  }
}

// Copy one rendered rectangle into the VRAM framebuffer. The compositor hands
// RGB565 pixels packed at the rectangle's own width, in the *logical* canvas's
// coordinate space; g_offset_x/g_offset_y translate that into panel-relative
// coordinates (see the comment above them), and every row is clipped to the
// panel's actual 480x272 bounds before it is copied -- required whenever the
// logical canvas is larger than the panel (RPG XP/VX/VX Ace), since an
// unclipped row or column would land outside g_fb's PSP_BUF_WIDTH * 272
// allocation. The framebuffer's fixed 512-pixel line stride is accounted for
// in the destination row stride either way.
//
// The PSP's 565 display format is BGR-ordered (red in the low 5 bits) while
// the compositor's RGB565 puts red high, so every pixel's red and blue
// channels have to be exchanged on the way into VRAM or the panel shows the
// image with red and blue transposed. Hence the per-pixel rewrite below
// instead of a plain memcpy.
//
// Two pixels are converted per 32-bit word where the row's alignment allows
// it, which halves the loop trip count for the common case; a full 320x240
// redraw is 76800 pixels and this runs on every flush, so it is worth not
// doing one halfword at a time. The scalar path handles an odd leading pixel
// and an odd trailing pixel, and any row whose source or destination is not
// 4-byte aligned.
void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  const uint16_t* src = px;

  for (int32_t row = 0; row < h; ++row) {
    const int32_t dst_y = y + row + g_offset_y;
    const uint16_t* row_src = src;
    src += w;
    if (dst_y < 0 || dst_y >= PSP_SCR_HEIGHT)
      continue;

    int32_t dst_x = x + g_offset_x;
    int32_t copy_w = w;
    if (dst_x < 0) {
      // The row's first -dst_x source pixels land left of the panel.
      row_src -= dst_x;
      copy_w += dst_x;
      dst_x = 0;
    }
    if (dst_x + copy_w > PSP_SCR_WIDTH)
      copy_w = PSP_SCR_WIDTH - dst_x;
    if (copy_w <= 0)
      continue;

    uint16_t* dst = g_fb + dst_y * PSP_BUF_WIDTH + dst_x;
    swap_rb_row(dst, row_src, copy_w);
  }
}

}  // namespace

// Emit the draw-buffer post-condition as a libc-free marker, for the reason
// psp_display_create's call site explains. Hand-rolled hex: pspsdk's
// sysclib_snprintf is not dependable here.
void psp_report_drawbufs(const void* b1,
                         const void* b2,
                         size_t n1,
                         size_t n2,
                         size_t want) {
  static const char kLabel[] = "RPG2K_PSP_DRAWBUF ";
  const unsigned vals[5] = {
      static_cast<unsigned>(reinterpret_cast<uintptr_t>(b1)),
      static_cast<unsigned>(reinterpret_cast<uintptr_t>(b2)),
      static_cast<unsigned>(n1), static_cast<unsigned>(n2),
      static_cast<unsigned>(want)};
  char line[8 + 5 * 9];
  int len = 0;
  for (unsigned i = 0; i < sizeof(kLabel) - 1; ++i)
    line[len++] = kLabel[i];
  for (int v = 0; v < 5; ++v) {
    for (int i = 0; i < 8; ++i)
      line[len++] = "0123456789abcdef"[(vals[v] >> ((7 - i) * 4)) & 0xf];
    line[len++] = (v == 4) ? '\n' : ' ';
  }
  sceIoWrite(1, line, len);
  sceIoWrite(2, line, len);
}

RgssOwnDisplay* psp_display_create(int32_t hor_res, int32_t ver_res) {
  // Point the display controller at the start of VRAM (uncached mirror) with a
  // 512-pixel stride in RGB565.
  g_fb = reinterpret_cast<uint16_t*>(
      reinterpret_cast<uintptr_t>(sceGeEdramGetAddr()) | 0x40000000u);
  std::memset(g_fb, 0, static_cast<size_t>(PSP_BUF_WIDTH) * PSP_SCR_HEIGHT * 2);

  sceDisplaySetMode(0, PSP_SCR_WIDTH, PSP_SCR_HEIGHT);
  sceDisplaySetFrameBuf(g_fb, PSP_BUF_WIDTH, PSP_DISPLAY_PIXEL_FORMAT_565,
                        PSP_DISPLAY_SETBUF_NEXTFRAME);

  // Center the logical canvas on the panel (see the g_offset_x/y comment
  // above): positive when it is smaller than the panel (RPG2k's 320x240),
  // negative when larger (RPG XP/VX/VX Ace), either way computed once here
  // rather than per flush.
  g_offset_x = (PSP_SCR_WIDTH - hor_res) / 2;
  g_offset_y = (PSP_SCR_HEIGHT - ver_res) / 2;

  // Size the strip to the canvas instead of the panel: a quarter-screen strip
  // of `ver_res / 4` rows at the canvas's own width, capped at the panel-width
  // budget (480 * 68 * 2 = 64 KB) so a canvas wider than the panel (RPG XP 640
  // / VX 544) keeps fewer rows per flush rather than growing the strip, while
  // RPG2k's 320-wide canvas fits the same strip in ~38 KB. A narrower strip
  // just means more, smaller flushes -- never a correctness change.
  constexpr size_t kStripPxCap =
      static_cast<size_t>(PSP_SCR_WIDTH) * (PSP_SCR_HEIGHT / 4);
  size_t rows = static_cast<size_t>(ver_res) / 4;
  const size_t rows_cap = kStripPxCap / static_cast<size_t>(hor_res);
  if (rows > rows_cap)
    rows = rows_cap;
  if (rows == 0)
    rows = 1;
  const size_t strip_px = rows * static_cast<size_t>(hor_res);
  // resize, not assign: this pspdev g++/libstdc++ build miscompiles
  // std::vector::assign(n, 0) when growing an empty vector (data() comes back
  // null, size() the allocated address -- P1's bug 7); the constructor and
  // resize() do not have the bug.
  g_strip.resize(strip_px);
  // Check the post-condition rather than trusting it: this toolchain has
  // already been caught miscompiling vector growth in exactly this spot, and a
  // null or wild data() only surfaces much later and far away.
  psp_report_drawbufs(g_strip.data(), nullptr, g_strip.size() * 2, 0,
                      strip_px * 2);

  RgssOwnConfig cfg{};
  cfg.width = hor_res;
  cfg.height = ver_res;
  cfg.strip = g_strip.data();
  cfg.strip_px = g_strip.size();
  cfg.flush = flush;
  cfg.tick_ms = tick_cb;
  cfg.delay_ms = delay_cb;
  // The refresh period the PSP has always drawn at.
  cfg.refresh_period_ms = 33;
  return rgss_own_display_create(&cfg);
}

uint16_t* psp_framebuffer(void) {
  return g_fb;
}

void psp_input_init(void) {
  sceCtrlSetSamplingCycle(0);
  sceCtrlSetSamplingMode(PSP_CTRL_MODE_ANALOG);
}

uint64_t psp_input_scan(void) {
  SceCtrlData pad;
  if (sceCtrlReadBufferPositive(&pad, 1) < 0)
    return 0;

  uint64_t mask = 0;
  const uint32_t b = pad.Buttons;

  if (b & PSP_CTRL_UP)
    mask |= (1ull << PSP_INPUT_UP);
  if (b & PSP_CTRL_DOWN)
    mask |= (1ull << PSP_INPUT_DOWN);
  if (b & PSP_CTRL_LEFT)
    mask |= (1ull << PSP_INPUT_LEFT);
  if (b & PSP_CTRL_RIGHT)
    mask |= (1ull << PSP_INPUT_RIGHT);

  // Analog stick as a coarse D-pad. 0..255, centre 128; a generous deadzone
  // keeps a resting stick from registering.
  if (pad.Ly < 64)
    mask |= (1ull << PSP_INPUT_UP);
  else if (pad.Ly > 192)
    mask |= (1ull << PSP_INPUT_DOWN);
  if (pad.Lx < 64)
    mask |= (1ull << PSP_INPUT_LEFT);
  else if (pad.Lx > 192)
    mask |= (1ull << PSP_INPUT_RIGHT);

  // Cross = confirm (C), Circle = cancel (B), Triangle = A, matching the
  // desktop Z/X/C convention so the same games play the same way.
  if (b & PSP_CTRL_CROSS)
    mask |= (1ull << PSP_INPUT_C);
  if (b & PSP_CTRL_CIRCLE)
    mask |= (1ull << PSP_INPUT_B);
  if (b & PSP_CTRL_TRIANGLE)
    mask |= (1ull << PSP_INPUT_A);

  // The narrow D-pad + 3-button layout cannot bind all 15 Numbers/Operators
  // ids, so the pad's five still-free buttons feed the first five digits
  // (Input Number 0-4). Square, L, R, Start and Select are otherwise unused by
  // this runtime; the remaining ids (N5..N9, PLUS..PERIOD) stay unbound here,
  // exactly like F5-F12.
  if (b & PSP_CTRL_SQUARE)
    mask |= (1ull << PSP_INPUT_N0);
  if (b & PSP_CTRL_LTRIGGER)
    mask |= (1ull << PSP_INPUT_N1);
  if (b & PSP_CTRL_RTRIGGER)
    mask |= (1ull << PSP_INPUT_N2);
  if (b & PSP_CTRL_START)
    mask |= (1ull << PSP_INPUT_N3);
  if (b & PSP_CTRL_SELECT)
    mask |= (1ull << PSP_INPUT_N4);

  return mask;
}

#endif  // PSP_BUILD
