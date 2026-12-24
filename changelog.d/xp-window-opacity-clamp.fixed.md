- **RPG Maker XP games no longer hang on their first message.** A window's
  `opacity`, `back_opacity` and `contents_opacity` stay within 0..255, as in
  RGSS: the stock message window adds 24 to `contents_opacity` each frame and
  waits for it to be 255, which it stepped over.
