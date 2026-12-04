- The `wio` CI job links its boot, Renode game and heapwalk firmwares side by side again, each in a build directory
  of its own, so one `pio run` can no longer remove another's output.
