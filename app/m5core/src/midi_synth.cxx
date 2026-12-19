// See midi_synth.h.

#include "midi_synth.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include <algorithm>
#include <new>

namespace {

constexpr int kVoices = 24;
constexpr int kBuffered = 256;  // samples a voice holds
constexpr int kControl = 32;    // output samples between envelope steps
constexpr int kDrums = 128;     // the bank's preset for channel 10
constexpr int kTracks = 48;
constexpr uint32_t kPresets = 129;

struct Region {
  uint32_t start, end, loop0, loop1;  // samples from the bank's first
  uint8_t lokey, hikey, root, flags;  // 1 looped, 2 until release
  int16_t tune;                       // cents
  uint16_t rate, attack_ms, decay_ms, release_ms, sustain, gain;
  uint8_t scale, exclusive;
  uint16_t hold_ms, unused;
};
static_assert(sizeof(Region) == 40, "sound_bank.py writes this layout");

struct Preset {
  uint16_t first, count;
};

struct Channel {
  uint8_t program, volume, expression;
  bool sustain;
  uint8_t rpn_msb, rpn_lsb, bend_range;
  int bend;  // -8192..8191
  void reset() { *this = Channel{0, 100, 127, false, 127, 127, 2, 0}; }
};

struct Track {
  const uint8_t* p;
  const uint8_t* end;
  uint32_t tick;  // of the next event
  uint8_t status;
  bool done;
};

uint32_t vlq(Track* t) {
  uint32_t v = 0;
  while (t->p < t->end) {
    const uint8_t b = *t->p++;
    v = v << 7 | (b & 127);
    if (b < 128)
      break;
  }
  return v;
}

uint32_t be(const uint8_t* p, int n) {
  uint32_t v = 0;
  while (n--)
    v = v << 8 | *p++;
  return v;
}

}  // namespace

struct SynthBank {
  BankRead read;
  void* ctx;
  uint32_t samples_at;
  Preset presets[kPresets];
  uint32_t regions_at;
};

struct SynthSong {
  uint8_t* data;
  size_t size;
  uint16_t division, ntracks;
  Track start[kTracks];
  // The regions of the programs the file selects, with those of program 0.
  Region* regions[kPresets];
  uint16_t counts[kPresets];
};

SynthBank* synth_bank_open(BankRead read, void* ctx) {
  uint8_t head[16];
  if (!read(ctx, 0, head, sizeof(head)) || memcmp(head, "SNDBANK1", 8))
    return nullptr;
  SynthBank* b = new (std::nothrow) SynthBank{};
  if (!b)
    return nullptr;
  b->read = read;
  b->ctx = ctx;
  memcpy(&b->samples_at, head + 12, 4);
  b->regions_at = 16 + sizeof(b->presets);
  if (!read(ctx, 16, b->presets, sizeof(b->presets))) {
    delete b;
    return nullptr;
  }
  return b;
}

void synth_song_free(SynthSong* song) {
  if (!song)
    return;
  for (Region* r : song->regions)
    free(r);
  free(song->data);
  delete song;
}

