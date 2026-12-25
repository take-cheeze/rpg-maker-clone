// The browser build's video decoder: each open file plays in a <video> element
// of its own, at the browser's pace and with its sound, and a frame is whatever
// the element shows when the game asks -- drawn to a 2D canvas and read back
// into the RGSS::Bitmap. FFmpeg would add tens of megabytes to the page.

#include "wasm_video.hxx"

#include <emscripten.h>

#include "rgss_video.hxx"

namespace {

// The element has no size until its metadata loads, which a synchronous open
// cannot wait for, so the size is read from the file's own header: WebM /
// Matroska, MP4 / MOV and Ogg Theora. 0 for a file that is none of them.
// clang-format off
EM_JS(int, wasm_video_open_js, (const char* path_ptr, int* width, int* height), {
  const path = UTF8ToString(path_ptr);
  let b;
  try {
    b = FS.readFile(path);
  } catch (e) {
    return 0;
  }
  const u32 = (i) => ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
  const tag = (i, s) => {
    for (let k = 0; k < s.length; k++)
      if (b[i + k] !== s.charCodeAt(k)) return false;
    return true;
  };
  let w = 0, h = 0, type = "";
  if (b[0] === 0x1a && b[1] === 0x45 && b[2] === 0xdf && b[3] === 0xa3) {
    // PixelWidth (0xB0) with PixelHeight (0xBA) after it, each 1 or 2 bytes.
    type = "video/webm";
    const n = Math.min(b.length - 8, 1 << 20);
    for (let i = 0; i < n && w === 0; i++) {
      if (b[i] !== 0xb0 || (b[i + 1] !== 0x81 && b[i + 1] !== 0x82)) continue;
      const wl = b[i + 1] & 3, j = i + 2 + wl;
      if (b[j] !== 0xba || (b[j + 1] !== 0x81 && b[j + 1] !== 0x82)) continue;
      const hl = b[j + 1] & 3;
      w = wl === 1 ? b[i + 2] : (b[i + 2] << 8) | b[i + 3];
      h = hl === 1 ? b[j + 2] : (b[j + 2] << 8) | b[j + 3];
    }
  } else if (tag(4, "ftyp")) {
    // The video track's tkhd box ends with its width and height, 16.16.
    type = "video/mp4";
    for (let i = 4; i + 4 < b.length && w === 0; i++) {
      if (!tag(i, "tkhd")) continue;
      const end = i - 4 + u32(i - 4);
      if (end > b.length) continue;
      w = u32(end - 8) >>> 16;
      h = u32(end - 4) >>> 16;
    }
  } else if (tag(0, "OggS")) {
    type = "video/ogg";
    const n = Math.min(b.length - 20, 1 << 16);
    for (let i = 0; i < n && w === 0; i++) {
      if (b[i] !== 0x80 || !tag(i + 1, "theora")) continue;
      w = (b[i + 14] << 16) | (b[i + 15] << 8) | b[i + 16];
      h = (b[i + 17] << 16) | (b[i + 18] << 8) | b[i + 19];
    }
  }
  if (w <= 0 || h <= 0) return 0;
  const s = Module.rgssVideo || (Module.rgssVideo = { next: 1, items: {} });
  const v = document.createElement("video");
  v.playsInline = true;
  v.preload = "auto";
  v.src = URL.createObjectURL(new Blob([b], { type: type }));
  // A page nobody has clicked or typed on may only play without sound.
  v.play().catch(() => {
    v.muted = true;
    v.play().catch((e) => console.error("video: " + path + " does not play: " + e));
  });
  const handle = s.next++;
  s.items[handle] = v;
  setValue(width, w, "i32");
  setValue(height, h, "i32");
  return handle;
});

EM_JS(int, wasm_video_frame_js, (int handle, unsigned char* out, int w, int h), {
  const s = Module.rgssVideo;
  const v = s && s.items[handle];
  if (!v || v.ended || v.error) return 0;
  // Nothing decoded yet: the bitmap stays as it is.
  if (v.readyState < 2) return 1;
  if (!s.canvas) {
    s.canvas = document.createElement("canvas");
    s.ctx = s.canvas.getContext("2d", { willReadFrequently: true });
  }
  if (s.canvas.width !== w || s.canvas.height !== h) {
    s.canvas.width = w;
    s.canvas.height = h;
  }
  s.ctx.clearRect(0, 0, w, h);
  s.ctx.drawImage(v, 0, 0, w, h);
  const d = s.ctx.getImageData(0, 0, w, h).data;
  // The canvas gives R, G, B, A; the bitmap holds B, G, R, A.
  for (let i = 0, p = out; i < d.length; i += 4, p += 4) {
    HEAPU8[p] = d[i + 2];
    HEAPU8[p + 1] = d[i + 1];
    HEAPU8[p + 2] = d[i];
    HEAPU8[p + 3] = d[i + 3];
  }
  return 1;
});

EM_JS(int, wasm_video_rewind_js, (int handle), {
  const s = Module.rgssVideo;
  const v = s && s.items[handle];
  if (!v) return 0;
  v.currentTime = 0;
  v.play().catch(() => {});
  return 1;
});

EM_JS(void, wasm_video_close_js, (int handle), {
  const s = Module.rgssVideo;
  const v = s && s.items[handle];
  if (!v) return;
  v.pause();
  URL.revokeObjectURL(v.src);
  v.removeAttribute("src");
  v.load();
  delete s.items[handle];
});
// clang-format on

int video_open(const char* path, int* width, int* height, int* fps_milli) {
  // The element plays at its own pace: every tick shows its current frame.
  *fps_milli = 60000;
  return wasm_video_open_js(path, width, height);
}

int video_frame(int handle, uint8_t* bgra, int width, int height) {
  return wasm_video_frame_js(handle, bgra, width, height);
}

int video_rewind(int handle) {
  return wasm_video_rewind_js(handle);
}

// The element plays the sound itself.
int video_audio(const char*, const char*) {
  return 0;
}

void video_close(int handle) {
  wasm_video_close_js(handle);
}

const RgssVideoBackend kBackend = {video_open, video_frame, video_rewind,
                                   video_audio, video_close};

}  // namespace

void wasm_video_install() {
  rgss_video_install_backend(&kBackend);
}
