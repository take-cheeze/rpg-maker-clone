- **Wio:** the engine's frozen constant tables (direction deltas, turn maps, key codes, extension and audio folder
  lists, command ids) are static objects in flash instead of heap Arrays and Hashes, and a Hash takes 48 bytes instead
  of 64 (nfcxx `rom_lit_object`, `MHash`). Their nested Arrays and Strings are frozen explicitly, which a write
  would have raised on already.
