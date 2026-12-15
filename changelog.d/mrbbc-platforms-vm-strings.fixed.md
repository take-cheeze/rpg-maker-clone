- The Maix, PSP, Wio and SL6806 mrbbc builds handle strings and `ENV` as the
  mruby VM build does: mixing strings of two encodings and `encode` to
  Shift_JIS no longer raise, and `ENV` takes writes.
