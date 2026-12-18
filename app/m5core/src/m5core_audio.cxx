// One task feeds the DAC on GPIO25 and owns the voices; the engine task only
// sends it opened files and the tone's frequency.

#include "m5core_audio.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include <atomic>

#include "Arduino.h"
#include "cardputer_sd.h"
#include "driver/dac_continuous.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "rgss_audio.hxx"

extern "C" const RgssAudioBackend* wio_audio_backend(void);

namespace {

constexpr const char* kTag = "[Cardputer]";
constexpr uint32_t kRate = 22050;
constexpr int kVoices = 3;
constexpr size_t kBlock = 256;
constexpr size_t kRead = 1024;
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
std::atomic<uint32_t> g_tone_step{0};  // phase per output sample, 32-bit turn
Voice g_voices[kVoices];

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

void mix_task(void*) {
  static uint8_t out[kBlock];
  uint32_t phase = 0;
  // The DAC rests at 0 and climbs to the middle only while something sounds:
  // a jump between the two is an audible pop.
  int bias = 0;
  for (;;) {
    Sound s;
    while (xQueueReceive(g_queue, &s, 0) == pdTRUE)
      start(s);
    const uint32_t tone_step = g_tone_step.load();
    for (size_t i = 0; i < kBlock; ++i) {
      bool live = tone_step != 0;
      int mix = 0;
      if (tone_step) {
        phase += tone_step;
        mix = phase & 0x80000000u ? kToneLevel : -kToneLevel;
      }
      for (Voice& v : g_voices)
        if (v.busy) {
          live = true;
          mix += next(&v) >> 9;  // half scale
        }
      if (live && bias < 128)
        ++bias;
      else if (!live && bias > 0)
        --bias;
      const int value = bias + mix;
      out[i] = value < 0 ? 0 : value > 255 ? 255 : value;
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

void send(const Sound& s) {
  if (xQueueSend(g_queue, &s, pdMS_TO_TICKS(100)) == pdTRUE)
    return;
  ESP_LOGE(kTag, "audio: the mixer is not taking sounds");
  if (s.fd >= 0)
    close(s.fd);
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
  config.desc_num = 4;
  config.buf_size = 1024;  // two DMA bytes a sample: 93 ms buffered in all
  config.freq_hz = kRate;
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
  g_queue = xQueueCreate(4, sizeof(Sound));
  // Above the engine and on the other core, so a slow frame does not starve it.
  if (!g_queue || !dac_begin() ||
      xTaskCreatePinnedToCore(mix_task, "audio", 3072, nullptr, 6, nullptr,
                              0) != pdPASS) {
    ESP_LOGE(kTag, "audio: no sound, the mixer did not start");
    return;
  }
  RgssAudioBackend backend = *wio_audio_backend();
  backend.se_play = se_play;
  backend.se_stop = se_stop;
  rgss_audio_install_backend(&backend);
}
