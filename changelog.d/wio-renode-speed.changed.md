- **Wio Terminal Renode runs are faster.** The run scripts' CPU hooks, play
  driver and clock-tree stubs are C# (`app/wio/renode/peripherals/Miscellaneous/`)
  instead of Python. The QSPI model's status reads touch 4 bytes of the XIP
  window instead of a 256-byte page, and only when the status changes rather
  than twice per poll (a Nepheshel scenario: 257 s -> 216 s, then 310 s -> 228 s
  on a slower machine). The firmware's frame-pacing wait sleeps on `WFI`
  instead of spinning on `micros()` (the CI play run: 60 s -> 45 s).
  `app/wio/renode/README.md` notes where a run's time goes.
