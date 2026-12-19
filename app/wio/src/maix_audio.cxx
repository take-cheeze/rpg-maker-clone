// RGSS::Audio on the Maix Amigo: the game's WAV sound effects and MIDI music,
// mixed to the ES8374 codec over I2S0.
//
// Core 0 (the engine) reads every file and allocates; it hands the mixer what
// to play through a queue and frees what comes back through another. The mixer
// is the DMA-done interrupt on core 1 -- it may interrupt a panel flush -- and
// never touches the SD card or the heap.
//
// MAIX_AUDIO_STAGE, for bringing the board up one step at a time: 1 codec and
// a beeping test tone only, 2 sound effects too, 3 (default) music too.

#ifdef MAIX_WITH_SD

#ifndef MAIX_FLUSH_ON_CORE1
#error "maix_audio needs core 1, which MAIX_FLUSH_ON_CORE1 starts"
#endif

#ifndef MAIX_AUDIO_STAGE
#define MAIX_AUDIO_STAGE 3
#endif
// Codec volume, 0..96 (1 dB steps).
#ifndef MAIX_AUDIO_VOLUME
#define MAIX_AUDIO_VOLUME 80
#endif

// The standard headers first: Arduino.h's min and max macros break them.
#include <atomic>
#include <new>
#include <string>

#include <strings.h>

#include <Arduino.h>
#include <dmac.h>
#include <fpioa.h>
#include <i2s.h>
#include <plic.h>
#include <sysctl.h>

#include "audio_files.h"
#include "maix.hxx"
#include "maix_es8374.h"
#include "maix_flash.h"
#include "midi_synth.h"
#include "rgss_audio.hxx"

