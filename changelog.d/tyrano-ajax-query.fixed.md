- **Tyrano (mvjs)**: the limited jQuery's `$.ajax`/`$.getScript` now strip the
  cache-buster query string before reading a local file, so `[loadjs]` (which
  appends `?<timestamp>`) and `loadTextSync` load their scripts/data instead of
  hitting a missing file.
