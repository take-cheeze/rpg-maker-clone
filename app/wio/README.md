# Wio Terminal firmware

The Wio Terminal (Seeed, ATSAMD51) runs the **closed-world** RPG2k/2003 engine:
the Ruby is compiled by bc2cpp into C++ and linked into a VM-free libmruby, with
mruby-rgss's display and input HAL under it. There is no interpreted Wio
build, and no demo firmware.

## Building

The `wio` environment links a libmruby and uni-algo built outside
`platformio.ini`:

```sh
# the lists proven for the wio world (bc2cpp's closed-list proof)
export BC2CPP_STATIC_DISPATCH_LISTS="$(BC2CPP_LISTS_WORLD=wio scripts/bc2cpp/static_dispatch_lists.bash)"
RPGMAKER_BC2CPP=1 MRUBY_TARGET=wio \
  RGSS_WIO_ARDUINO_INCLUDES=<colon-separated PlatformIO framework -I dirs> \
  rake                                          # libmruby.a (closed world)
# uni-algo: a standalone arm-none-eabi cross-build of 3rd/uni-algo
WIO_MRUBY_BUILD_DIR=<that build>/wio \
WIO_UNIALGO_LIB_DIR=<uni-algo lib dir> \
  pio run -e wio
```

`scripts/wio/build.bash` runs all of it from a bare checkout (in `nix develop .#bc2cpp`), as CI's
`wio` job does.

## Display backend

The Wio build draws through the engine's compositor (`mruby-rgss/src/gfx_own.cxx`), as every port does: zoom,
rotation and add/subtract blending included, with no allocation while drawing. The first zoomed or rotated sprite takes
a 2.5 KB row buffer, the first add/subtract one 1.25 KB.

## Classes in flash (ROM class graph)

`WIO_ROM_GRAPH=probe scripts/wio/build.bash` links the class graph the boot leaves as const data, so the classes,
modules, singleton classes and their constant tables are in internal flash instead of the heap. The probe boots the
build's own libmruby under qemu-arm (`qemu-arm` or `qemu-arm-static` on PATH, or `QEMU_ARM`) before the firmware link,
writes the graph to `build-wio/rom_graph.c`, and fails unless a boot on that graph leaves the same graph.
`WIO_ROM_GRAPH=GRAPH.c` links a graph made earlier; without `WIO_ROM_GRAPH` every class is on the heap.

A Renode boot of a firmware is the reference the probe is held to (`RENODE_BIN`, see `renode/README.md`):

```sh
scripts/wio/rom_graph.bash oracle build-wio GAME_DIR build-wio/rom_graph.c   # fails unless Renode dumps the same file
```

