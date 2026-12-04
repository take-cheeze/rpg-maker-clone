- Wio: the firmware has no runtime symbol table (MRB_NO_RUNTIME_SYMBOLS): every symbol is a compile-time one, and
  interning any other name raises; `WIO_NO_RUNTIME_SYMBOLS=0` keeps the table.
