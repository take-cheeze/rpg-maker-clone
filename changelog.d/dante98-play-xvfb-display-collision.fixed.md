- **CI: Dante98 play smoke test no longer shares X display 128 with the
  NScripter boot check.** The two run concurrently in the build job's
  parallel group, so whichever started second found its Xvfb already taken
  and the engine aborted with `SDL: no video: x11 not available`. The play
  check now reserves display 121.