SynthSong* synth_song_load(SynthBank* bank, uint8_t* data, size_t size) {
  SynthSong* s = new (std::nothrow) SynthSong{};
  if (!s) {
    free(data);
    return nullptr;
  }
  s->data = data;
  s->size = size;
  if (size < 14 || memcmp(data, "MThd", 4) || (data[12] & 0x80)) {
    synth_song_free(s);
    return nullptr;
  }
  s->division = be(data + 12, 2);
  size_t at = 8 + be(data + 4, 4);
  while (at + 8 <= size && s->ntracks < kTracks) {
    const uint32_t n = be(data + at + 4, 4);
    const size_t body = at + 8;
    const size_t len = n < size - body ? n : size - body;
    if (!memcmp(data + at, "MTrk", 4)) {
      Track t = {data + body, data + body + len, 0, 0, false};
      t.tick = vlq(&t);
      t.done = t.p >= t.end;
      s->start[s->ntracks++] = t;
    }
    at = body + len;
  }
  // Which programs: a pass over the events, as render() walks them.
  bool used[kPresets] = {};
  used[0] = used[kDrums] = true;
  for (int i = 0; i < s->ntracks; ++i) {
    Track t = s->start[i];
    while (!t.done) {
      uint8_t status = t.status;
      if (*t.p & 0x80)
        status = *t.p++;
      if (status >= 0xF0) {
        if (status == 0xFF && t.p < t.end)
          ++t.p;
        const uint32_t n = vlq(&t);
        t.p += std::min<size_t>(n, t.end - t.p);
      } else if (status & 0x80) {
        t.status = status;
        if ((status & 0xF0) == 0xC0 && t.p < t.end)
          used[*t.p & 127] = true;
        const int n = (status & 0xE0) == 0xC0 ? 1 : 2;
        t.p += std::min<int>(n, t.end - t.p);
      } else {
        break;  // data before any status: corrupt
      }
      if (t.p >= t.end)
        break;
      t.tick += vlq(&t);
      t.done = t.p >= t.end;
    }
  }
  for (uint32_t p = 0; p < kPresets; ++p) {
    const Preset& preset = bank->presets[p];
    if (!used[p] || !preset.count)
      continue;
    const size_t bytes = preset.count * sizeof(Region);
    s->regions[p] = static_cast<Region*>(malloc(bytes));
    if (!s->regions[p] ||
        !bank->read(bank->ctx, bank->regions_at + preset.first * sizeof(Region),
                    s->regions[p], bytes)) {
      synth_song_free(s);
      return nullptr;
    }
    s->counts[p] = preset.count;
  }
  return s;
}

struct Synth::State {
  struct Voice {
    const Region* r;
    uint8_t channel, key, player;
    bool active, held, releasing;
    uint32_t age;
    uint64_t pos, step;  // sample position, 32.32
    float env, attack, decay, release, level;
    int hold;             // envelope steps at full level before the decay
    int stage;            // 0 attack, 1 decay and sustain, 2 release
    int32_t amp, amp_to;  // Q15
    uint32_t buf_at;
    int buf_len;
    int16_t buf[kBuffered];
  };

  struct Player {
    SynthSong* song = nullptr;
    Track tracks[kTracks];
    Channel channels[16];
    uint32_t tick = 0, tempo = 500000;
    double samples_per_tick = 0, owed = 0;  // output samples to the next tick
    int speed = 100;
    float gain = 1, fade = 1, fade_step = 0;
    uint64_t played = 0;  // samples since the loop's start
    bool loops = false, stopping = false;

    void rewind() {
      memcpy(tracks, song->start, sizeof(Track) * song->ntracks);
      for (Channel& c : channels)
        c.reset();
      tick = 0;
      tempo = 500000;
      retime();
      owed = 0;
      played = 0;
    }
    void retime() {
      samples_per_tick =
          double(tempo) * kRate * 100 / (1e6 * song->division * speed);
    }
  };

  SynthBank* bank;
  Voice voices[kVoices] = {};
  Player players[2];  // background, jingle
  SynthSong* finished[4] = {};
  uint32_t age = 0;
  float peak_gain = 1;

  void finish(SynthSong* song) {
    for (SynthSong*& f : finished)
      if (!f) {
        f = song;
        return;
      }
  }

  void silence(int player) {
    for (Voice& v : voices)
      if (v.active && v.player == player)
        v.active = false;
  }

  void drop(int i) {
    silence(i);
    if (players[i].song)
      finish(players[i].song);
    players[i].song = nullptr;
  }

  void begin(int i, SynthSong* song, int volume, int tempo, int fade_ms) {
    drop(i);
    Player& p = players[i];
    p = Player{};
    if (!song || !song->ntracks) {
      if (song)
        finish(song);
      return;
    }
    p.song = song;
    p.speed = tempo > 0 ? tempo : 100;
    p.loops = i == 0;
    p.gain = level(volume);
    if (fade_ms > 0) {
      p.fade = 0;
      p.fade_step = 1000.0f * kControl / (float(fade_ms) * kRate);
    }
    p.rewind();
  }

  static float level(int volume) {
    const float v = volume < 0 ? 0 : volume > 100 ? 100 : volume;
    return v / 100;
  }