A graph from another libmruby fails to compile or to boot; rebuild it after a change to the engine. A class's
structure is fixed once it is in the graph (mruby's `doc/guides/rom-class-graph.md`); its constants and class
variables still change, in a heap copy.

CI's `wio` job makes the graph with the probe on every build, so the firmware it uploads are on a graph of their own
libmruby. It runs the Renode oracle on `master`, on `workflow_dispatch` and on a pull request that touches the probe,
the firmware's boot or the mruby fork. The dump stops before a game loads, so the game it boots
(`scripts/gen/wio-sd-game.rb`) does not change the graph.

## The QSPI flash image

The engine is too big for the board's 496 KB of internal flash, so the cold part of it runs in place from the
board's 4 MB QSPI flash. A `wio` link writes two images, and the board needs both, from the same build:

| Image | Goes to | Written by |
|---|---|---|
| `.pio/build/wio/firmware.bin` | internal flash | `pio run -e wio -t upload` (the UF2 bootloader) |
| `.pio/build/wio/firmware_qspi.bin` | QSPI flash, first 1.5 MB | the `wio_qspi_flash` loader |

The bootloader cannot write the QSPI flash. To program it:

1. Copy `firmware_qspi.bin` to the microSD card as `/qspi.bin` (a card reader, or `scripts/wio/sd_upload.rb`).
2. `pio run -e wio_qspi_flash -t upload`, then wait for `DONE verified` on the serial monitor.
3. `pio run -e wio -t upload`.

If the QSPI image is missing, damaged or from another build, the firmware shows why on the LCD and the serial port
and blinks the user LED instead of starting. `WIO_QSPI_XIP=0 pio run -e wio` links everything into internal flash
(it does not fit). `app/wio/qspi_xip_placement.txt` chooses what goes to QSPI, and `app/wio/qspi_xip_hot.txt` keeps
the code a map or battle frame spends its QSPI cache misses in internal. To redo the latter, trace the scenes with
`scripts/wio/qspi_xip_traces.bash` and run `scripts/wio/qspi_xip_hot.rb` on the traces. Its lines name functions by globs
that survive unrelated rebuilds; `scripts/wio/build.bash` fails when over a quarter of them match nothing
(`qspi_xip_hot.rb --check`), which means the list needs new traces.
The mrbbc firmware (`WIO_MRBBC=1`) also keeps the compiled Ruby that `app/wio/mrbbc_hot.txt` names in internal flash,
by Ruby name; `scripts/wio/mrbbc_hot.rb` says how to choose them again from a profile of the desktop mrbbc build.
Set `WIO_MRBBC_DIRECT_CALLS` to a comma-separated list of Ruby method names to emit direct call branches after lookup.
This can increase flash use because each selected call site carries its own branches.
The link then moves single small functions across where that saves more of the 8-byte long-branch veneers between
the two flashes than it costs (`scripts/wio/veneer_place.rb`; `WIO_VENEER_PLACE=0` turns it off).

`MRUBY_TARGET=wio` without `RPGMAKER_BC2CPP=1` fails in `build_config.rb`.
`env:wio` plays the game (`app/wio/src/wio_game_main.cxx`, its loop shared with `wio_renode_game` in
`wio_game.cxx`); `env:wio_boot` only boots the engine and echoes the held buttons on the LCD.

The developer tools (F9 debug menu, map viewer/editor, chipset editor) are not in the Wio firmware: F9 does
nothing. `WIO_DEBUG_SCENES=1` at build time keeps them.

The engine is compiled from a rewritten copy of its mrblib (`scripts/wio/world_strip.rb`): by default, helpers with
one caller are folded into it, and the `[RPG2k]`/`[RGSS]` lines that log a recovered error are left out of the stderr
log (`debug`). `WIO_WORLD_STRIP=0` compiles the source as it is, and a list such as `WIO_WORLD_STRIP=nofloat,inline`
picks the passes (without `debug`, the recovered-error lines are back).
The build stops, naming the file and line, when the rewritten engine still calls a helper a pass removed.

## Game data on the microSD card

The firmware takes the game's files from the microSD card when it has a `/rpg2k` folder holding the game folder's
contents (`/rpg2k/RPG_RT.ldb`, `/rpg2k/Title/...`); otherwise from the game image in the QSPI flash. The card must be
FAT12/16/32: exFAT (how SDXC cards of 64 GB and up come) is not read. Japanese file names work. The boot screen and
the `[Wio]` log lines say where the files come from, or why the card was not used. `WIO_SD=0` at build time leaves
the card driver out.

A card game's palette images can come already decoded: `scripts/wio/sd_bitmaps.rb GAME_DIR` writes
`GAME_DIR/wio_bitmaps.bin`, which goes on the card as `/rpg2k/wio_bitmaps.bin` (rebuild it whenever the images
change). The firmware then copies each image into the QSPI flash after the code and game images the first time it is
drawn (about 45 ms per 4 KB erased, plus the card read) and draws it from there instead of decoding its PNG into RAM;
later boots keep what was copied, and the oldest copies make room for new ones. Without the file, or for an image that
cannot be copied, the PNG is decoded as before, and a `[Wio] image cache:` line says why. The same region holds the
card's `RPG_RT.ldb` and maps once read (`[Wio] file cache:` lines), which are then read in place, so a large map needs
no room in RAM; the first boot copies the database (1.3 MB for Nepheshel) before the title. The pack's checksum covers
the game's LCF files, so rebuild it whenever the game changes. Japanese text needs the kanji font: copy the build's
`build-wio/wio/mrbgems/mruby-rgss/gothic.bin` (`build-wio/mrbbc/gen_rgss/gothic.bin` for a `WIO_MRBBC=1` build) to
`/rpg2k/gothic.bin`.

## Saves

A card game saves to the card, next to the game: `/rpg2k/Save01.lsd` and so on, the same files RPG_RT and the desktop
build read and write. A save is written to `SaveNN.lsd.tmp` and then renamed over `SaveNN.lsd`, the old file kept as
`SaveNN.lsd.bak` until the rename is done, so cutting the power mid-save leaves the old save or the new one, never a
broken file (the next read of that slot puts the right one back). The board has no clock, so a save's date shows as
2000-01-01. A game from the QSPI image cannot save.

## Controls

| Wio Terminal | RGSS key | In the game |
|---|---|---|
| 5-way switch up/down/left/right | Up/Down/Left/Right | move, menu cursor |
| 5-way switch press | C | confirm |
| top button `WIO_KEY_A` (right) | C | confirm |
| top button `WIO_KEY_B` (middle) | B | cancel, open the menu |
| top button `WIO_KEY_C` (left) | A | (RGSS `Input::A`: no RPG2000 command reads it) |

`env:wio_boot` (`app/wio/src/wio_rgss_boot_main.cxx`) boots the engine without a game and echoes the keys held on
the LCD, to check the buttons.

## Hardware checklist

1. **Card.** A microSD card formatted FAT32 (not exFAT). Copy the game folder's contents to `/rpg2k`
   (`/rpg2k/RPG_RT.ldb`, `/rpg2k/Title/...`). Optionally `ruby scripts/wio/sd_bitmaps.rb GAME_DIR` and copy its
   `wio_bitmaps.bin` to `/rpg2k`, and the build's `gothic.bin` (above) to `/rpg2k/gothic.bin`. Copy
   `.pio/build/wio/firmware_qspi.bin` (from the same build as `firmware.bin`) to `/qspi.bin`.
2. **Flash.** `pio run -e wio_qspi_flash -t upload`, wait for `DONE verified` on the serial monitor, then
   `pio run -e wio -t upload`.
3. **Serial log.** `pio device monitor -b 115200` (any terminal on the board's USB serial port). Lines are tagged
   `[Wio]`, `[QSPI]`, `[RPG2k]` and `[RGSS]`; a line is printed when the scene changes, and every 600 frames the frame
   rate (`[Wio] 600 frames in N ms`). Lines printed before a monitor opens the port are lost; build with
   `WIO_BUILD_FLAGS=-DWIO_SERIAL_WAIT_MS=5000 scripts/wio/build.bash` to make the boot wait up to 5 s for one.
   Add `-DWIO_PROFILE_HZ=1000` to those flags for a sampling profiler: each frame prints a `[PROF]` line, and
   `scripts/wio/profile_report.rb LOG .pio/build/wio/firmware.elf [--slow MS]` ranks where the time went. `[SDIO]`
   lines count each frame's card reads and seeks per file.
   `shot N` writes the panel to `/rpg2k/shot_N.bmp` at frame N (16-bit BMP). The card loader's `GET <path>`
   sends the file back over USB (`scripts/wio/sd_get.rb`).
   For an unattended run, put `/rpg2k/wio_scenario.txt` on the card: `mute` (silence the buzzer), `map ID X Y`
   or `battle TROOP` (start there, no title), `frames N` (stop after N frames with `[Wio] SCENARIO DONE`), `shot N`.
4. **First boot.** The LCD lists the boot steps and where the game comes from (`Game: SD card /rpg2k`). The first
   boot copies the database and maps to the QSPI flash as they are read (`[Wio] file cache:` lines; Nepheshel's
   1.3 MB database takes a few minutes); later boots skip that. A missing card or game, a bad QSPI image or running
   out of memory ends on a screen naming it (the user LED blinks); any button restarts.
5. **Check:**
   - colours: the title picture's colours match the desktop build (red and blue not swapped, no speckle from a
     byte-order mix-up);
   - buttons: each row of the table above;
   - title, then New Game reaches the first map;
   - frame rate: the log's frames-per-second line near 60 on the title and a map;
   - saving (where the game allows it): save in the menu (`[Wio] SD: saved SaveNN.lsd`), press reset, Continue
     lists the slot, and loading it puts the party back where it was. The card's `SaveNN.lsd` loads in the desktop
     build too.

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
2. Listen: a two-tone beep (SE), the C-major scale looping (BGM), the scale
   once a third higher (ME) followed by the BGM resuming, then 4 s of silence;
   the cycle repeats every 24 s and logs the SD status.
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
`scripts/wio/sd_upload.rb`:

```sh
pio run -e wio_sd_upload -t upload
scripts/wio/sd_upload.rb GAME_DIR:/rpg2k .pio/build/wio/firmware_qspi.bin:/qspi.bin
pio run -e wio -t upload        # reflash the game afterwards
```

A local directory is copied whole, Japanese names included, and missing
directories on the card are made. It runs at about 150-200 KB/s.

See `app/wio/src/sd_upload_main.cxx` for the serial protocol.