namespace {

constexpr uint32_t kRate = Synth::kRate;
constexpr size_t kBlock = 512;  // 23 ms; two are in flight
constexpr int kVoices = 4;
constexpr size_t kMaxSong = 256 * 1024;
constexpr uint32_t kMaxSound = 1024 * 1024;
// Where scripts/maix/sound_bank.bash puts the bank, and the flash's size.
constexpr uint32_t kBankAt = 0x600000;
constexpr uint32_t kFlashSize = 0x1000000;
constexpr int32_t kToneLevel = 6000;
constexpr uint32_t kToneHz = 1000;
constexpr dmac_channel_number_t kDma = DMAC_CHANNEL5;  // the LCD has 3
constexpr uint8_t kMclkPin = 13, kSclkPin = 21, kWsPin = 18, kDoutPin = 34;

// A queue with one writing and one reading side.
template <class T, uint32_t N>
struct Ring {
  T items[N];
  std::atomic<uint32_t> head{0}, tail{0};
  bool push(const T& v) {
    const uint32_t h = head.load(std::memory_order_relaxed);
    if (h - tail.load(std::memory_order_acquire) == N)
      return false;
    items[h % N] = v;
    head.store(h + 1, std::memory_order_release);
    return true;
  }
  bool pop(T* v) {
    const uint32_t t = tail.load(std::memory_order_relaxed);
    if (t == head.load(std::memory_order_acquire))
      return false;
    *v = items[t % N];
    tail.store(t + 1, std::memory_order_release);
    return true;
  }
};

struct Sound {
  uint8_t* data;  // malloc'd by core 0, freed by it
  uint32_t left;  // bytes of samples
  uint32_t step;  // source frames per output sample, 16.16
  uint8_t frame, bits;
  int volume;  // 0..100
};

struct Command {
  enum Kind {
    kSound,
    kStopSounds,
    kPlay,
    kJingle,
    kStop,
    kStopJingle,
    kVolume
  } kind;
  Sound sound;
  SynthSong* song;
  int volume, tempo, fade_ms;
};

// What the mixer is done with.
struct Done {
  uint8_t* data;
  SynthSong* song;
};

struct Voice {
  Sound sound;
  uint32_t age;
  uint64_t pos;  // frames, 16.16
  bool busy;
};

Ring<Command, 16> g_commands;
Ring<Done, 64> g_done;
Voice g_voices[kVoices];
SynthBank* g_bank;
Synth* g_synth;
std::string g_dir;

uint32_t g_out[2][kBlock * 2];  // L, R
int g_next;                     // the buffer mixed and waiting
std::atomic<bool> g_start{false};
bool g_started;  // core 1 only

// Statistics: the mixer writes, core 0 reads.
std::atomic<uint32_t> g_blocks{0}, g_worst_us{0}, g_busy_us{0};
std::atomic<uint32_t> g_music_ms{0};

void give_back(uint8_t* data, SynthSong* song) {
  // Sized for everything core 0 can have outstanding, so it does not fill.
  g_done.push(Done{data, song});
}

void stop_voice(Voice* v) {
  give_back(v->sound.data, nullptr);
  v->busy = false;
}

void start_voice(const Sound& s) {
  static uint32_t age = 0;
  Voice* use = &g_voices[0];
  for (Voice& v : g_voices) {
    if (!v.busy) {
      use = &v;
      break;
    }
    if (v.age < use->age)
      use = &v;  // all busy: the oldest gives way
  }
  if (use->busy)
    stop_voice(use);
  use->sound = s;
  use->age = ++age;
  use->pos = 0;
  use->busy = true;
}

// The voice's next sample, its first channel, -32768..32767.
int next_sample(Voice* v) {
  const Sound& s = v->sound;
  const uint64_t at = (v->pos >> 16) * s.frame;
  if (at + s.frame > s.left) {
    stop_voice(v);
    return 0;
  }
  v->pos += s.step;
  const uint8_t* p = s.data + at;
  const int sample =
      s.bits == 8 ? (p[0] - 128) * 256 : static_cast<int16_t>(p[0] | p[1] << 8);
  return sample * s.volume / 100;
}

void take_finished() {
  while (SynthSong* song = g_synth ? g_synth->take_finished() : nullptr)
    give_back(nullptr, song);
}

void apply(const Command& c) {
  switch (c.kind) {
    case Command::kSound:
      start_voice(c.sound);
      break;
    case Command::kStopSounds:
      for (Voice& v : g_voices)
        if (v.busy)
          stop_voice(&v);
      break;
    case Command::kPlay:
      g_synth->play(c.song, c.volume, c.tempo, c.fade_ms);
      break;
    case Command::kJingle:
      g_synth->jingle(c.song, c.volume, c.tempo, c.fade_ms);
      break;
    case Command::kStop:
      g_synth->stop(c.fade_ms);
      break;
    case Command::kStopJingle:
      g_synth->stop_jingle(c.fade_ms);
      break;
    case Command::kVolume:
      g_synth->volume(c.volume);
      break;
  }
  take_finished();
}

void mix(uint32_t* out) {
  static int32_t music[kBlock];
  static int32_t gain = 256;  // Q8
  Command c;
  while (g_commands.pop(&c))
    apply(c);
  memset(music, 0, sizeof(music));
  if (g_synth) {
    g_synth->render(music, kBlock);
    g_music_ms.store(g_synth->position_ms());
    take_finished();
  }
#if MAIX_AUDIO_STAGE == 1
  // A second on, a second off.
  static uint32_t phase = 0, samples = 0;
#endif
  for (size_t i = 0; i < kBlock; ++i) {
    int32_t sum = music[i] / 2;
#if MAIX_AUDIO_STAGE == 1
    phase += static_cast<uint32_t>((uint64_t{kToneHz} << 32) / kRate);
    if (samples++ / kRate % 2 == 0)
      sum += phase & 0x80000000u ? kToneLevel : -kToneLevel;
#endif
    for (Voice& v : g_voices)
      if (v.busy)
        sum += next_sample(&v) >> 1;
    // Limiter: a peak turns the gain down at once, and it creeps back up.
    const int32_t peak = sum < 0 ? -sum : sum;
    if (static_cast<int64_t>(peak) * gain > 32000 << 8)
      gain = (32000 << 8) / peak;
    else if (gain < 256)
      ++gain;
    const uint16_t level = static_cast<uint16_t>(
        static_cast<int32_t>((static_cast<int64_t>(sum) * gain) >> 8));
    out[2 * i] = out[2 * i + 1] = level;
  }
}

void send_block(const uint32_t* block) {
  dmac_set_single_mode(kDma, block, (void*)(&i2s[I2S_DEVICE_0]->txdma),
                       DMAC_ADDR_INCREMENT, DMAC_ADDR_NOCHANGE, DMAC_MSIZE_1,
                       DMAC_TRANS_WIDTH_32, kBlock * 2);
}

// Starts the mixed buffer at once, then mixes the other while it plays.
int on_dma_done(void*) {
  send_block(g_out[g_next]);
  g_next ^= 1;
  const uint32_t began = micros();
  mix(g_out[g_next]);
  const uint32_t took = micros() - began;
  g_busy_us += took;
  if (took > g_worst_us.load())
    g_worst_us.store(took);
  ++g_blocks;
  return 0;
}

// Frees what the mixer is done with.
void reap() {
  Done d;
  while (g_done.pop(&d)) {
    free(d.data);
    synth_song_free(d.song);
  }
}

bool push_command(const Command& c) {
  reap();
  if (g_commands.push(c))
    return true;
  Serial.println("maix-audio: the mixer is not taking sounds");
  free(c.sound.data);
  synth_song_free(c.song);
  return false;
}

void send(Command::Kind kind,
          SynthSong* song = nullptr,
          int volume = 0,
          int tempo = 100,
          int fade_ms = 0) {
  push_command(Command{kind, Sound{}, song, volume, tempo, fade_ms});
}

// A file that does not load silences the music, as a missing one should.
SynthSong* load_song(const char* path) {
  const uint32_t t0 = millis();
  SynthSong* song = synth_song_read(g_bank, path, kMaxSong);
  if (song)
    Serial.printf("maix-audio: music %s (%u ms to load)\n", path,
                  static_cast<unsigned>(millis() - t0));
  else
    Serial.printf("maix-audio: cannot play %s\n", path ? path : "(no file)");
  return song;
}

void bgm_play(const char* path, int volume, int pitch, int, int fadein_ms) {
  if (g_synth)
    send(Command::kPlay, load_song(path), volume, pitch, fadein_ms);
}
void bgm_volume(int volume) {
  if (g_synth)
    send(Command::kVolume, nullptr, volume);
}
void bgm_stop() {
  if (g_synth)
    send(Command::kStop);
}
void bgm_fade(int ms) {
  if (g_synth)
    send(Command::kStop, nullptr, 0, 100, ms);
}
int bgm_pos() {
  return static_cast<int>(g_music_ms.load());
}
void me_play(const char* path, int volume, int pitch, int fadein_ms) {
  if (g_synth)
    send(Command::kJingle, load_song(path), volume, pitch, fadein_ms);
}
void me_stop() {
  if (g_synth)
    send(Command::kStopJingle);
}
void me_fade(int ms) {
  if (g_synth)
    send(Command::kStopJingle, nullptr, 0, 100, ms);
}

#if MAIX_AUDIO_STAGE >= 2
// `name` is the game's own (RGSS_AUDIO_SE_PATHLESS), so one open finds the file
// instead of a lookup per extension.
void se_play(const char* name, int volume, int pitch, int) {
  const size_t len = strlen(name);
  const bool has_ext = len > 4 && !strcasecmp(name + len - 4, ".wav");
  const std::string path = g_dir + "/Sound/" + name + (has_ext ? "" : ".wav");
  const uint32_t t0 = millis();
  const int fd = open(path.c_str(), O_RDONLY);
  if (fd < 0) {
    Serial.printf("maix-audio: no sound %s\n", path.c_str());
    return;
  }
  Sound s = {};
  s.volume = volume < 0 ? 0 : volume > 100 ? 100 : volume;
  if (!wav_open(fd, pitch, kRate, &s) || s.left > kMaxSound) {
    Serial.printf("maix-audio: %s: not 8 or 16-bit PCM under 1 MB\n",
                  path.c_str());
    close(fd);
    return;
  }
  s.data = static_cast<uint8_t*>(malloc(s.left ? s.left : 1));
  uint32_t got = 0;
  while (s.data && got < s.left) {
    const ssize_t n = read(fd, s.data + got, s.left - got);
    if (n <= 0)
      break;
    got += n;
  }
  close(fd);
  if (!s.data) {
    Serial.printf("maix-audio: %s: out of memory\n", path.c_str());
    return;
  }
  s.left = got;  // a short file plays what it has
  if (push_command(Command{Command::kSound, s, nullptr, 0, 0, 0}))
    Serial.printf("maix-audio: sound %s, %u bytes, %u ms\n", path.c_str(),
                  static_cast<unsigned>(got),
                  static_cast<unsigned>(millis() - t0));
}
#else
void se_play(const char*, int, int, int) {}
#endif

void se_stop() {
  send(Command::kStopSounds);
}

// Once a frame: frees finished files and, every ten seconds, reports the mixer.
void update() {
  reap();
  static uint32_t next = 0;
  if (static_cast<int32_t>(millis() - next) < 0)
    return;
  next = millis() + 10000;
  const uint32_t blocks = g_blocks.load();
  static uint32_t last_blocks = 0, last_busy = 0;
  const uint32_t n = blocks - last_blocks;
  const uint32_t busy = g_busy_us.load() - last_busy;
  last_blocks = blocks;
  last_busy += busy;
  // About 430 blocks in ten seconds; none means the DMA or I2S clock stopped.
  Serial.printf("maix-audio: %u blocks, mixer load %u%%, worst %u us\n",
                static_cast<unsigned>(n),
                n ? static_cast<unsigned>(uint64_t{busy} * kRate /
                                          (uint64_t{n} * kBlock * 10000))
                  : 0,
                static_cast<unsigned>(g_worst_us.exchange(0)));
}

int midi_available() {
  return g_synth != nullptr;
}

bool bank_read(void*, uint32_t off, void* dst, size_t n) {
  return off <= kFlashSize - kBankAt && n <= kFlashSize - kBankAt - off &&
         maix_flash_read(kBankAt + off, dst, n);
}

void synth_begin() {
  const uint32_t id = maix_flash_init();
  Serial.printf("maix-audio: flash id %06x\n", static_cast<unsigned>(id));
  if (id == 0 || id == 0xFFFFFF)
    return;
  g_bank = synth_bank_open(bank_read, nullptr);
  if (g_bank)
    g_synth = new (std::nothrow) Synth(g_bank);
  Serial.println(g_synth ? "maix-audio: sound bank ok"
                         : "maix-audio: no sound bank in flash, no music");
}

void i2s_begin() {
  fpioa_set_function(kMclkPin, FUNC_I2S0_MCLK);
  fpioa_set_function(kSclkPin, FUNC_I2S0_SCLK);
  fpioa_set_function(kWsPin, FUNC_I2S0_WS);
  fpioa_set_function(kDoutPin, FUNC_I2S0_OUT_D2);
  // Data output 2 is channel 2: two bits a channel in the mask.
  i2s_init(I2S_DEVICE_0, I2S_TRANSMITTER, 0x30);
  i2s_tx_channel_config(I2S_DEVICE_0, I2S_CHANNEL_2, RESOLUTION_16_BIT,
                        SCLK_CYCLES_32, TRIGGER_LEVEL_4, STANDARD_MODE);
  i2s_set_dma_divide_16(I2S_DEVICE_0, 0);
  i2s_set_sample_rate(I2S_DEVICE_0, kRate);
  // MCLK = PLL2 / (2 * (threshold + 1)), 256 times the rate from the
  // framework's 45.1584 MHz PLL2.
  const uint32_t pll2 = sysctl_pll_get_freq(SYSCTL_PLL2);
  const uint32_t divider = (pll2 + kRate * 256) / (2 * kRate * 256);
  sysctl_clock_set_threshold(SYSCTL_THRESHOLD_I2S0_M, divider - 1);
  Serial.printf(
      "maix-audio: i2s PLL2 %u, MCLK %u, rate %u\n",
      static_cast<unsigned>(pll2), static_cast<unsigned>(pll2 / (2 * divider)),
      static_cast<unsigned>(sysctl_clock_get_freq(SYSCTL_CLOCK_I2S0) / 64));
}

}  // namespace

