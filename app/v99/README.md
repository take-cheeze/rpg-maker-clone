# MIRO / Lechong V99 (game power bank)

Board layer only: screen, buttons, clock and card files. The engine does not boot here yet.

```sh
CSKY_PREFIX=/path/to/bin/csky-elf- app/v99/build.bash
app/v99/pack.py code_CHESS.bin.dfxz.stock build-v99/v99_hal_test.bin code_CHESS.bin.dfxz
```

`v99_files_test.bin` checks the file calls and leaves `v99test.bin` on the card. Deleting a file is not supported yet.

The stock loader takes at most 1 MB of image. For anything larger, pack `v99_boot.bin` into Chess once and put
programs linked with `v99_app.ld` (such as `v99_app_test.bin` as `app.bin`) in the card's `/v99` folder; a menu lists
them.

Back up the card first. Copy the result over `YogaGameData/gamecode/code_CHESS.bin.dfxz` and start Chess; restore the
backup to get the game back.

Sound goes through the stock game's driver: 8 kHz, mono, signed 16-bit (`v99_audio_test.bin` as `audio.bin`).

| V99 | RGSS key |
|---|---|
| D-pad | Up / Down / Left / Right |
| A | C (confirm) |
| B, Y, Start | B (cancel, menu) |
| X, Select | A |
