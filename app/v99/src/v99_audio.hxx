// Sound through the audio stack the stock CHESS game leaves running: its DAC at
// 8 kHz mono and its 8 channel ADPCM mixer.
#pragma once

#include <cstddef>
#include <cstdint>

constexpr uint32_t kV99AudioRate = 8000;
// One DAC packet; also the block the stock mixer renders.
constexpr uint32_t kV99AudioPacket = 384;
constexpr uint32_t kV99AudioLevels = 8;

// A stock mixer sound: this header, then IMA ADPCM, high nibble first, decoded
// from predictor 0 and step index 0.
struct V99Sound {
  char magic[14];  // "DFRMAUDIO_V01"
  uint16_t unused0;
  uint16_t unused1;
  uint16_t unused2;
  uint32_t samples;
  uint8_t unused3[20];
  uint8_t adpcm[1];
};
static_assert(offsetof(V99Sound, adpcm) == 44, "stock mixer header");

// Encode `samples` values of source(i) into `out`, which must be 4-byte aligned
// and hold 44 + (samples + 1) / 2 bytes.
void v99_audio_encode(V99Sound* out,
                      uint32_t samples,
                      int16_t (*source)(uint32_t i, uint32_t samples));

// The stock sound task and DAC stream exist.
bool v99_audio_running();
// Play on a mixer channel (0-7) once, or forever.
bool v99_audio_play(uint32_t channel, const V99Sound* sound, bool forever);
void v99_audio_stop(uint32_t channel);
bool v99_audio_playing(uint32_t channel);

// Stock volume 0-7, not saved; 0 also switches the speaker amplifier off.
void v99_audio_level(uint32_t level);
// Peak the mixer gives a sample of `peak` at the current level.
int32_t v99_audio_scaled(int32_t peak);
bool v99_audio_amp_on();

// Raw PCM: stop the stock sound task and feed the DAC ourselves. There is no
// way back short of reset.
bool v99_audio_pcm_start();
// Send every packet the DAC has room for: the stock mixer's output, with
// fill() applied on top. Returns how many were sent; call at least every 100
// ms.
uint32_t v99_audio_pcm_pump(void (*fill)(int16_t* out, uint32_t samples));
