- **Ren'Py** `.rpa` archives written by Ren'Py itself now open (the key masks
  the index, not the data), and `.rpyc` scripts compiled by Ren'Py 7.4 and 8.5
  read as their source: `show ... with`, screen parameters and `tag`,
  `for a, b in` loops, `python hide`/`in` blocks and keyword-only parameters.
  Checked by `scripts/renpy/testbed_check.rb` against real compiled fixtures.
