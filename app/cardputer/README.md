# Cardputer ADV firmware (spike)

Runs the closed-world RPG2000/2003 engine on the [M5Stack Cardputer ADV](https://docs.m5stack.com/en/core/Cardputer-Adv)
(ESP32-S3 at 240 MHz, **512 KB internal SRAM, no PSRAM**, 8 MB flash executed in place, 240x135 ST7789V2, TCA8418
keyboard, microSD), the board [AREA512](https://github.com/engneer-hamachan/area512) is an OS for. It is the Wio
Terminal's engine library (`MRUBY_TARGET=wio`, `RGSS_WIO_EXTERNAL_HAL=1`) built by mrbbc for Xtensa, with this
directory's display, keyboard and card under it, as `app/sl6806` does for its player.

**No game has run on it yet.** With a TERM512 case the board boots and draws its status screen; the built-in panel,
the card, the keys and the game itself are untried. No audio (`tone()` is a stub: the speaker is an ES8311 on I2S).

## Building and flashing

```sh
nix develop .#mrbbc -c scripts/cardputer/build.bash build-cardputer     # libmruby for Xtensa, then ESP-IDF via PlatformIO
# build-cardputer/pio/cardputer/{bootloader,partitions,firmware}.bin
```

`CARDPUTER_ENV=cardputer_term512` builds the same firmware for TERM512's screen, into `pio/cardputer_term512`.

The partition table follows AREA512's, so the firmware goes over its 6 MB factory slot; **this removes AREA512 until it is
flashed again** (its release `firmware/Area512Adv.bin` is a merged image at 0x0):

```sh
esptool.py -c esp32s3 -b 460800 write_flash --flash_mode dio --flash_size 8MB --flash_freq 80m \
  0x0 build-cardputer/pio/cardputer/bootloader.bin 0x8000 build-cardputer/pio/cardputer/partitions.bin \
  0x10000 build-cardputer/pio/cardputer/firmware.bin
```

AREA512's own app installer (which copies a plain app image from the card into its 1.94 MB `ota_0` slot and leaves
AREA512 in place) does not fit: the image is 3.3 MB.

The game is the folder's contents in `/rpg2k` on a FAT32 card (`/rpg2k/RPG_RT.ldb`, `/rpg2k/Title/...`; file names
are UTF-8 on a CP932 volume). The engine sees it as `/rom`; a Japanese game also needs `gothic.bin` (from
`build-cardputer/mrbbc/gen_rgss/`) there. Saves go to the same folder. The log (`[Cardputer]`, with
the heap at every scene change) is on the USB serial/JTAG port.

`scripts/cardputer/sd_upload.py` writes the card over that port instead of a card reader (see the
[M5Stack Core's](../m5core/README.md); untested on the Cardputer).

## Limits

| | |
|---|---|
| Flash | 3.3 MB of the 6 MB factory slot (engine code and tables 3.6 MB in `libmruby.a`, XIP) |
| Static RAM | 43 KB data+bss, 58 KB IRAM code |
| Heap | what ESP-IDF leaves of the 512 KB, minus the engine task's 48 KB stack, the 10 KB game strip and the card's buffers; not measured, read it from the first log line |
| Pictures | converted on the board into `wio_bitmaps.bin` on the card, drawn from the 2 MB flash cache that also holds the database and maps |

## Screens

The game draws 320x240. The built-in 240x135 panel gets it stretched (columns 3 of 4, rows 9 of 16 kept), so text is
hard to read; TERM512's 320x240 ILI9341 (an ST7789 module is not supported) gets it 1:1.

| | Built-in | TERM512 |
|---|---|---|
| Panel | ST7789V2 on its own SPI3: MOSI 35, SCLK 36, DC 34, CS 37, RST 33, backlight 38 | ILI9341 on SPI2 (shared with the card): SCLK 40, MOSI 14, MISO 39, CS 5, DC 6, RST 3 |
| Card | SPI2, CS 12 | the same bus |

AREA512 picks the screen at build time (one binary per screen), as `cardputer` and `cardputer_term512` do here.

## Keys

| Keyboard | Game |
|---|---|
| `;` `,` `.` `/` (the printed arrows) or `w` `a` `s` `d` | up, left, down, right |
| Enter, Space, `z` | confirm |
| Backspace, `x`, `` ` `` | cancel, open the menu |
| Shift | the A button |
| `0`..`9`, `=`, `_` | RPG2003's number keys, plus, minus |
