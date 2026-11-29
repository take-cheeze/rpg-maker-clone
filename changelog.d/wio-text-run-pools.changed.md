- **Wio:** a deferred bitmap keeps its text runs in two pools (glyph masks and
  cell colours) instead of a heap block and 64 bytes per run, and a run's
  shadow shares its glyph's mask; the field menu's and battle's windows hold
  about 3 KB less.
