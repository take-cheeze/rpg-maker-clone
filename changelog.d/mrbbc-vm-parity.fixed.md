- The mrbbc desktop build now behaves as the mruby VM build where the gem
  tests showed it did not: a copied Color, Tone, Rect, Table or Bitmap no
  longer writes through to the original, mixing strings of two encodings
  and `encode` to Shift_JIS no longer raise, `ENV` takes writes, and
  `Bitmap#draw_text` of a number draws it.
