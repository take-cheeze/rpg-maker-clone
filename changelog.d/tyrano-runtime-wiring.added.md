- **Tyrano (mvjs)**: wire the Tyrano runtime path — `runtime_available?` now
  tracks the embedded JS host, `main_loop` pumps the host timer/rAF queue,
  bridges `RGSS::Input` to Tyrano's DOM key events (Enter/Escape/arrows/etc.),
  and logs the first booted scenario. On-screen presentation and audio remain
  pending (M3/M4).
