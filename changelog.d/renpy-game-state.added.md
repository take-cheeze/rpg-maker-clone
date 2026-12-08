- **Ren'Py game state**: `default`/`define` values, single-line `$` assignments
  (`=`, `+=`, `-=`), `if`/`elif`/`else` and `while` blocks, menu choices with
  `if` conditions and `[var]` interpolation in dialogue now run, on a small
  Python expression subset (literals, names, `and`/`or`/`not`, comparisons,
  `in`, arithmetic). Variables are kept in save slots. Covered by
  `scripts/renpy/testbed_check.rb` and `scripts/renpy/boot_check.bash`.
