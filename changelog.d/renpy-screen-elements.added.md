- **Ren'Py screens** gain `viewport`/`vpgrid` (clipped, scrolled with
  up/down), `bar`/`vbar` (adjustable `VariableValue` bars), `input` (shows its
  default; no text entry, and `renpy.input()` returns its default), `button:`
  blocks, `on "show"`/`"hide"`, `at` transforms and text that wraps to its
  container. The mouse hovers and clicks screen buttons, menu rows and save
  slots, and a click advances dialogue. The game's title screen also takes
  `Continue()`, `FileLoad(slot)` and `Start("label")`.
