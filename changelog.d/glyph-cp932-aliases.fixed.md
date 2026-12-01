- `～`, `－`, `∥`, `＼`, `￠`, `￡` and `￢` in Shift_JIS game text are drawn
  with the bitmap font instead of being left out, and a character no font has
  is now logged (`[RGSS] no glyph for U+XXXX`). On the Wio Terminal, half-width
  text no longer searches the card's kanji font on every draw.
