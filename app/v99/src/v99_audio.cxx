#include "v99_audio.hxx"
#include "v99_lcd.hxx"

#include <cstring>

namespace {

// Addresses in the stock CHESS game image, as in v99_lcd.cxx.
auto const kPlayCh =
    reinterpret_cast<int (*)(int, const void*, int)>(0x38021aa0);
auto const kStopCh = reinterpret_cast<int (*)(uint32_t)>(0x38021bd0);
auto const kPlaying = reinterpret_cast<int (*)(uint32_t)>(0x38021c20);
auto const kMix = reinterpret_cast<int (*)(int16_t*, uint32_t)>(0x38021c64);
// Argument 1 mutes, 0 unmutes; picks the amplifier pin by board id (PA12 here).
auto const kAmpMute = reinterpret_cast<void (*)(int)>(0x38005c28);

auto const kOpenStream =
    reinterpret_cast<void* (*)(const char*, int, int, const void*, void*)>(
        0x38020934);
auto const kGetData = reinterpret_cast<uint8_t* (*)(void*)>(0x38020e88);
auto const kDataPtr = reinterpret_cast<int16_t* (*)(void*)>(0x38021078);
auto const kSend = reinterpret_cast<void (*)(void*)>(0x38020cf8);
// The stock sound stream's callback: three packets, bound to "speaker".
const void* const kStreamOps = reinterpret_cast<const void*>(0x38021614);

volatile uint8_t* const kTaskRun =
    reinterpret_cast<volatile uint8_t*>(0x200041e8);
void* volatile* const kDacStream =
    reinterpret_cast<void* volatile*>(0x200041e4);
void* volatile* const kDac = reinterpret_cast<void* volatile*>(0x200383f0);
volatile uint8_t* const kLevel =
    reinterpret_cast<volatile uint8_t*>(0x20043800 + 0x154);
volatile uint32_t* const kPortAOut =
    reinterpret_cast<volatile uint32_t*>(0x40020a24);

// The mixer multiplies by 1000 / kDivisor[level], after halving.
constexpr int32_t kDivisor[kV99AudioLevels] = {9898, 8484, 7070, 5656,
                                               4242, 2828, 1414, 1000};

constexpr int8_t kIndexStep[8] = {-1, -1, -1, -1, 2, 4, 6, 8};
constexpr int16_t kStep[89] = {
    7,     8,     9,     10,    11,    12,    13,    14,    16,    17,
    19,    21,    23,    25,    28,    31,    34,    37,    41,    45,
    50,    55,    60,    66,    73,    80,    88,    97,    107,   118,
    130,   143,   157,   173,   190,   209,   230,   253,   279,   307,
    337,   371,   408,   449,   494,   544,   598,   658,   724,   796,
    876,   963,   1060,  1166,  1282,  1411,  1552,  1707,  1878,  2066,
    2272,  2499,  2749,  3024,  3327,  3660,  4026,  4428,  4871,  5358,
    5894,  6484,  7132,  7845,  8630,  9493,  10442, 11487, 12635, 13899,
    15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767};

void* g_stream = nullptr;

int32_t clamp(int32_t v, int32_t lo, int32_t hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

}  // namespace

void v99_audio_encode(V99Sound* out,
                      uint32_t samples,
                      int16_t (*source)(uint32_t, uint32_t)) {
  std::memset(out, 0, offsetof(V99Sound, adpcm) + (samples + 1) / 2);
  std::memcpy(out->magic, "DFRMAUDIO_V01", 14);
  out->samples = samples;
  int32_t pred = 0, index = 0;
  for (uint32_t i = 0; i < samples; ++i) {
    const int32_t step = kStep[index];
    int32_t diff = source(i, samples) - pred;
    uint32_t code = 0;
    if (diff < 0) {
      code = 8;
      diff = -diff;
    }
    int32_t delta = step >> 3;
    for (int bit = 4, part = step; bit; bit >>= 1, part >>= 1) {
      if (diff >= part) {
        code |= static_cast<uint32_t>(bit);
        diff -= part;
        delta += part;
      }
    }
    pred = clamp(code & 8 ? pred - delta : pred + delta, -32768, 32767);
    index = clamp(index + kIndexStep[code & 7], 0, 88);
    out->adpcm[i / 2] |= static_cast<uint8_t>(i & 1 ? code : code << 4);
  }
}

bool v99_audio_running() {
  return *kDac && *kDacStream && *kTaskRun == 1;
}

bool v99_audio_play(uint32_t channel, const V99Sound* sound, bool forever) {
  // The stock call returns the channel, or 0 on a bad header.
  kPlayCh(static_cast<int>(channel), sound, forever ? 0 : 1);
  return kPlaying(channel) != 0;
}

void v99_audio_stop(uint32_t channel) {
  kStopCh(channel);
}

bool v99_audio_playing(uint32_t channel) {
  return kPlaying(channel) != 0;
}

void v99_audio_level(uint32_t level) {
  const uint32_t l = level < kV99AudioLevels ? level : kV99AudioLevels - 1;
  // Not the stock setter: it re-checksums the saved settings.
  *kLevel = static_cast<uint8_t>(l);
  kAmpMute(l == 0);
}

int32_t v99_audio_scaled(int32_t peak) {
  const uint32_t l = *kLevel < kV99AudioLevels ? *kLevel : kV99AudioLevels - 1;
  return peak / 2 * 1000 / kDivisor[l];
}

bool v99_audio_amp_on() {
  return !((*kPortAOut >> 12) & 1);
}

bool v99_audio_pcm_start() {
  if (g_stream)
    return true;
  // The task's own exit path: it closes its stream and returns.
  *kTaskRun = 0;
  v99_delay(200);
  static const char kName[] = "v99pcm";
  g_stream = kOpenStream(kName, 3, 0, kStreamOps, nullptr);
  return g_stream != nullptr;
}

uint32_t v99_audio_pcm_pump(void (*fill)(int16_t*, uint32_t)) {
  uint32_t sent = 0;
  for (uint8_t* d; g_stream && sent < 8 && (d = kGetData(g_stream)); ++sent) {
    int16_t* out = kDataPtr(d);
    kMix(out, kV99AudioPacket);
    fill(out, kV99AudioPacket);
    // Packet type (sound, any source), as the stock task sets it.
    *reinterpret_cast<uint32_t*>(d + 0x18) = 0x20002;
    kSend(d);
  }
  return sent;
}
