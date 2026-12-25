# The Maniac Patch (RPG Maker 2003)

[The Maniac Patch](https://bingshan1024.github.io/steam2003_maniacs/) (マニアクスパッチ) extends RPG Maker 2003: event
commands take more kinds of values, and there are new commands. `Game::Maniac` (`mruby-rpg2k/mrblib/game/maniac.rb`)
runs them. It turns on when `RPG_RT.exe` names the patch, when the folder has `accord.dll`, or at the first command only
the patch has. Other games are not affected.

No game made for the patch has been tried yet. The commands follow the patch's documentation, parameters its editor saved,
and EasyRPG Player's behaviour.

## What works

- Variables of 32 bits, with the operators `| & ^ << >>`.
- Control Variables: every operand, and targets given by variables or an expression.
- Conditional Branch: indirect switches and variables, text, expressions, "event exists".
- Loops that count, loops with a condition, and Break and Continue across several levels. A save keeps the count of a
  loop in progress, in the fields EasyRPG Player uses.
- Erasing another event and bringing one back, where it was.
- Rewrite Map, with one tile or numbers from variables. The edges of terrain follow unless the command says not to. As
  with Tile Substitution's, the tiles last until the map is left and are not saved.
- The save that all of a game's saves share (`Save.lgs`), for switches and variables.
- Values by variable in the commands for pictures, sounds, music, faces, names and graphics.
- Pictures by a corner or side, blended (multiply, add, overlay), flipped, at an angle, with a height of their own, or
  as cells of a sheet, still or moving. Up to 1000 pictures, and ones that a change of map leaves.
- Text as a picture: its box, frame, size, line and letter spacing, bold, gradient and shadow. Another font or size uses
  the file of that name in the game's `Font/` folder, else the engine's outline font. MS Gothic and MS Mincho at size 12
  are the engine's built-in font.
- Pictures in battles, for those with a battle layer, and erasing pictures when a battle ends.
- A save keeps all of the above, in the fields EasyRPG Player uses. Only pixels a game edited itself are lost.
- Facts about a picture, its pixels, editing them, writing one or the screen to a PNG file, and changing pictures'
  numbers.
- The keyboard's keys, the mouse's buttons and its wheel, and a gamepad's buttons with the keys bound to them.
- Moving the camera by pixels or to a pixel. Its duration is taken as tenths of a second.
- Moving a picture relative to where it is, erasing a range of pictures, and waits and moves counted in frames.
- Text variables: `\t[n]` in messages, Control Strings with regular expressions, `Text/*.txt` files, and saving them.
- Battles: Control Battle (a common event for a rising gauge, a shown number, a chosen target, a new state and a changed
  value), Control ATB Gauge, Change Battle Commands EX, Get Battle Info, and the common events that run at a battle's
  start or beside it.
- Variable arrays, computed commands (Call Command), save and load without the menu, information about a save, and the
  mouse's place.

## What does not

Each is logged once when a game uses it, except where a line below says otherwise.

- **Pictures:** tiles drawn on one, layers among the map's or the battle's parts, and the screen's
  tint on one. Layers and tint are not logged.
- **Text:** the message codes other than `\t`. They are not logged. Regular expressions are Onigmo's, whose rarer syntax
  differs from the patch's. A build without that library (the small devices') logs them and leaves the text as it is.
- **Loops:** "for each".
- **Battles:** when Control Battle's event waits, the battle stops until it ends and goes on with its own values: those
  the event sets afterwards are not read back. A battle's start event may not wait. "Win" and "Lose" keep their English
  names.
- Scripts and the console.
- **Game options** (frame rate, picture limit, mouse in messages) are ignored without a word.
- The Wio Terminal's build leaves the patch out.
