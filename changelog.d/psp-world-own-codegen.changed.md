- The PSP EBOOT's RPG2000/2003 world is compiled by nfcxx's own code
  generator for the PSP (`mips_psp`) instead of through C and `psp-gcc`
  (`PSP_WORLD_BACKEND=c` keeps that route). The loaded size is the same
  (3,738,457 bytes against 3,745,309). The build also works again: the
  natives of `mruby-rgss/src/plugin_host.hxx` reach the lowering, and the
  runtime's POSIX layer builds for the PSP's libc. The `psp` job now runs
  when `scripts/psp/**` or the `3rd/nfcxx` pin changes.
