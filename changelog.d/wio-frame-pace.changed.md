- **Wio Terminal: map frames take about 35% less time.** The mrbbc method cache (`MRBBC_LOOKUP_CACHE`) goes from 8 to 128
  entries (about 3 KB of RAM, paid for by the melody tables' 3.6 KB), so a frame's dynamic sends hit it instead of
  scanning method tables in flash. A frame that overruns its period by more than a frame no longer also sleeps a
  whole period (the deadline was re-based on `now` and then a period added). Map 371 on a board: 200 ms to 128 ms a frame.
