- **M5Stack Core** (16 MB): a game firmware spike in `app/m5core`, the Cardputer's with the Core's screen, card, buttons
  and FACES Gamepad Face. It boots (`scripts/m5core/build.bash`, CI job `cardputer`); a game reaches its title screen; play is untried.
- **Cardputer, M5Stack Core**: `scripts/cardputer/sd_upload.py` formats and fills the microSD card over USB.
