// One task feeds the DAC on GPIO25 and owns the voices; the engine task only
// sends it opened files and the tone's frequency.

#include "m5core_audio.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include <atomic>
#include <new>

#include "Arduino.h"
#include "cardputer_sd.h"
#include "driver/dac_continuous.h"
#include "esp_log.h"
#include "esp_partition.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "midi_synth.h"
#include "rgss_audio.hxx"

extern "C" const RgssAudioBackend* wio_audio_backend(void);

namespace {

constexpr const char* kTag = "[Cardputer]";
constexpr uint32_t kRate = 22050;
constexpr int kVoices = 3;
constexpr size_t kBlock = 256;
// DAC samples per mixed one: the noise of 8 bits spreads above hearing.
constexpr int kOver = 4;
// Gain before the limiter, Q8: the DAC has 8 bits, so use them.
constexpr int32_t kGain = 3 << 7;  // 1.5
constexpr size_t kRead = 1024;
// A music file's size limit; the whole of it sits in the heap while it plays.
constexpr size_t kMaxSong = 128 * 1024;
// DAC steps either side of the middle. The speaker is loud: music stays low.
constexpr int kToneLevel = 12;

struct Sound {
  int fd;         // -1: stop every voice
  uint32_t left;  // bytes of samples still in the file
  uint32_t step;  // source frames per output sample, 16.16
  uint8_t frame;  // bytes
  uint8_t bits;
  int volume;  // 0..100
};

// What the engine task asks of the mixer.
struct Command {
  enum Kind {
    kSound,
    kPlay,
    kJingle,
    kStop,
    kStopJingle,
    kVolume,
    kPause
  } kind;
  Sound sound;
  SynthSong* song;
  int volume, tempo, fade_ms;
};

struct Voice {
  Sound sound;
  uint32_t age;
  uint32_t pos;   // 16.16, into buf
  uint32_t have;  // bytes in buf
  uint8_t buf[kRead];
  bool busy;
};

dac_continuous_handle_t g_dac;
QueueHandle_t g_queue;
TaskHandle_t g_task;
SemaphoreHandle_t g_paused;
std::atomic<uint32_t> g_tone_step{0};  // phase per output sample, 32-bit turn
Voice g_voices[kVoices];
// Null without a sound bank: then the music is wio_audio.cxx's square wave.
SynthBank* g_bank;
Synth* g_synth;
std::atomic<uint32_t> g_music_ms{0};

void release(Voice* v) {
  close(v->sound.fd);
  v->busy = false;
}

void start(const Sound& s) {
  static uint32_t age = 0;
  if (s.fd < 0) {
    for (Voice& v : g_voices)
      if (v.busy)
        release(&v);
    return;
  }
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
    release(use);
  use->sound = s;
  use->age = ++age;
  use->pos = use->have = 0;
  use->busy = true;
}

// The voice's next sample, -32768..32767 before volume; ends the voice when the
// file runs out.
int next(Voice* v) {
  const Sound& s = v->sound;
  uint32_t at = (v->pos >> 16) * s.frame;
  while (at + s.frame > v->have) {
    const size_t want = v->sound.left < kRead ? v->sound.left : kRead;
    const size_t whole = want - want % s.frame;
    const ssize_t n = whole ? read(s.fd, v->buf, whole) : 0;
    if (n < s.frame) {
      if (n < 0)
        ESP_LOGE(kTag, "audio: read: %s", strerror(errno));
      release(v);
      return 0;
    }
    v->pos -= (v->have / s.frame) << 16;
    v->have = n;
    v->sound.left -= n;
    at = (v->pos >> 16) * s.frame;
  }
  v->pos += s.step;
  const uint8_t* p = v->buf + at;  // the first channel only
  const int sample =
      s.bits == 8 ? (p[0] - 128) * 256 : static_cast<int16_t>(p[0] | p[1] << 8);
  return sample * s.volume / 100;
}

void apply(const Command& c) {
  switch (c.kind) {
    case Command::kSound:
      start(c.sound);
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
    case Command::kPause:
      dac_continuous_disable(g_dac);
      xSemaphoreGive(g_paused);
      ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
      dac_continuous_enable(g_dac);
      break;
  }
}

void mix_task(void*) {
  static uint8_t out[kBlock * kOver];
  uint32_t phase = 0;
  // The DAC rests at 0 and climbs to the middle only while something sounds:
  // a jump between the two is an audible pop.
  int bias = 0;
  static int32_t music[kBlock];
  int32_t error = 0;  // what the last sample lost to 8 bits, carried on
  int32_t gain = kGain, last = 0;
  int64_t busy_us = 0, blocks = 0;
  for (;;) {
    Command c;
    while (xQueueReceive(g_queue, &c, 0) == pdTRUE)
      apply(c);
    const int64_t began = esp_timer_get_time();
    memset(music, 0, sizeof(music));
    const bool playing = g_synth && g_synth->sounding();
    if (g_synth) {
      g_synth->render(music, kBlock);
      g_music_ms.store(g_synth->position_ms());
      while (SynthSong* done = g_synth->take_finished())
        synth_song_free(done);
    }
    const uint32_t tone_step = g_tone_step.load();
    for (size_t i = 0; i < kBlock; ++i) {
      bool live = tone_step != 0 || playing;
      int32_t mix = music[i] / 2;  // 16-bit scale, as the others
      if (tone_step) {
        phase += tone_step;
        mix += phase & 0x80000000u ? kToneLevel * 256 : -kToneLevel * 256;
      }
      for (Voice& v : g_voices)
        if (v.busy) {
          live = true;
          mix += next(&v) >> 1;  // half scale
        }
      // Limiter: a peak turns the gain down at once, and it creeps back up.
      const int32_t peak = mix < 0 ? -mix : mix;
      if (static_cast<int64_t>(peak) * gain > 32000 << 8)
        gain = (32000 << 8) / peak;
      else if (gain < kGain)
        ++gain;
      const int32_t level =
          static_cast<int32_t>((static_cast<int64_t>(mix) * gain) >> 8);
      if (live && bias < 128)
        ++bias;
      else if (!live && bias > 0)
        --bias;
      for (int k = 1; k <= kOver; ++k) {
        const int32_t fine =
            (bias << 8) + last + (level - last) * k / kOver + error;
        const int32_t value = fine >> 8;
        error = fine & 0xFF;
        out[i * kOver + k - 1] = value < 0 ? 0 : value > 255 ? 255 : value;
      }
      last = level;
    }
    if (playing) {
      busy_us += esp_timer_get_time() - began;
      // Every 30 s of music: the share of real time the synth takes.
      if (++blocks == 30 * kRate / kBlock) {
        ESP_LOGI(kTag, "audio: mixer load %d%%",
                 static_cast<int>(busy_us * kRate / (blocks * kBlock * 10000)));
        busy_us = blocks = 0;
      }
    }
    const esp_err_t err =
        dac_continuous_write(g_dac, out, sizeof(out), nullptr, -1);
    if (err != ESP_OK) {
      ESP_LOGE(kTag, "audio: dac: %s", esp_err_to_name(err));
      vTaskDelay(pdMS_TO_TICKS(1000));
    }
  }
}

uint32_t le(const uint8_t* p, int n) {
  uint32_t v = 0;
  while (n--)
    v = v << 8 | p[n];
  return v;
}

// Leaves fd at the samples. PCM, 8 or 16 bits.
bool wav_open(int fd, int pitch, Sound* s) {
  uint8_t h[16];
  if (read(fd, h, 12) != 12 || memcmp(h, "RIFF", 4) || memcmp(h + 8, "WAVE", 4))
    return false;
  uint32_t rate = 0;
  while (read(fd, h, 8) == 8) {
    const uint32_t size = le(h + 4, 4);
    if (!memcmp(h, "data", 4)) {
      s->left = size;
      if (!rate)
        return false;
      s->step = static_cast<uint64_t>(rate) * (pitch > 0 ? pitch : 100) *
                65536 / (100 * kRate);
      return true;
    }
    uint32_t skip = size + (size & 1);
    if (!memcmp(h, "fmt ", 4)) {
      if (size < 16 || read(fd, h, 16) != 16 || le(h, 2) != 1)
        return false;
      rate = le(h + 4, 4);
      s->frame = le(h + 12, 2);
      s->bits = le(h + 14, 2);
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

void send(const Command& c) {
  if (xQueueSend(g_queue, &c, pdMS_TO_TICKS(100)) == pdTRUE)
    return;
  ESP_LOGE(kTag, "audio: the mixer is not taking sounds");
  if (c.kind == Command::kSound && c.sound.fd >= 0)
    close(c.sound.fd);
  synth_song_free(c.song);
}

void send(const Sound& s) {
  send(Command{Command::kSound, s, nullptr, 0, 0, 0});
}

void send(Command::Kind kind,
          SynthSong* song = nullptr,
          int volume = 0,
          int tempo = 100,
          int fade_ms = 0) {
  send(Command{kind, Sound{}, song, volume, tempo, fade_ms});
}

// The engine task reads the file, so the mixer never waits on the card. `path`
// is the engine's (/rom); null when it is not a MIDI file the synth takes.
SynthSong* load_song(const char* path) {
  struct stat st;
  const int fd = path ? open(path, O_RDONLY) : -1;
  if (fd < 0 || fstat(fd, &st) != 0 || st.st_size <= 0 ||
      static_cast<size_t>(st.st_size) > kMaxSong) {
    ESP_LOGW(kTag, "audio: cannot play %s", path ? path : "(no file)");
    if (fd >= 0)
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
  SynthSong* song = nullptr;
  if (got == size)
    song = synth_song_load(g_bank, data, size);
  else
    free(data);
  if (!song)
    ESP_LOGW(kTag, "audio: %s did not load", path);
  return song;
}

// A file that does not load silences the music, as a missing one should.
void bgm_play(const char* path, int volume, int pitch, int, int fadein_ms) {
  send(Command::kPlay, load_song(path), volume, pitch, fadein_ms);
}
void bgm_volume(int volume) {
  send(Command::kVolume, nullptr, volume);
}
void bgm_stop() {
  send(Command::kStop);
}
void bgm_fade(int ms) {
  send(Command::kStop, nullptr, 0, 100, ms);
}
int bgm_pos() {
  return static_cast<int>(g_music_ms.load());
}
void me_play(const char* path, int volume, int pitch, int fadein_ms) {
  send(Command::kJingle, load_song(path), volume, pitch, fadein_ms);
}
void me_stop() {
  send(Command::kStopJingle);
}
void me_fade(int ms) {
  send(Command::kStopJingle, nullptr, 0, 100, ms);
}

bool bank_read(void* ctx, uint32_t off, void* dst, size_t n) {
  return esp_partition_read(static_cast<const esp_partition_t*>(ctx), off, dst,
                            n) == ESP_OK;
}

void synth_begin() {
  const esp_partition_t* part = esp_partition_find_first(
      ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_ANY, "bank");
  g_bank = part ? synth_bank_open(bank_read, const_cast<esp_partition_t*>(part))
                : nullptr;
  if (g_bank)
    g_synth = new (std::nothrow) Synth(g_bank);
  if (!g_synth)
    ESP_LOGW(kTag, "audio: no sound bank flashed, the music is a buzzer");
}

// `name` is the game's own (RGSS_AUDIO_SE_PATHLESS), so one open finds the file
// instead of a lookup per extension. The path skips /rom, whose descriptor
// table is the engine task's alone.
void se_play(const char* name, int volume, int pitch, int) {
  char path[256];
  const size_t len = strlen(name);
  const bool has_ext = len > 4 && !strcasecmp(name + len - 4, ".wav");
  snprintf(path, sizeof(path), "%s/rpg2k/Sound/%s%s", kCardMount, name,
           has_ext ? "" : ".wav");
  Sound s = {};
  s.fd = open(path, O_RDONLY);
  if (s.fd < 0) {
    ESP_LOGW(kTag, "audio: %s: %s", path, strerror(errno));
    return;
  }
  s.volume = volume < 0 ? 0 : volume > 100 ? 100 : volume;
  if (!wav_open(s.fd, pitch, &s)) {
    ESP_LOGW(kTag, "audio: %s: not 8 or 16-bit PCM", path);
    close(s.fd);
    return;
  }
  send(s);
}

void se_stop() {
  Sound s = {};
  s.fd = -1;
  send(s);
}

bool dac_begin() {
  dac_continuous_config_t config = {};
  config.chan_mask = DAC_CHANNEL_MASK_CH0;  // GPIO25
  config.desc_num = 6;
  config.buf_size = 2048;  // two DMA bytes a sample: 70 ms buffered in all
  config.freq_hz = kRate * kOver;
  config.clk_src = DAC_DIGI_CLK_SRC_DEFAULT;
  config.chan_mode = DAC_CHANNEL_MODE_SIMUL;
  esp_err_t err = dac_continuous_new_channels(&config, &g_dac);
  if (err == ESP_OK)
    err = dac_continuous_enable(g_dac);
  if (err != ESP_OK)
    ESP_LOGE(kTag, "audio: dac: %s", esp_err_to_name(err));
  return err == ESP_OK;
}

}  // namespace

// wio_audio.cxx's tone(); it never passes a duration.
void tone(uint8_t, unsigned int frequency, unsigned long) {
  g_tone_step.store((static_cast<uint64_t>(frequency) << 32) / kRate);
}

void noTone(uint8_t) {
  g_tone_step.store(0);
}

void m5core_audio_install() {
  g_queue = xQueueCreate(8, sizeof(Command));
  g_paused = xSemaphoreCreateBinary();
  synth_begin();
  // Above the engine and on the other core, so a slow frame does not starve it.
  if (!g_queue || !dac_begin() ||
      xTaskCreatePinnedToCore(mix_task, "audio", 6144, nullptr, 6, &g_task,
                              0) != pdPASS) {
    ESP_LOGE(kTag, "audio: no sound, the mixer did not start");
    return;
  }
  RgssAudioBackend backend = *wio_audio_backend();
  backend.se_play = se_play;
  backend.se_stop = se_stop;
  if (g_synth) {
    backend.bgm_play = bgm_play;
    backend.bgm_volume = bgm_volume;
    backend.bgm_stop = bgm_stop;
    backend.bgm_fade = bgm_fade;
    backend.bgm_pos = bgm_pos;
    backend.me_play = me_play;
    backend.me_stop = me_stop;
    backend.me_fade = me_fade;
  }
  rgss_audio_install_backend(&backend);
}

void m5core_audio_pause() {
  if (!g_task)
    return;
  send(Command::kPause);
  if (xSemaphoreTake(g_paused, pdMS_TO_TICKS(1000)) != pdTRUE)
    ESP_LOGE(kTag, "audio: the mixer did not pause");
}

void m5core_audio_resume() {
  if (g_task)
    xTaskNotifyGive(g_task);
}
