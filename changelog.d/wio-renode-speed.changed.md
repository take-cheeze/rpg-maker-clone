- **Wio Terminal Renode runs are faster.** The run scripts' CPU hooks, play
  driver and clock-tree stubs are C# (`app/wio/renode/peripherals/Miscellaneous/`)
  instead of Python. The QSPI model's status reads touch 4 bytes of the XIP
  window instead of a 256-byte page, and only when the status changes rather
  than twice per poll (a Nepheshel scenario: 257 s -> 216 s, then 310 s -> 228 s
  on a slower machine). The firmware's frame-pacing wait sleeps on `WFI`
  instead of spinning on `micros()` (the CI play run: 60 s -> 45 s), and the
  QSPI driver's sector-erase wait sleeps on `WFI` between status polls (the
  scenario: 228 s -> 90 s on that slower machine; on the board an erase is
  seen done up to 1 ms late, about 2% of its 45 ms).
  `app/wio/renode/README.md` notes where a run's time goes.
