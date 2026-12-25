// Video decoder interface shared between the mruby-rgss gem and the
// executable, the split rgss_tts.hxx makes: the gem's RGSS.video_* methods
// (mruby-rgss/src/lib.cxx) call through this table, and the desktop program
// installs the FFmpeg one (src/ffmpeg_video.cxx) at startup. With no backend
// installed RGSS.video_open answers nil, so a game falls back to a still.
//
// Plain C types only, so both sides include it without mruby or FFmpeg.

#ifndef RGSS_VIDEO_HXX
#define RGSS_VIDEO_HXX

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct RgssVideoBackend {
  // Opens the file's first video stream: a handle above 0 with its size in
  // pixels and its rate in frames per 1000 seconds, or 0 (logged) when the
  // file cannot be read or holds no video.
  int (*open)(const char* path, int* width, int* height, int* fps_milli);

  // Decodes the next frame, scaled to width x height, into bgra (4 bytes a
  // pixel, rows of width * 4). 1 for a frame, 0 once the stream has ended.
  int (*frame)(int handle, uint8_t* bgra, int width, int height);

  // Back to the first frame; 0 when the stream cannot seek.
  int (*rewind)(int handle);

  // Writes the file's first audio stream to wav_path as 16-bit PCM: 1 when
  // written, 0 when there is none or it cannot be decoded.
  int (*audio)(const char* path, const char* wav_path);

  void (*close)(int handle);
};

// Install (copy) the backend, or detach it by passing null.
void rgss_video_install_backend(const struct RgssVideoBackend* backend);

#ifdef __cplusplus
}
#endif

#endif  // RGSS_VIDEO_HXX
