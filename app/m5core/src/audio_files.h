// Reading the game's WAV and MIDI files, shared by the M5Stack and Maix Amigo
// mixers.
#pragma once

#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "midi_synth.h"

inline uint32_t wav_le(const uint8_t* p, int n) {
  uint32_t v = 0;
  while (n--)
    v = v << 8 | p[n];
  return v;
}

// Leaves fd at the samples. PCM, 8 or 16 bits. Sets `s`'s left (bytes of
// samples), step (source frames per sample at `rate`, 16.16), frame (bytes) and
// bits.
template <class Sound>
bool wav_open(int fd, int pitch, uint32_t rate, Sound* s) {
  uint8_t h[16];
  if (read(fd, h, 12) != 12 || memcmp(h, "RIFF", 4) || memcmp(h + 8, "WAVE", 4))
    return false;
  uint32_t source = 0;
  while (read(fd, h, 8) == 8) {
    const uint32_t size = wav_le(h + 4, 4);
    if (!memcmp(h, "data", 4)) {
      s->left = size;
      if (!source)
        return false;
      s->step = static_cast<uint64_t>(source) * (pitch > 0 ? pitch : 100) *
                65536 / (100 * rate);
      return true;
    }
    uint32_t skip = size + (size & 1);
    if (!memcmp(h, "fmt ", 4)) {
      if (size < 16 || read(fd, h, 16) != 16 || wav_le(h, 2) != 1)
        return false;
      source = wav_le(h + 4, 4);
      s->frame = wav_le(h + 12, 2);
      s->bits = wav_le(h + 14, 2);
      if ((s->bits != 8 && s->bits != 16) || s->frame < s->bits / 8 ||
          s->frame > 4)
        return false;
      skip -= 16;
    }
    if (lseek(fd, skip, SEEK_CUR) < 0)
      return false;
  }
  return false;
}

// The whole MIDI file at `path`, of at most `max` bytes, parsed for `bank`;
// null when it cannot be read or is not one.
inline SynthSong* synth_song_read(SynthBank* bank,
                                  const char* path,
                                  size_t max) {
  struct stat st;
  const int fd = path ? open(path, O_RDONLY) : -1;
  if (fd < 0)
    return nullptr;
  if (fstat(fd, &st) != 0 || st.st_size <= 0 ||
      static_cast<size_t>(st.st_size) > max) {
    close(fd);
    return nullptr;
  }
  const size_t size = st.st_size;
  uint8_t* data = static_cast<uint8_t*>(malloc(size));
  size_t got = 0;
  while (data && got < size) {
    const ssize_t n = read(fd, data + got, size - got);
    if (n <= 0)
      break;
    got += n;
  }
  close(fd);
  if (got != size) {
    free(data);
    return nullptr;
  }
  return synth_song_load(bank, data, size);
}
