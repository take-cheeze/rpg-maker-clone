- **PSP:** the EBOOT now starts on real hardware instead of failing with
  `8002013C`; it no longer links `pspkernel`, whose libc stubs imported
  kernel-only libraries.
