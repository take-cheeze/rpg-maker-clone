# RPG2000/2003 on iPod nano 7th generation

The whole engine (nfcxx's mrbbc build, as on the Wio Terminal) as an app for a jailbroken nano 7G running the
[nano7-untethered](https://github.com/olievans123/nano7-untethered) loader.

```sh
# needs arm-none-eabi-gcc, Ruby >= 3.4 and Python 3 with pyelftools
scripts/nano7/engine_build.bash /path/to/nano7-untethered/nanoapps build-nano7
```

Put `build-nano7/app/rpg2k.hbapp` on the iPod as `/Apps/Executables/RPG2k.hbapp`, add an `RPG2k` entry to
`/Apps/AllApps.pack` (the loader's catalog), and copy the game folder's contents to `/Apps/Data/RPG2k`. The log is
`/Apps/Data/RPG2k/rpg2k.log`.

Hold the iPod with the Home button on the left. The green button is OK, the red one is cancel; touching the game
moves in that direction, and its centre is OK.

Limits: no sound. Memory is tight: the app uses about 2.6 MB and the game up to 3.5 MB of the rest.

`make -C app/nano7/engine ... sim` links the app for `qemu-arm` (`sim/sim.c`), to run it without the device.
