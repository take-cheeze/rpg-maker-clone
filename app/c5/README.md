# ESP32-C5-Touch-LCD-2.8 firmware (spike)

The [Cardputer firmware](../cardputer/README.md) on the Waveshare
[ESP32-C5-Touch-LCD-2.8](https://docs.waveshare.com/ESP32-C5-Touch-LCD-2.8): an ESP32-C5 (RISC-V, 240 MHz,
8 MB PSRAM, 32 MB flash), a 2.8-inch 240x320 ST7789 with a CST3530 touch panel, a TF card and a BOOT key. The game is
drawn 320x240 in landscape.

**Runs with the 2026-12-19 engine** (`e11caa052`): the game plays with touch and music. With the current nfcxx pin the
firmware builds but
has not been run.

Sound is the game's WAV effects and MIDI music, as on the [M5Stack Core](../m5core/README.md), through the ES8311 to the
speaker connector. The music needs the sound bank the build writes (`SOUNDFONT=my.sf2` to pick another), flashed once
with the partition table. WAV music is silent.

## Building and flashing

```sh
nix develop .#mrbbc -c scripts/c5/build.bash build-c5    # libmruby for RISC-V, then ESP-IDF via PlatformIO
# build-c5/pio/c5/{bootloader,partitions,firmware}.bin
```

The project pins PlatformIO's `espressif32@9.0.0`: the Xtensa boards' 6.9.0 has no ESP32-C5 board.

```sh
esptool.py -c esp32c5 -b 460800 write_flash --flash_mode dio --flash_size 32MB --flash_freq 80m \
  0x2000 build-c5/pio/c5/bootloader.bin 0x8000 build-c5/pio/c5/partitions.bin \
  0x10000 build-c5/pio/c5/firmware.bin 0x800000 build-c5/sound_bank.bin
```

The game is the folder's contents in `/rpg2k` on a FAT32 TF card, as on the [Cardputer](../cardputer/README.md).

## Hardware

| | |
|---|---|
| LCD (ST7789) | SPI2, shared with the TF card: SCLK 6, MOSI 7, MISO 8, DC 9, CS 10, 80 MHz |
| Reset, backlight | CH32V003 IO expander on I2C0 (SDA 0, SCL 1, 400 kHz, address 0x24): EXIO1, PWM |
| TF card | CS 23 on the shared bus |
| Touch (CST3530) | I2C0 at 0x58, reset on EXIO0 (interrupt pin 5 unused: the game polls) |
| BOOT key | GPIO 28, active low |
| Audio (ES8311) | I2C0 at 0x18; I2S BCLK 24, LRCLK 25, data 26; amplifier on EXIO3 |

## Keys

There is no keyboard. The touch panel's lower-left disc is a D-pad (the touch's offset from its centre picks the
direction past a dead zone), the lower-right corner is confirm, and the BOOT key is cancel. Both zones show as see-through
buttons over the game.
