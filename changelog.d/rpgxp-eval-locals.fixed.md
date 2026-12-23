- **RPG Maker XP / VX**: the source an `eval` runs reads the caller's local variables
  (`eval("actor.armor#{i}_id")`), and `pack('l!')` is 4 bytes, as under RGSS, so a structure a script packs for a
  DLL is the one the DLL reads. Both need the nfcxx this build pins to have `mrbc_rb --eval-locals` and
  `MRBBC_PACK_LONG`.
