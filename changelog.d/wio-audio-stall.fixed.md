- **Wio Terminal: starting a BGM or sound effect no longer freezes the game for seconds.** The audio search
  tried 13 spellings of a name in the game's root folder, then more in `Music/` or `Sound/`, and every failed
  open on the card scanned a directory of hundreds of entries three times over. A new sound effect cost about
  4 s and a new BGM about 4 s (the battle start stalled for 10 s). The backend now declares
  `RGSS_AUDIO_MIDI_ONLY` and `RGSS_AUDIO_SE_PATHLESS`, so only `.mid` spellings are searched, `Music/` and
  `Sound/` come first, and a sound effect looks for no file; a failed open recovers only a save, and the last
  file opened is reopened without a second directory scan. The melody tables take 3.6 KB less RAM.
