; KAG-family .ks parser coverage fixture (SYNTHETIC; no real game/proprietary data).
; Broadens the #3925 common-subset lexer: &/* value-ref markers, robust quoted
; attrs, structural control/macro/eval tags and mixed line forms. Parse-only.

*start

[bg storage="room.jpg"]
[chara_new name="chara" storage="c.png" x=100 y=200]

; expression / value-ref markers (& and *) are raw text/attr data, never evaluated
Hello &f.name, you have &f.gold gold.
Selected *sf.item from &sf.list.
[eval exp="&f.counter = &f.counter + 1"]
[bg storage="&sf.file"]
[call target=*common]

; robust quoting: escaped quotes, plus commas/equals/colons/parens/brackets inside
[msg text="she said \"hi, there\" okay"]
[tip text="a: b, c=d, (e) and [nested] brackets"]
[link target="*next" text="Go, go!" flag]

; flow / interaction / message waits are generic raw nodes (no execution)
[jump target="*next"]
[button graphic="btn.png" x=10 y=20 target=*start]
[choice text="Yes" target="*yes"]
[cm][er][p]
[return]

; control / loop / macro / eval structural tags -- recorded raw, not executed
[if exp="(&f.a == 1 || &f.b == 2) && &f.c"]
[elsif exp="&f.other > 0"]
[else]
[endif]
[loop]
[endloop]
[macro name=greet]
[endmacro]

; mixed text + multiple tags + narration on one line (tag-per-line is above)
Before [r] middle [p] after.

*common
[cm]
