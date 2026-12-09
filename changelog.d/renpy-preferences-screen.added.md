- **Ren'Py** has a preferences screen, opened by `ShowMenu("preferences")`
  from the quick menu, the title or the game menu: the game's own
  `screen preferences` when supported, else a built-in one with display,
  skip (unseen text, after choices), text speed, auto-forward time and
  music/sound/voice volume. Values persist, survive rollback and drive text
  reveal, auto-forward and audio. The quick menu highlights the hovered
  button and takes left/right and confirm. Covered by the `preferences`
  section of `scripts/renpy/testbed_check.rb` and `boot_check.bash`.
