# The Maniac Patch (RPG Maker 2003)

[The Maniac Patch](https://bingshan1024.github.io/steam2003_maniacs/) (マニアクスパッチ) extends RPG Maker 2003: event
commands take more kinds of values, and there are new commands. `Game::Maniac` (`mruby-rpg2k/mrblib/game/maniac.rb`)
runs them. It turns on when `RPG_RT.exe` names the patch, when the folder has `accord.dll`, or at the first command only
the patch has. Other games are not affected.

No game made for the patch has been tried yet. The commands follow the patch's documentation, parameters its editor saved,
and EasyRPG Player's behaviour.

## What works

- Variables of 32 bits, with the operators `| & ^ << >>`.
- Control Variables: every operand but the battle gauge, and targets given by variables or an expression.
- Conditional Branch: indirect switches and variables, text, expressions, "event exists".
- Loops that count, loops with a condition, and Break and Continue across several levels.
- Values by variable in the commands for pictures, sounds, music, faces, names and graphics.
- Pictures by a corner or side, blended (multiply, add, overlay), flipped, at an angle, with a height of their own, or
  as cells of a sheet, still or moving. Up to 1000 pictures, and ones that a change of map leaves.
- Text as a picture, with the system font: its box, frame, size and line spacing.
- Facts about a picture, its pixels, editing them, and changing pictures' numbers.
- The keyboard's keys and the mouse's buttons, except the wheel.
- Moving the camera by pixels or to a pixel. Its duration is taken as tenths of a second.
- Moving a picture relative to where it is, erasing a range of pictures, and waits and moves counted in frames.
- Text variables: `\t[n]` in messages, Control Strings, `Text/*.txt` files, and saving them.
- Variable arrays, computed commands (Call Command), save and load without the menu, information about a save, and the
  mouse's place.

## What does not

Each is logged once when a game uses it, except where a line below says otherwise.

- **Pictures:** other fonts and sizes for text, writing one to a file, tiles drawn on one, layers, and the screen's tint
  on one. A save keeps only what a stock picture has, so text pictures are gone after loading. Layers and tint are not
  logged.
- **Text:** regular expressions, and the message codes other than `\t`. The unknown message codes are not logged.
- **Loops:** "for each". The count of a loop in progress is not saved: after loading, it starts anew.
- **Input:** the mouse wheel and joypads.
- **Battle commands**, Rewrite Map, the shared save, erasing or restoring another event,
  scripts, the console.
- **Game options** (frame rate, picture limit, mouse in messages) are ignored without a word.
- The Wio Terminal's build leaves the patch out.
