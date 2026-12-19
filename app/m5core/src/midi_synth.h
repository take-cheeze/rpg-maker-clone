// A General MIDI file player over scripts/m5core/sound_bank.py's bank. The
// bank is read through a callback as notes sound, so it can stay in flash.
// Mono, plain C++: no board code.
#pragma once

#include <stddef.h>
#include <stdint.h>

// `n` bytes of the bank at `off`.
using BankRead = bool (*)(void* ctx, uint32_t off, void* dst, size_t n);

struct SynthSong;

struct SynthBank;
// Null when there is no bank there.
SynthBank* synth_bank_open(BankRead read, void* ctx);
// A parsed MIDI file and the bank regions of its instruments, or null when it
// is not one. Takes `data` (malloc'd) either way; no playback state is shared.
SynthSong* synth_song_load(SynthBank* bank, uint8_t* data, size_t size);
void synth_song_free(SynthSong* song);

// The player: one background song, and at most one jingle that suspends it.
// Not thread-safe; one task owns it.
class Synth {
 public:
  static constexpr int kRate = 22050;
  // Both take the song. `tempo` is percent; a background song loops.
  void play(SynthSong* song, int volume, int tempo, int fade_ms);
  void jingle(SynthSong* song, int volume, int tempo, int fade_ms);
  void stop(int fade_ms);
  void stop_jingle(int fade_ms);
  void volume(int volume);
  // Milliseconds into the background song, wrapping as it loops.
  uint32_t position_ms() const;
  // Adds `n` samples at 16-bit scale to `mix`.
  void render(int32_t* mix, size_t n);
  bool sounding() const;
  // Songs replaced or ended, for the owner to free off its audio path.
  SynthSong* take_finished();

  struct State;
  explicit Synth(SynthBank* bank);

 private:
  State* s_;
};
