- **Wio**: the firmware no longer links mruby-fiber. Like the closed build, it
  takes the source-less stand-in gem; Fiber is bc2cpp's own C++ Fiber, or absent
  when bc2cpp proves no Fiber is made.
