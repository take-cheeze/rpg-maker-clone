# MIRO / Lechong V99 (game power bank)

Board layer only: screen, buttons and clock. The engine does not boot here yet.

```sh
CSKY_PREFIX=/path/to/bin/csky-elf- app/v99/build.bash
app/v99/pack.py code_CHESS.bin.dfxz.stock build-v99/v99_hal_test.bin code_CHESS.bin.dfxz
```

Back up the card first. Copy the result over `YogaGameData/gamecode/code_CHESS.bin.dfxz` and start Chess; restore the
backup to get the game back.

| V99 | RGSS key |
|---|---|
| D-pad | Up / Down / Left / Right |
| A | C (confirm) |
| B, Y, Start | B (cancel, menu) |
| X, Select | A |