  void end(int i, int fade_ms) {
    Player& p = players[i];
    if (!p.song)
      return;
    if (fade_ms <= 0) {
      drop(i);
      return;
    }
    p.stopping = true;
    p.fade_step = -1000.0f * kControl / (float(fade_ms) * kRate);
  }

  int active() const { return players[1].song ? 1 : 0; }

  void note_off(int player, int channel, int key) {
    for (Voice& v : voices)
      if (v.active && v.player == player && v.channel == channel &&
          v.key == key && !v.releasing) {
        if (players[player].channels[channel].sustain)
          v.held = true;
        else
          let_go(&v);
      }
  }

  static void let_go(Voice* v) {
    v->releasing = true;
    v->stage = 2;
  }

  uint64_t pitch(const Voice& v) const {
    const Channel& c = players[v.player].channels[v.channel];
    const Region& r = *v.r;
    const float cents = (v.key - r.root) * r.scale + r.tune +
                        (c.bend / 8192.0f) * c.bend_range * 100;
    const double ratio = powf(2.0f, cents / 1200) * r.rate / kRate;
    return uint64_t(ratio * 4294967296.0);
  }

  void note_on(int player, int channel, int key, int velocity) {
    Player& p = players[player];
    const int preset = channel == 9 ? kDrums : p.channels[channel].program;
    const Region* list = p.song->regions[preset];
    int count = p.song->counts[preset];
    if (!list) {
      list = p.song->regions[0];
      count = p.song->counts[0];
    }
    for (int i = 0; i < count; ++i) {
      const Region& r = list[i];
      if (key < r.lokey || key > r.hikey)
        continue;
      if (r.exclusive)
        for (Voice& v : voices)
          if (v.active && v.player == player && v.channel == channel &&
              v.r->exclusive == r.exclusive)
            v.active = false;
      // A free voice, else the quietest releasing one, else the oldest.
      Voice* use = nullptr;
      for (Voice& v : voices)
        if (!v.active) {
          use = &v;
          break;
        }
      if (!use)
        for (Voice& v : voices)
          if (v.releasing && (!use || v.env < use->env))
            use = &v;
      if (!use)
        for (Voice& v : voices)
          if (!use || v.age < use->age)
            use = &v;
      Voice& v = *use;
      v.r = &r;
      v.channel = channel;
      v.key = key;
      v.player = player;
      v.active = true;
      v.held = v.releasing = false;
      v.age = ++age;
      v.pos = uint64_t(r.start) << 32;
      v.buf_len = 0;
      const float per = float(kControl) / kRate;
      const float attack = r.attack_ms / 1000.0f;
      v.attack = attack > per ? per / attack : 1;
      v.hold = int(r.hold_ms / 1000.0f / per);
      // Decay and release fall 100 dB over their time.
      v.decay =
          r.decay_ms ? powf(10.0f, -5.0f * per / (r.decay_ms / 1000.0f)) : 0;
      const float rel = r.release_ms > 8 ? r.release_ms / 1000.0f : 0.008f;
      v.release = powf(10.0f, -5.0f * per / rel);
      const float vel = velocity / 127.0f;
      v.level = vel * vel * (r.gain / 32767.0f);
      v.env = 0;
      v.stage = 0;
      v.amp = v.amp_to = 0;
      v.step = pitch(v);
    }
  }

  void all_off(int player, int channel, bool at_once) {
    for (Voice& v : voices)
      if (v.active && v.player == player && v.channel == channel) {
        if (at_once)
          v.active = false;
        else
          let_go(&v);
      }
  }

  void control(int player, int channel, int number, int value) {
    Channel& c = players[player].channels[channel];
    switch (number) {
      case 6:
        if (c.rpn_msb == 0 && c.rpn_lsb == 0)
          c.bend_range = std::min(value, 24);
        break;
      case 7:
        c.volume = value;
        break;
      case 11:
        c.expression = value;
        break;
      case 64:
        c.sustain = value >= 64;
        if (!c.sustain)
          for (Voice& v : voices)
            if (v.active && v.held && v.player == player &&
                v.channel == channel) {
              v.held = false;
              let_go(&v);
            }
        break;
      case 98:
      case 99:
        c.rpn_msb = c.rpn_lsb = 127;  // an NRPN's data is not a bend range
        break;
      case 100:
        c.rpn_lsb = value;
        break;
      case 101:
        c.rpn_msb = value;
        break;
      case 120:
        all_off(player, channel, true);
        break;
      case 121:
        c.expression = 127;
        c.sustain = false;
        c.bend = 0;
        break;
      case 123:
        all_off(player, channel, false);
        break;
    }
  }

