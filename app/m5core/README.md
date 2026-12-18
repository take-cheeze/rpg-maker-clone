# M5Stack Core game firmware (spike)

The [Cardputer firmware](../cardputer/README.md) on an M5Stack Core with 16 MB of flash (ESP32, ILI9341, microSD; a
Gray has no PSRAM, a Fire's is used when found). **A game reaches its title screen; play is untried.**

```sh
nix develop .#mrbbc -c scripts/m5core/build.bash build-m5core
esptool.py -c esp32 -b 921600 write_flash --flash_mode dio --flash_size 16MB --flash_freq 80m \
  0x1000 build-m5core/pio/m5core/bootloader.bin 0x8000 build-m5core/pio/m5core/partitions.bin \
  0x10000 build-m5core/pio/m5core/firmware.bin
```

The game is the folder's contents in `/rpg2k` on a FAT32 card, plus `gothic.bin` (the kanji face, from
`build-m5core/mrbbc/gen_rgss/`) for a Japanese game.

The first boot after the pictures, database or maps change converts the pictures on the board into
`/rpg2k/wio_bitmaps.bin`, so the card needs room for it. The database, maps and pictures are copied to flash as they are used and read from there.

The card can be written in place over USB (needs pyserial; `format` erases the whole card):

```sh
scripts/cardputer/sd_upload.py /dev/ttyUSB0 info      # what is on the card
scripts/cardputer/sd_upload.py /dev/ttyUSB0 format    # FAT32
scripts/cardputer/sd_upload.py /dev/ttyUSB0 put GAME_DIR build-m5core/mrbbc/gen_rgss/gothic.bin
```

Music is the `.mid` files played one note at a time on the speaker. Sound effects are the WAV files in `Sound/` (PCM, 8 or
16-bit), three at once; WAV music is silent.

A FACES Gamepad Face gives the D-pad, A (confirm), B (cancel), Select and Start. The front buttons are cancel, down,
confirm.
