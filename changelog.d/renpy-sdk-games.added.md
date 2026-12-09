- **Ren'Py**: the SDK's own games play through headless
  (`scripts/renpy/sdk_games_check.rb`): files starting with a byte order mark,
  say `id` clauses, `pass`, multi-line `image` statements, the built-in `black`
  image, `testsuite`/`testcase` blocks, creator-defined statements with a
  script block, ATL `block:` / `on show:` / `subpixel` / `xcenter` /
  parameter expressions, screen `has side "..."` and `pass`, a bare
  `ShowMenu()`, `@gui.variant` and `build.*` calls.
