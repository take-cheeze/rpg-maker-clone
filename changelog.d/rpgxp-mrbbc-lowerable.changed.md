- **RPG XP/VX:** the engine's Ruby now lowers completely with nfcxx's mrbbc in module mode (it left 4 of 1,316 functions
  out): the `module_function` workaround for mruby moved to `module_function_compat.rb`, which an mrbbc build omits, and
  the per-frame `Graphics.update` wrapper is made with `define_method` instead of a `def` inside a block.
