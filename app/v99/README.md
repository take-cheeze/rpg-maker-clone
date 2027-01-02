# MIRO / Lechong V99 (game power bank)

Screen, buttons, clock, card files, sound output, and the RPG2000/2003 engine, which boots a small test game. Game sound is
not connected, and saving is untested.

```sh
CSKY_PREFIX=/path/to/bin/csky-elf- app/v99/build.bash
app/v99/pack.py code_CHESS.bin.dfxz.stock build-v99/v99_hal_test.bin code_CHESS.bin.dfxz
```

`v99_files_test.bin` checks the file calls and leaves `v99test.bin` on the card. Deleting a file is not supported yet.

The stock loader takes at most 1 MB of image. For anything larger, pack `v99_boot.bin` into Chess once and put
programs linked with `v99_app.ld` (such as `v99_app_test.bin` as `app.bin`) in the card's `/v99` folder; a menu lists
them.

**Game list.** To keep several games on the card, write their folder names under `/rpg2k` in `/v99/games.txt`, one per
line (`#` starts a comment). The loader lists those folders that hold an `RPG_RT.ldb`; pick one with the D-pad and A.
When the game ends (Shutdown), the list comes back. With the list, the loader goes straight to it and the other programs
in `/v99` are not offered. Without `games.txt`, the engine plays `/rpg2k` itself, as before.

Back up the card first. Copy the result over `YogaGameData/gamecode/code_CHESS.bin.dfxz` and start Chess; restore the
backup to get the game back.

Sound goes through the stock game's driver: 8 kHz, mono, signed 16-bit (`v99_audio_test.bin` as `audio.bin`).

The engine is `app/v99/build_engine.bash BUILD_DIR` (in `nix develop .#mrbbc`); put `engine.bin` in `/v99` and the game
folder's contents in `/rpg2k` on the card. The compiled Ruby is shrunk by nfcxx's
`scripts/csky-outline.py` (`CSKY_OUTLINE` names another copy). About 1.4 MB is left for game data. Errors go to `/v99/engine.log`.

Never hold two firmware files open: closing them resets the device (`v99_files.cxx` opens one per transfer).

| V99 | RGSS key |
|---|---|
| D-pad | Up / Down / Left / Right |
| A | C (confirm) |
| B, Y, Start | B (cancel, menu) |
| X, Select | A |
