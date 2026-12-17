; KAG-family scenario runner fixture (synthetic; supported subset only).
; Drives scripts/kag/interpreter_check.rb: labels, jump/call/return and
; ordered text/tag/wait events. Not a real game script; contains no TJS.

*start

The run begins here.
[bg storage="room.jpg"]
"Hi," she said,[r] "there."
[cm]
[jump target="*land"]
SKIP_ME
[er]
*land
Landed after jump.
[call target="*sub"]
After call returned.
[p]
[jump target=*finish]

*sub
Subroutine body.
[er]
[return]

*finish
Final line.
[cm]
