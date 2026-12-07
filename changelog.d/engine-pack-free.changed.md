- The RPG2000/2003 engine, its LCF codec and the RGSS audio helpers no longer
  call `Array#pack` / `String#unpack`, so the VM-free builds (Wio) leave
  mruby-pack's natives out. `LCF::ShortArray.unpack` is now
  `LCF::ShortArray.from_lcf`, and `LCF.pack_int8` packs bytes natively.
