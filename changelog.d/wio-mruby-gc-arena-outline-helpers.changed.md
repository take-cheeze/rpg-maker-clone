- **Wio:** the firmware is about 1.2 KB smaller in internal flash and 4.4 KB
  smaller in QSPI. mruby's GC arena fields now sit where Thumb-2's short
  loads reach them, and `mrb_class`/`mrb_type`/`mrb_integer_func`/`mrb_int_value`
  are one shared function each (`MRB_OUTLINE_HELPERS`).
