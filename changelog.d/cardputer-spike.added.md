- **Cardputer ADV** (the board AREA512 runs on): a firmware spike in `app/cardputer` runs the closed-world engine on the
  ESP32-S3 with the built-in 240x135 panel or TERM512's 320x240 one, the keyboard and the microSD card. It builds
  (`scripts/cardputer/build.bash`, CI job `cardputer`) but has not run a game on a board; no audio.
