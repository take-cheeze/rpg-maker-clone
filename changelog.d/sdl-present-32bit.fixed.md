- **Desktop and browser:** showing a frame no longer goes through SDL's slowest
  drawing path. At 816x624 it takes about 1 ms instead of 9, and about 0.5 ms
  instead of 6.6 for a 320x240 game in its doubled window; the picture is the
  same.
