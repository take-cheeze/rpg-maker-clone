- **Wio:** the mrbbc firmware keeps its hottest compiled Ruby (151 functions, 81% of the compiled Ruby's time in a
  desktop profile) and its call and yield dispatchers in internal flash instead of the QSPI flash: 73 KB moves, and the
  QSPI image fits again.
