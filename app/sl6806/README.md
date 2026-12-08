# SL6806 (Jointbees / YP3 MP3 player) firmware

Runs the closed-world RPG2000/2003 engine on a P20 Player (Zhuhai Smartlink SL6806, Cortex-M4F, 1 MiB SRAM, 4 MiB SPI
flash) through [take-cheeze/sl6806](https://github.com/take-cheeze/sl6806) (`3rd/sl6806`). It is the Wio Terminal's
engine library (`MRUBY_TARGET=wio`, `RGSS_WIO_EXTERNAL_HAL=1`) with this directory's display and input under it.

**It overwrites the player's stock firmware.** The engine's code runs in place from the SPI flash, over the vendor's
FIRM, PICS and FONT partitions (flash 0x10000..0x3F9000); the boot loader, the partition table and the TONE/PSMP tail
are left alone. Back up the whole flash first, and keep the file:

```sh
scripts/sl6806/upload.bash --backup sl6806-flash.bin             # once, before the first upload
scripts/sl6806/upload.bash --restore sl6806-flash.bin            # puts the MP3 player back
```

## Building and running

```sh
nix develop .#bc2cpp -c scripts/sl6806/build.bash build-sl6806 GAME_DIR   # libmruby, then the firmware and game image
scripts/sl6806/upload.bash build-sl6806/app                               # player in USB bootloader mode
```

`upload.bash` writes the code and the game image to the flash (skipped when the flash already holds them; otherwise
erased, written and read back) and starts the RAM payload that enters it. A flash write sometimes fails part-way and
leaves the player deaf: power-cycle it into bootloader mode and run `upload.bash` again.

Once the game starts, the player turns into a USB serial port (`1209:0001`, `/dev/ttyACM*`) carrying the `[SL6806]`
log: `picocom /dev/ttyACM0`, or `cat` it. It no longer answers the boot ROM's USB commands; later builds go in over
that port instead, with no power cycle:

```sh
scripts/sl6806/serial_upload.py build-sl6806/app [--log SECONDS]   # the game running
```

It stops the game, rewrites the 4 KiB sectors that differ (each read back), and restarts into the new firmware (about
25 s for the whole engine, 3 s when nothing changed). A firmware from before this tool, or a stuck one, needs
`upload.bash` in bootloader mode. A power cycle without the bootloader button starts nothing usable (nothing boots this
firmware from flash yet): run `upload.bash` again, which skips the unchanged flash.

## Developing without power cycles

`SL6806_DEV=1 scripts/sl6806/build.bash ...` builds the same firmware in poll mode (into `BUILD_DIR/app-dev`): each
poll of `scripts/sl6806/monitor.bash` runs one boot step or one frame, so USB stays up and the `[SL6806]` log shows in
the monitor. The game runs only while the monitor does. To replace it, type `release` in the monitor (the engine stops
and the flash goes back to the boot ROM's mode), quit the monitor, and run `upload.bash` again: no power cycle.

## Games on the TF card

With a FAT16/FAT32 card holding a game folder's contents in `/rpg2k` (`/rpg2k/RPG_RT.ldb`, `/rpg2k/Title/...`), the
game comes from the card; without one, from the flash image below. Japanese file names work. Copy the build's
`wio/mrbgems/mruby-rgss/gothic.bin` to `/rpg2k/gothic.bin` for kanji, or keep it in the flash image. The card is read,
never written: a card game cannot save yet. Pictures are decoded into the heap (about 500 KiB): a game with big
pictures or a big map stops with "Out of memory".

Every 60 frames the log says how long they took and how much of it went to the panel, the keys and the card.

## The game in the flash

The game is RPG_RT's files (no `Music`, `Sound` or `Movie`: there is no audio), packed by `scripts/wio/game_rom.rb`
with its palette images decoded in, so they are drawn from flash instead of the heap; code and game share the 3.9 MiB.
`ruby scripts/gen/walk-game.rb DIR` writes a small game with one walkable map.

The flash is read four bits at a time when its chip's QE bit (status register 2) is set, about twice as fast as
otherwise. The firmware only reads QE; set it once with the chip's own write-status command (06h, then 01h with
SR1 and 0x02).

## Screen and controls

The 240x296 panel is turned landscape (296x240); the game's 320 columns are narrowed to 296.

| Player | In the game |
|---|---|
| Touch away from the screen's centre | Up/Down/Left/Right, towards the touch |
| Touch near the centre | confirm |
| Volume + | confirm |
| Volume − | cancel, open the menu |

Boot steps and anything that stops the game are shown on the panel. The hot code (`app/wio/qspi_xip_hot.txt`) runs
from SRAM, the rest from flash.
