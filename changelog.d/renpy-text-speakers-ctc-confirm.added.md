- **Ren'Py** `[ ]` substitution reads whole expressions (`[facts[-1]]`,
  `[d['k']]`, `[x=]`) with every conversion flag (`!r !s !t !i !q !u !l !c`)
  and format specs; a say's speaker may be an expression (`store.e`,
  `cast[0] happy "..."`), matching the SDK's compiled `.rpyc`. Characters'
  click-to-continue indicators (`ctc`, `ctc_pause`, `ctc_timedpause`,
  `ctc_position`, or the game's `ctc` screen) are drawn; `MainMenu()` and
  `Quit()` ask yes/no through the game's `confirm` screen or a built-in
  prompt; `renpy.input(screen=...)` uses the game's screen.
