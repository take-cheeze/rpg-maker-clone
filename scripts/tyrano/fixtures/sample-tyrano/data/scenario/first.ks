; TyranoScript/KAG sample scenario (synthetic layout fixture; NOT a real game).
; Used by scripts/tyrano/testbed_check.rb. The shared KAG lexer parses it; no JS runs.

*start

[bg storage="room.jpg"]
[chara_new name="chara" storage="c.png" x=100]

The room was quiet. This is plain narration text.
"Hello there," she said,[r] "welcome."

[jump target="*next"]

*next
[cm]
