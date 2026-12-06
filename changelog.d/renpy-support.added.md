- **Ren'Py visual-novel projects boot**: a new `mruby-renpy` gem detects
  `game/*.rpy` projects, parses the script subset (labels, say, menu/choices,
  scene/show/hide, jump/call/return, define/image) into a small interpreter,
  and renders dialogue and menus through the RGSS stack. Compiled-only
  `.rpyc` and `.rpa` trees are refused with a clear log. Covered by
  `scripts/renpy/testbed_check.rb` and `scripts/renpy/boot_check.bash`.
