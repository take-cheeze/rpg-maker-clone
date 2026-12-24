- **Ren'Py** creator-defined statements can read the block below them: the lexer
  has every method of Ren'Py's reference, script read with `renpy_statement` or
  `renpy_block` runs, and `next`, `label`, `post_execute`, `post_label`, `init`,
  `execute_init` and `execute_default` work, in compiled scripts too. Python's
  `eval()` is available to them.
