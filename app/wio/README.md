# Wio Terminal firmware

The Wio Terminal (Seeed, ATSAMD51) runs the **closed-world** RPG2k/2003 engine:
the Ruby is compiled by bc2cpp into C++ and linked into a VM-free libmruby, with
mruby-rgss's LVGL display and input HAL under it. There is no interpreted Wio
build, and no demo firmware.

## Building

The `wio` environment links a libmruby and uni-algo built outside
`platformio.ini`:

```sh
RPGMAKER_BC2CPP=1 MRUBY_TARGET=wio \
  RGSS_WIO_ARDUINO_INCLUDES=<colon-separated PlatformIO framework -I dirs> \
  rake                                          # libmruby.a (closed world)
# uni-algo: a standalone arm-none-eabi cross-build of 3rd/uni-algo
WIO_MRUBY_BUILD_DIR=<that build>/wio \
WIO_UNIALGO_LIB_DIR=<uni-algo lib dir> \
  pio run -e wio
```

`MRUBY_TARGET=wio` without `RPGMAKER_BC2CPP=1` fails in `build_config.rb`.
`env:wio` is `app/wio/src/wio_rgss_boot_main.cxx`, which boots the compiled
engine.

## Audio: passive buzzer (`wio_audio`)

The board has no speaker, DAC or I2S codec -- only the built-in passive
buzzer on `WIO_BUZZER` (pin 12). `mruby-rgss/src/wio_audio.cxx` fills the
same `RgssAudioBackend` table the desktop SDL_mixer backend fills and is
installed from the boot firmware's `setup()`; with none installed every
`Audio.*` call is a silent no-op.

What it renders, and what it does not:

- BGM/ME: Standard MIDI Files from the SD card are parsed (bounded SMF
  reader, first 256 notes) and played as square-wave melodies. Pitch scales
  every note (`freq = base * pitch / 100`). Anything else (WAV, MP3, OGG,
  unparseable MIDI) plays silence, never noise.
- SE: fixed two-tone beeps, pitch-scaled. WAV content is not decoded.
- Volume is accepted and ignored (`tone()` is fixed 50% duty, no amplitude
  control -- the same way SDL_mixer ignores pitch). Pan is ignored (mono).
- ME interrupts the BGM one-shot and the BGM resumes where it left off;
  `bgm_pos` is a wrapping millisecond counter (all the engine's loop
  detection needs).
- `bgs_*`, `me_fade`, `midi_available()` (= 1: MID parses to real melodies),
  `*_mem` (NULL: packed-archive audio stays silent) follow the contract in
  `include/rgss_audio.hxx`; see `wio_audio.cxx` for the per-entry notes.
- Full PCM music (WAV/MIDI decode to a DAC, external I2S hardware) is an
  explicit follow-up, not this backend.

Bring-up test (no gem, no game): `env:wio_audio_test` links only
`wio_audio.cxx` plus a test main that installs the backend, stages a scale
melody to `/mid/test.mid`, then plays BGM (loop), SE beeps, an ME fanfare
with BGM resume, and silence:

```sh
pio run -e wio_audio_test -t upload   # needs the board in bootloader mode
```

Hardware checklist (a connected Wio Terminal; Renode models no audio):

1. Flash; open the serial monitor (115200): `ok:` lines for install,
   `midi_available`, SD mount and the staged melody.
2. Listen: rising C-major scale looping (BGM), two-tone beeps (SE), a faster
   fanfare once (ME) followed by the scale resuming, then silence.
3. Without an SD card: the melody is skipped (`FAIL: SD mounted`), the SE
   beeps still sound, nothing crashes.

## Renode: `wio_sim`

`pio run -e wio_sim -t upload` builds `wio` and boots it under the project's Renode
emulator instead of flashing a board. Renode is not a repo dependency: build it with
`scripts/wio/renode_build.bash` and set `RENODE_BIN`. See `app/wio/renode/README.md`.

## `wio_sd_upload`: no SD card reader

`pio run -e wio_sd_upload -t upload` flashes a throwaway loader that writes
files to the microSD card over the USB-CDC serial connection, for a dev machine
with no way to pull the card out and mount it. Drive it with
`scripts/wio/sd_upload.py`:

```sh
pio run -e wio_sd_upload -t upload
scripts/wio/sd_upload.py <local file>:<path on the card>
pio run -e wio -t upload        # reflash the game afterwards
```

See `app/wio/src/sd_upload_main.cxx` for the serial protocol.