  // Runs one event of track `t`.
  void event(int player, Track* t) {
    Player& p = players[player];
    uint8_t status = t->status;
    if (*t->p & 0x80)
      status = *t->p++;
    if (status >= 0xF0) {
      const uint8_t meta = status == 0xFF && t->p < t->end ? *t->p++ : 0;
      const uint32_t n = std::min<uint32_t>(vlq(t), uint32_t(t->end - t->p));
      if (meta == 0x51 && n == 3) {
        const uint32_t tempo = be(t->p, 3);
        if (tempo) {
          p.tempo = tempo;
          p.retime();
        }
      }
      t->p += n;
    } else if (status & 0x80) {
      t->status = status;
      const int kind = status & 0xF0, channel = status & 15;
      const int need = (kind == 0xC0 || kind == 0xD0) ? 1 : 2;
      if (t->end - t->p < need) {
        t->done = true;
        return;
      }
      const int a = t->p[0] & 127, b = need > 1 ? t->p[1] & 127 : 0;
      t->p += need;
      if (kind == 0x90 && b) {
        note_on(player, channel, a, b);
      } else if (kind == 0x80 || kind == 0x90) {
        note_off(player, channel, a);
      } else if (kind == 0xB0) {
        control(player, channel, a, b);
      } else if (kind == 0xC0) {
        p.channels[channel].program = a;
      } else if (kind == 0xE0) {
        p.channels[channel].bend = (b << 7 | a) - 8192;
        for (Voice& v : voices)
          if (v.active && v.player == player && v.channel == channel)
            v.step = pitch(v);
      }
    } else {
      t->done = true;  // data before any status: corrupt
      return;
    }
    if (t->p >= t->end) {
      t->done = true;
      return;
    }
    t->tick += vlq(t);
    t->done = t->p >= t->end;
  }

  // Runs what is due at the player's tick and sets how long until the next one;
  // at the song's end loops it or ends it.
  void advance(int i) {
    Player& p = players[i];
    for (;;) {
      uint32_t next = UINT32_MAX;
      for (int k = 0; k < p.song->ntracks; ++k) {
        Track& t = p.tracks[k];
        while (!t.done && t.tick <= p.tick)
          event(i, &t);
        if (!t.done)
          next = std::min(next, t.tick);
      }
      if (next != UINT32_MAX) {
        p.owed += double(next - p.tick) * p.samples_per_tick;
        p.tick = next;
        return;
      }
      // Its notes keep releasing; a song without length would spin here.
      if (!p.loops || p.tick == 0) {
        drop(i);
        return;
      }
      for (Voice& v : voices)
        if (v.active && v.player == i && !v.releasing)
          let_go(&v);
      p.rewind();
    }
  }

  // The envelope and gain kControl samples ahead.
  void step_envelope(Voice* v) {
    const Region& r = *v->r;
    const Player& p = players[v->player];
    const Channel& c = p.channels[v->channel];
    const float sustain = r.sustain / 32767.0f;
    if (v->stage == 0) {
      v->env += v->attack;
      if (v->env >= 1) {
        v->env = 1;
        v->stage = 1;
      }
    } else if (v->stage == 1) {
      if (v->hold)
        --v->hold;
      else
        v->env *= v->decay;
      if (v->env < sustain)
        v->env = sustain;
    } else {
      v->env *= v->release;
    }
    const float ch = (c.volume / 127.0f) * (c.expression / 127.0f);
    v->amp_to = int32_t(32767 * v->env * v->level * ch * ch * p.gain * p.fade);
    if (v->env < 0.0005f && v->stage != 0 && v->amp == 0)
      v->active = false;
  }