// Called by core 1's loop (maix_display.cxx): the interrupt is that core's.
extern "C" void maix_audio_core1_poll(void) {
  if (g_started || !g_start.load(std::memory_order_acquire))
    return;
  g_started = true;
  plic_init();
  sysctl_enable_irq();
  dmac_irq_register(kDma, on_dma_done, nullptr, 1);
  sysctl_dma_select(static_cast<sysctl_dma_channel_t>(kDma),
                    SYSCTL_DMA_SELECT_I2S0_TX_REQ);
  send_block(g_out[0]);  // silence
  g_next = 1;
}

void maix_audio_install(const char* game_dir) {
  g_dir = game_dir;
  Serial.printf("maix-audio: stage %d\n", MAIX_AUDIO_STAGE);
#if MAIX_AUDIO_STAGE >= 3
  synth_begin();
#endif
  i2s_begin();  // the codec is clocked from here
  if (!maix_es8374_init(MAIX_AUDIO_VOLUME)) {
    Serial.println("maix-audio: no sound, the codec did not set up");
    return;
  }
  Serial.println("maix-audio: codec ok");
  g_start.store(true, std::memory_order_release);
  delay(100);
  Serial.printf("maix-audio: mixer %s\n",
                g_blocks.load() ? "running" : "NOT running (no DMA interrupt)");

  static RgssAudioBackend backend = {};
  backend.bgm_play = bgm_play;
  backend.bgm_volume = bgm_volume;
  backend.bgm_stop = bgm_stop;
  backend.bgm_fade = bgm_fade;
  backend.bgm_pos = bgm_pos;
  backend.me_play = me_play;
  backend.me_stop = me_stop;
  backend.me_fade = me_fade;
  backend.se_play = se_play;
  backend.se_stop = se_stop;
  backend.update = update;
  backend.midi_available = midi_available;
  backend.flags = RGSS_AUDIO_MIDI_ONLY | RGSS_AUDIO_SE_PATHLESS;
  rgss_audio_install_backend(&backend);
}

#endif  // MAIX_WITH_SD
