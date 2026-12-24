- Desktop: walking on an RPG Maker 2000/2003 map takes 7 to 14% fewer instructions. The compiler resolves more method calls
  without a lookup: `size`, `<<` and `getbyte` on core values, and accessors on a map's events.
