# dynrpg-host

An experiment, separate from the engine: loads a [DynRPG](https://github.com/CherryDT/DynRPG) plugin DLL without
`RPG_RT.exe`, runs `onStartup` and `onInitFinished`, and reports each access to RPG_RT. Further arguments run in
order, after which the message lines, non-zero conditions, hero options and positions, variables and switches
are printed:

- `--set ID=VALUE` sets a variable, `--switch ID=1` a switch.
- `--actor ID=NAME` adds a database hero and its actor (whose own name is `"\x01"`, "as in the database", as in
  RPG_RT); the first four join the party.
- `--sound SLOT=FILE` names a database system sound (`cursor`, `decision`, `cancel`, `buzzer`, ...). Sounds the plugin
  plays are printed.
- `--monster SLOT=ID` puts database monster `ID` in battle slot 1-8.
- `--condition actor:ID=CONDITION` or `monster:SLOT=CONDITION` inflicts a condition.
- `--db KIND:ID=NAME` names a database record; `KIND` is `item`, `skill` (both take `NAME|DESCRIPTION`),
  `monster` (`NAME|ITEMID`), `condition`, `attribute`, `terrain`, `term` (vocabulary) or `degree` (of an actor already
  added).
- `--hero map=N`, `speed=N` or `charset=NAME` sets the hero.
- `--music SLOT=FILE` names a database system music (`title`, `battle`, `victory`, `inn`, `skiff`, `ship`,
  `airship`, `gameover`). Music the plugin plays is printed.
- `--message TEXT`, up to four times, adds a line to the message following the comments after it.
- `--new-game` calls `onNewGame`.
- `--comment '@name p1, p2'` calls `onComment` with the parsed comment.

Variables, switches and Delphi strings work. A plugin's debug console stays on the host's output. A plugin's patches to RPG_RT's code are reported and otherwise have no
effect.

```bash
tools/dynrpg-host/test.bash build/dynrpg-host
```

```bash
cd build/dynrpg-host && env -i HOME="$HOME" PATH="$PATH" wine ./dynrpg-host.exe /path/to/plugin.dll
```

Exit status: 0 ran cleanly, 1 could not load, 2 the plugin refused to start, 3 a callback faulted.

`--serve <plugin.dll>...` instead keeps several plugins loaded and answers the engine on stdin/stdout
([docs/dynrpg.md](../../docs/dynrpg.md); the protocol is described in `protocol.hpp`).

Checked against a running RPG_RT. On 1.09: the database catalogs and terms, system sounds and music, and the hero's
map, speed and charset. On 1.08 with DynRPG 0.20: comment text and parsing, switches, variables, actor ID, name,
degree, flags and conditions, the monster list and the `SaveNN.dyn` a save writes. One difference is deliberate: 0.20
hands a plugin an empty string for `N2`, where this host gives the hero's name. Loading a save, and anything on real
Windows, has not been checked.

Limits:

- Under `--serve` heroes have their level, experience, HP, MP, stats, equipment, flags, name and conditions; their
  graphics, battle commands and state in battle are zero.
- Database records and monsters, and actors set by the options above, hold only what those options set; the
  inventory is zero. RPG_RT's other objects (map, screen, battle, ...) are zeroed memory, and its other functions
  return 0. A callback that depends on them faults or reads zeros.
- A fault during the DLL's own load (static initialisation) still ends the process.
- `onFrame` runs under `--serve` only; a plugin whose `onFrame` faults gets no more frames. It can draw: images load
  (indexed PNG, BMP and XYZ) and go on the canvas with their transparency, plain or stretched, and pixels can be set
  directly. `Image::drawText` writes in the Shinonome font with the System graphic's colours, and the images' colour
  controls apply. The canvas's brightness has no effect, and the shop and hero naming screens count as the map.
- [docs/dynrpg.md](../../docs/dynrpg.md) lists the callbacks that run. The save and load ones run under `--serve`
  only, keeping plugin data in `SaveNN.dyn` in the working directory.
- Loading a plugin runs its native code with your permissions. Only load DLLs you trust.
