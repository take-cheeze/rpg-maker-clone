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
leaves the player deaf: power-cycle it into bootloader mode and run `upload.bash` again. The payload never returns USB to the boot ROM: the player answers
USB again only after a power cycle into bootloader mode, and a power cycle without the bootloader button starts
whatever the flash holds, which is not the stock firmware any more and not this one either (nothing boots it from
flash yet: run `upload.bash` again, which skips the unchanged flash).

The game is RPG_RT's files (no `Music`, `Sound` or `Movie`: there is no audio), packed by `scripts/wio/game_rom.rb`;
code and game share the 3.9 MiB, and the link reports what is left.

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
