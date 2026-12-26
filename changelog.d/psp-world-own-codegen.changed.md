- The PSP EBOOT's RPG2000/2003 world is compiled by nfcxx's own code
  generator for the PSP (`mips_psp`) instead of through C and `psp-gcc`
  (`PSP_WORLD_BACKEND=c` keeps that route). The world is 10 % smaller that way
  (3,363,421 bytes loaded against 3,735,681), and the link leaves out what
  nothing reaches (471 KB): `EBOOT.PBP` goes from 10,299,449 bytes to
  9,660,701. The build also works again: the
  runtime's POSIX layer builds for the PSP's libc (no `poll`, no
  `sigaction`). The `psp` job now runs
  when `scripts/psp/**` or the `3rd/nfcxx` pin changes.
