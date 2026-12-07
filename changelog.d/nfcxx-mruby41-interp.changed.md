- `3rd/nfcxx` moves to nfcxx 55d19ee7: bc2cpp's Ruby mrbc (`mrbc_rb`) can compile mruby 4.1's brace-less interpolation
  (`"#@ivar"`, `"#@@cvar"`, `"#$gvar"`) with `--mruby41`. The engine's own build keeps the pinned fork's reading, so its
  bytecode is unchanged.
