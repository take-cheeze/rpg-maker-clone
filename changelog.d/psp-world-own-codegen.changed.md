- The PSP EBOOT's RPG2000/2003 world is compiled by nfcxx's own code
  generator for the PSP (`mips_psp`) instead of through C and `psp-gcc`
  (`PSP_WORLD_BACKEND=c` keeps that route). The world is 7 % smaller that way
  (3,474,421 bytes loaded against 3,734,813). The build also works again: the
  runtime's POSIX layer builds for the PSP's libc (no `poll`, no
  `sigaction`). The `psp` job now runs
  when `scripts/psp/**` or the `3rd/nfcxx` pin changes.