  bool fill(Voice* v, uint32_t at) {
    const Region& r = *v->r;
    const bool looping = (r.flags & 1) && !((r.flags & 2) && v->releasing);
    const uint32_t stop = looping ? r.loop1 : r.end;
    // One sample past the last, for the interpolation.
    const uint32_t want = std::min<uint32_t>(kBuffered, stop + 1 - at);
    if (!bank->read(bank->ctx, bank->samples_at + at * 2, v->buf, want * 2))
      return false;
    v->buf_at = at;
    v->buf_len = want;
    return true;
  }

  void mix(Voice* v, int32_t* out, int n) {
    const Region& r = *v->r;
    const bool looping = (r.flags & 1) && !((r.flags & 2) && v->releasing);
    const int32_t ramp = (v->amp_to - v->amp) / n;
    int32_t amp = v->amp;
    for (int i = 0; i < n; ++i) {
      uint32_t at = v->pos >> 32;
      if (looping && at >= r.loop1) {
        at = r.loop0 + (at - r.loop0) % (r.loop1 - r.loop0);
        v->pos = uint64_t(at) << 32 | uint32_t(v->pos);
      } else if (at >= r.end) {
        v->active = false;
        break;
      }
      uint32_t off = at - v->buf_at;
      if (!v->buf_len || at < v->buf_at || off + 1 >= uint32_t(v->buf_len)) {
        if (!fill(v, at)) {
          v->active = false;
          break;
        }
        off = 0;
      }
      const int32_t a = v->buf[off];
      const int32_t b = off + 1 < uint32_t(v->buf_len) ? v->buf[off + 1] : a;
      const int32_t frac = (v->pos >> 17) & 0x7FFF;
      out[i] += ((a + ((b - a) * frac >> 15)) * amp) >> 15;
      amp += ramp;
      v->pos += v->step;
    }
    v->amp = v->amp_to;
  }

  void render(int32_t* out, size_t n) {
    for (size_t done = 0; done < n;) {
      const int i = active();
      Player& p = players[i];
      int len = std::min<size_t>(kControl, n - done);
      if (p.song) {
        while (p.song && p.owed < 1)
          advance(i);
        if (p.song) {
          len = std::min<int>(len, int(p.owed));
          p.owed -= len;
          p.played += len;
          if (p.fade_step != 0) {
            p.fade += p.fade_step * len / kControl;
            if (p.fade >= 1) {
              p.fade = 1;
              p.fade_step = 0;
            } else if (p.fade <= 0 && p.stopping) {
              drop(i);
            }
          }
        }
      }
      const int now = active();
      for (Voice& v : voices) {
        // A suspended background song keeps its voices where they are.
        if (!v.active || (v.player != now && players[v.player].song))
          continue;
        step_envelope(&v);
        if (v.active)
          mix(&v, out + done, len);
      }
      done += len;
    }
  }
};

Synth::Synth(SynthBank* bank) : s_(new State) {
  s_->bank = bank;
}

void Synth::play(SynthSong* song, int volume, int tempo, int fade_ms) {
  s_->drop(1);
  s_->begin(0, song, volume, tempo, fade_ms);
}

void Synth::jingle(SynthSong* song, int volume, int tempo, int fade_ms) {
  // The background song's sounding notes would hang over the jingle.
  s_->silence(0);
  s_->begin(1, song, volume, tempo, fade_ms);
}

void Synth::stop(int fade_ms) {
  s_->drop(1);
  s_->end(0, fade_ms);
}

void Synth::stop_jingle(int fade_ms) {
  s_->end(1, fade_ms);
}

void Synth::volume(int volume) {
  s_->players[0].gain = State::level(volume);
}

uint32_t Synth::position_ms() const {
  return uint32_t(s_->players[0].played * 1000 / kRate);
}

void Synth::render(int32_t* mix, size_t n) {
  s_->render(mix, n);
}

bool Synth::sounding() const {
  if (s_->players[0].song || s_->players[1].song)
    return true;
  for (const auto& v : s_->voices)
    if (v.active)
      return true;
  return false;
}

SynthSong* Synth::take_finished() {
  for (SynthSong*& f : s_->finished)
    if (f) {
      SynthSong* song = f;
      f = nullptr;
      return song;
    }
  return nullptr;
}
