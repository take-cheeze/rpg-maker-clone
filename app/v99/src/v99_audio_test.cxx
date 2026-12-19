// Sound test for the V99, loaded from the card. Every step is on screen before
// it runs, so a hang names itself.
#include "v99_audio.hxx"
#include "v99_lcd.hxx"
#include "wio.hxx"

namespace {

constexpr uint32_t kSamples = 22 * kV99AudioPacket;  // about a second
constexpr int16_t kPeak = 8000;
volatile uint32_t* const kPortA =
    reinterpret_cast<volatile uint32_t*>(0x40020a20);

alignas(4) uint8_t g_sound[44 + kSamples / 2];

// 500 Hz sine at 8 kHz, faded in and out so it does not click.
int16_t tone(uint32_t i, uint32_t samples) {
  static const int16_t kSine[16] = {0,     3061,  5657,  7391,  8000,  7391,
                                    5657,  3061,  0,     -3061, -5657, -7391,
                                    -8000, -7391, -5657, -3061};
  static_assert(kPeak == 8000, "kSine");
  constexpr uint32_t kFade = 256;
  const uint32_t left = samples - 1 - i;
  const uint32_t edge = i < left ? i : left;
  const int32_t v = kSine[i % 16];
  return static_cast<int16_t>(
      edge < kFade ? v * static_cast<int32_t>(edge) / 256 : v);
}

// The raw tone: 1 kHz triangle, so it is told apart from the mixer's 500 Hz.
uint32_t g_raw_left = 0;
void raw_tone(int16_t* out, uint32_t samples) {
  static const int8_t kWave[8] = {0, 2, 4, 2, 0, -2, -4, -2};
  const int32_t peak = v99_audio_scaled(kPeak);
  for (uint32_t i = 0; i < samples && g_raw_left; ++i, --g_raw_left)
    out[i] = static_cast<int16_t>(peak * kWave[i % 8] / 4);
}

void clear(int32_t top, int32_t rows) {
  static const uint16_t kBlack[320] = {};
  for (int32_t y = top; y < top + rows; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
}

void line(int32_t y, uint16_t colour, const char* text) {
  wio_display_text(160, y, colour, 320, text);
}

void step(const char* text) {
  line(176, 0xffe0, text);
  v99_lcd_present();
  v99_delay(400);
}

void number(int32_t y, const char* name, uint32_t v) {
  char text[40];
  int n = 0;
  while (*name)
    text[n++] = *name++;
  text[n++] = ' ';
  char digits[10];
  int d = 0;
  do {
    digits[d++] = static_cast<char>('0' + v % 10);
    v /= 10;
  } while (v);
  while (d)
    text[n++] = digits[--d];
  text[n] = 0;
  line(y, 0xffff, text);
}

}  // namespace

extern "C" void v99_main() {
  clear(0, 240);
  line(8, 0xffff, "V99 AUDIO TEST");
  line(24, 0x07ff, "A: TONE    B: STOP");
  line(40, 0x07ff, "UP/DOWN OR VOL: LEVEL");
  line(56, 0x07ff, "X: RAW PCM MODE - NO WAY BACK");
  wio_input_init();

  step("CHECK STOCK AUDIO");
  const bool running = v99_audio_running();
  line(80, running ? 0x07e0 : 0xf800,
       running ? "STOCK AUDIO: RUNNING" : "STOCK AUDIO: NOT RUNNING");
  step("STOP GAME SOUNDS");
  for (uint32_t ch = 0; ch < 8; ++ch)
    v99_audio_stop(ch);
  step("SET LEVEL 1 AND AMP ON");
  uint32_t level = 1;
  v99_audio_level(level);
  step("ENCODE TONE");
  V99Sound* sound = reinterpret_cast<V99Sound*>(g_sound);
  v99_audio_encode(sound, kSamples, tone);
  step("READY - PRESS A");

  uint64_t held = wio_input_scan();
  bool vol = !(*kPortA & 2);
  bool pcm = false, timing = false;
  uint32_t started = 0, took = 0, packets = 0, pcm_since = 0;
  for (;;) {
    const uint64_t now = wio_input_scan();
    const uint64_t hit = now & ~held;
    held = now;
    const bool vol_now = !(*kPortA & 2);  // On/Vol is PA1
    const bool vol_hit = vol_now && !vol;
    vol = vol_now;

    uint32_t next = level;
    if ((hit & (1ull << WIO_INPUT_UP)) && level < kV99AudioLevels - 1)
      next = level + 1;
    if ((hit & (1ull << WIO_INPUT_DOWN)) && level > 0)
      next = level - 1;
    if (vol_hit)
      next = (level + 1) % kV99AudioLevels;
    if (next != level) {
      level = next;
      step("SET LEVEL");
      v99_audio_level(level);
    }
    // X (or Select): the key map gives both the same code.
    if (hit & (1ull << WIO_INPUT_C)) {
      step("PLAY MIXER CHANNEL 0");
      const bool ok = v99_audio_play(0, sound, false);
      line(176, ok ? 0x07e0 : 0xf800, ok ? "PLAYING" : "MIXER REFUSED");
      timing = ok;
      started = v99_millis();
    }
    if (hit & (1ull << WIO_INPUT_B)) {
      step("STOP");
      v99_audio_stop(0);
      g_raw_left = 0;
      timing = false;
    }
    if (hit & (1ull << WIO_INPUT_A)) {
      if (!pcm) {
        step("STOP STOCK TASK - OPEN STREAM");
        pcm = v99_audio_pcm_start();
        line(96, pcm ? 0x07e0 : 0xf800,
             pcm ? "PCM MODE" : "STREAM OPEN FAILED");
        pcm_since = v99_millis();
        packets = 0;
      }
      if (pcm) {
        step("PLAY RAW PCM");
        g_raw_left = kV99AudioRate;
      }
    }
    if (pcm)
      packets += v99_audio_pcm_pump(raw_tone);
    if (timing && !v99_audio_playing(0)) {
      timing = false;
      took = v99_millis() - started;
      line(176, 0x07e0, "DONE - PRESS A");
    }

    number(112, "LEVEL", level);
    number(128, "AMP PIN ON", v99_audio_amp_on());
    number(144, "LAST TONE MS - EXPECT 1050", took);
    if (pcm) {
      const uint32_t ms = v99_millis() - pcm_since;
      number(160, "PCM SAMPLES PER SEC",
             ms > 1000 ? static_cast<uint32_t>(uint64_t{packets} *
                                               kV99AudioPacket * 1000 / ms)
                       : 0);
    }
    v99_lcd_present();
    v99_delay(10);
  }
}
