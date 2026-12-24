- **DLL code translated ahead of time is much faster** (`tools/dynrpg-emu`):
  loops stay inside one function, and multiplication, division and most of
  x87 no longer go back to the interpreter. The browser's DLL host can be
  built with translated DLLs too.
