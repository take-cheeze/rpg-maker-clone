- The mrbbc builds keep the methods the compiled Ruby defines in flash instead of
  a heap entry each: the Wio firmware (`WIO_MRBBC=1`) needs about 350 KB of heap
  at init instead of 690 KB. It does not fit the board's RAM yet.
