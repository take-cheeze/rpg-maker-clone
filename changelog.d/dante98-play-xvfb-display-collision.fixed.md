- **CI: Dante98 play smoke test no longer shares an X display with the
  NScripter boot check or the RGSSAD asset check.** All three run
  concurrently in the build job's parallel group, so whichever started
  second found its Xvfb already taken and the engine aborted with
  `SDL: no video: x11 not available`. The play check now reserves display
  131, past every reserved number.
