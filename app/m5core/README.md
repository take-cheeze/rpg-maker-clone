# M5Stack Core game firmware (spike)

The [Cardputer firmware](../cardputer/README.md) on an M5Stack Core with 16 MB of flash (ESP32, ILI9341, microSD; a
Gray has no PSRAM, a Fire's is used when found). **It boots; no game has run on it.**

```sh
nix develop .#mrbbc -c scripts/m5core/build.bash build-m5core
esptool.py -c esp32 -b 921600 write_flash --flash_mode dio --flash_size 16MB --flash_freq 80m \
  0x1000 build-m5core/pio/m5core/bootloader.bin 0x8000 build-m5core/pio/m5core/partitions.bin \
  0x10000 build-m5core/pio/m5core/firmware.bin
```

The game is the folder's contents in `/rpg2k` on a FAT32 card, plus `gothic.bin` (the kanji face, from
`build-m5core/mrbbc/gen_rgss/`) for a Japanese game. The database and maps are copied to flash and read from there.

A FACES Gamepad Face gives the D-pad, A (confirm), B (cancel), Select and Start. The front buttons are cancel, down,
confirm.
