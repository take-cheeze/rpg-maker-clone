- Wio: the firmware leaves out the `[RPG2k]`/`[RGSS]` lines that log a recovered error (the world strip's `debug` pass
  is on by default), about 17 KB smaller; `WIO_WORLD_STRIP=nofloat,inline,profiler` builds them back in.
