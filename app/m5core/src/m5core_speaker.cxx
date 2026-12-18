// tone()/noTone() for wio_audio.cxx: a square wave into the Core's speaker
// amplifier.

#include "Arduino.h"
#include "driver/ledc.h"

namespace {

constexpr int kSpeaker = 25;
// 12 bits keep the backend's whole 30 Hz..12 kHz range within LEDC's divider.
constexpr ledc_timer_bit_t kBits = LEDC_TIMER_12_BIT;
// Out of 4096. The duty is the only volume a square wave has, and half is
// painfully loud on this speaker.
constexpr uint32_t kDuty = 96;

void set_duty(uint32_t duty) {
  ledc_set_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0, duty);
  ledc_update_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0);
}

bool speaker_begin() {
  static const bool ok = [] {
    ledc_timer_config_t timer = {};
    timer.speed_mode = LEDC_LOW_SPEED_MODE;
    timer.duty_resolution = kBits;
    timer.timer_num = LEDC_TIMER_0;
    timer.freq_hz = 440;
    timer.clk_cfg = LEDC_AUTO_CLK;
    ledc_channel_config_t channel = {};
    channel.gpio_num = kSpeaker;
    channel.speed_mode = LEDC_LOW_SPEED_MODE;
    channel.channel = LEDC_CHANNEL_0;
    channel.timer_sel = LEDC_TIMER_0;
    return ledc_timer_config(&timer) == ESP_OK &&
           ledc_channel_config(&channel) == ESP_OK;
  }();
  return ok;
}

}  // namespace

// The backend never passes a duration.
void tone(uint8_t, unsigned int frequency, unsigned long) {
  if (!speaker_begin())
    return;  // the driver logs why
  if (ledc_set_freq(LEDC_LOW_SPEED_MODE, LEDC_TIMER_0, frequency) == ESP_OK)
    set_duty(kDuty);
}

void noTone(uint8_t) {
  if (speaker_begin())
    set_duty(0);
}
