# Unit tests for mruby-nscr: the script loader, the interpreter (run headless,
# its waits answered here) and the archive decoders, on small synthetic input.
# scripts/nscr/boot_check.bash plays a whole fixture game on the real binary.

# Plays `src` to its end: every click, delay and effect is answered at once and
# choices take `picks` in turn. Returns [interpreter, texts shown, ops queued].
def nscr_play(src, picks = [])
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  texts = []
  ops = []
  picks = picks.dup
  200.times do
    wait = interp.run
    ops.concat(interp.ops)
    interp.ops.clear
    case wait[0]
    when :end
      return [interp, texts, ops]
    when :click
      texts << wait[1]
      interp.resume
    when :select
      texts << wait[1].map { |row| row[2] }.join("|")
      interp.choose(picks.shift || 0)
    when :button
      texts << "buttons #{wait[1].map { |pair| pair[1] }.join(',')}"
      interp.press(picks.shift || 0)
    when :bexec
      texts << "bexec #{wait[1].join(',')}"
      pick = picks.shift
      interp.bexec_hover(pick)
      interp.bexec_answer(pick.nil? ? "RCLICK" : "S#{pick}", pick)
      ops.concat(interp.ops)
      interp.ops.clear
    when :yield
      nil
    else
      interp.resume
    end
  end
  raise "the script did not end"
end

NSCR_GAME = "*define\ngame\n*start\n".freeze

# A string of "0"/"1" as bytes, zero padded.
def nscr_bits(bits)
  out = []
  i = 0
  while i < bits.size
    out << (bits[i, 8] + "0000000")[0, 8].to_i(2)
    i += 8
  end
  out.pack("C*")
end

def nscr_byte(v)
  s = v.to_s(2)
  "0" * (8 - s.size) + s
end

# ---- Script -----------------------------------------------------------------

assert "NScr::Script reads the header, the labels and CRLF lines" do
  s = NScr::Script.new(";mode800,value1000\r\n*define\r\ngame\r\n  *Start\r\nend\r\n")
  assert_equal 800, s.width
  assert_equal 600, s.height
  assert_equal 1000, s.global_border
  assert_equal 1, s.labels["define"]
  assert_equal 3, s.labels["start"]
  assert_equal "game", s.lines[2]
end

assert "NScr::Script defaults to 640x480 and keeps the first of two labels" do
  s = NScr::Script.new("*a\n*a\n")
  assert_equal [640, 480, 200], [s.width, s.height, s.global_border]
  assert_equal 0, s.labels["a"]
end

assert "NScr::Script.decode_dat undoes nscript.dat's XOR" do
  plain = "*define\ngame\n"
  coded = plain.bytes.map { |b| b ^ 0x84 }.pack("C*")
  assert_equal plain, NScr::Script.decode_dat(coded)
end

# ---- variables and expressions ----------------------------------------------

assert "NScr::Script.decode_sec undoes nscr_sec.dat's five-byte XOR" do
  key = [0x79, 0x57, 0x0d, 0x80, 0x04]
  plain = "*define\ngame\n"
  packed = ""
  plain.bytes.each_with_index { |b, i| packed << (b ^ key[i % 5]).chr }
  assert_equal plain.bytes, NScr::Script.decode_sec(packed).bytes
end

assert "mov, add and the arithmetic commands" do
  interp, = nscr_play(NSCR_GAME + "mov %0,2+3*4:add %0,1:sub %0,5:mul %0,3:div %0,4:mov %1,%0 mod 4\n" \
                                  "mov %2,-7/2:mov %3,(1+2)*-3:inc %4:inc %4:dec %5\nend\n")
  assert_equal 7, interp.num(0)
  assert_equal 3, interp.num(1)
  assert_equal(-3, interp.num(2))
  assert_equal(-9, interp.num(3))
  assert_equal 2, interp.num(4)
  assert_equal(-1, interp.num(5))
end

assert "string variables, aliases and indirection" do
  interp, = nscr_play("*define\nnumalias score,10\nstralias hero,\"Aya\"\ngame\n*start\n" \
                      "mov %score,5:mov $score,hero+\"!\":mov %1,score:mov %%1,9\n" \
                      "itoa $2,%score:atoi %3,\"42\":len %4,\"aあ\":mid $5,\"abcdef\",2,3:cmp %6,\"a\",\"b\"\nend\n")
  assert_equal 9, interp.num(10)
  assert_equal "Aya!", interp.str(10)
  assert_equal "9", interp.str(2)
  assert_equal 42, interp.num(3)
  assert_equal 3, interp.num(4)
  assert_equal "cde", interp.str(5)
  assert_equal(-1, interp.num(6))
end

assert "arrays: dim, element access and movl" do
  interp, = nscr_play(NSCR_GAME + "dim ?0[2][3]:mov ?0[1][2],7:mov %0,?0[1][2]+1\n" \
                                  "dim ?1[2]:movl ?1,4,5,6:mov %1,?1[2]:mov3 %10,1,2,3\nend\n")
  assert_equal 8, interp.num(0)
  assert_equal 6, interp.num(1)
  assert_equal [1, 2, 3], [interp.num(10), interp.num(11), interp.num(12)]
end

# ---- control flow -----------------------------------------------------------

assert "if / notif run the rest of the line or skip it" do
  interp, = nscr_play(NSCR_GAME + "mov %0,3:mov $0,\"x\"\n" \
                                  "if %0>2 && $0=\"x\" mov %1,1:mov %2,1\n" \
                                  "if %0<>3 mov %3,1:mov %4,1\n" \
                                  "notif %0==4 mov %5,1\n" \
                                  "if %0>=3 & %0<=3 & %0!=0 mov %6,1\nend\n")
  assert_equal [1, 1, 0, 0, 1, 1], (1..6).map { |i| interp.num(i) }
end

assert "goto, gosub / return and labels in any case" do
  interp, = nscr_play(NSCR_GAME + "gosub *Sub:mov %1,%0+1\ngoto *done\nmov %1,99\n" \
                                  "*sub\nmov %0,4\nreturn\n*DONE\nend\n")
  assert_equal 5, interp.num(1)
end

assert "for / next, break and a loop that never runs" do
  interp, = nscr_play(NSCR_GAME + "for %0=1 to 5\nadd %1,%0\nnext\n" \
                                  "for %2=10 to 1 step -3:inc %3:next\n" \
                                  "for %4=1 to 9\nif %4=3 break\nnext\n" \
                                  "for %5=5 to 1\nmov %6,99\nfor %7=1 to 2:next\nnext\nend\n")
  assert_equal 15, interp.num(1)
  assert_equal 4, interp.num(3)
  assert_equal 3, interp.num(4)
  assert_equal 0, interp.num(6)
end

assert "jumpf / jumpb, skip and tablegoto" do
  interp, = nscr_play(NSCR_GAME + "jumpf:mov %0,99\n~\ninc %1\nif %1<3 jumpb\n" \
                                  "skip 2\nmov %2,99\nmov %3,1:tablegoto %3,*a,*b\n*a\nmov %4,1\n*b\nend\n")
  assert_equal [0, 3, 0, 1, 0], (0..4).map { |i| interp.num(i) }
end

assert "defsub commands read their arguments with getparam" do
  interp, = nscr_play("*define\ndefsub say2\ngame\n*start\nmov %5,3\nsay2 \"hi\",%5*2:mov %9,1\nend\n" \
                      "*say2\ngetparam $0,%0\nreturn\n")
  assert_equal "hi", interp.str(0)
  assert_equal 6, interp.num(0)
  assert_equal 1, interp.num(9)
end

assert "an unsupported command and a bad statement are reported, not fatal" do
  interp, = nscr_play(NSCR_GAME + "nosuchcommand 1,2:mov %0,1\nmov %1\nrmenu \"save\",save:mov %2,1\nend\n")
  assert_equal 1, interp.unsupported["nosuchcommand"]
  assert_equal 2, interp.errors.size
  assert_equal [1, 0, 1], [interp.num(0), interp.num(1), interp.num(2)]
end

# ---- text -------------------------------------------------------------------

assert "text waits at @ and \\, and a trailing / joins lines" do
  _, texts, ops = nscr_play(NSCR_GAME + "こんにちは@世界\\\nかき/\nくけ\\\nend\n")
  assert_equal %w[こんにちは 世界 かきくけ], texts
  chars = ops.select { |op| op[0] == :char }
  assert_equal [8, 16, "こ", "#ffffff"], chars[0][1, 4]
  assert_equal 8 + 26, chars[1][1]
  # the page is cleared after \, so the next line starts at the top again
  assert_equal [8, 16, "か"], chars[7][1, 3]
  assert_equal [8 + 52, 16, "く"], chars[9][1, 3]
end

assert "text shows variables, colours and wraps at the window's width" do
  _, texts, ops = nscr_play(NSCR_GAME + "setwindow 10,20,3,2,20,20,0,4,20,0,1,#999999,0,0,639,479\n" \
                                        "mov %0,12:mov $0,\"名\"\n#ff0000$0は%0あ\\\nend\n")
  assert_equal ["名は１２あ"], texts
  chars = ops.select { |op| op[0] == :char }
  assert_equal "#ff0000", chars[0][4]
  assert_equal [[10, 20], [30, 20], [50, 20], [10, 44], [30, 44]], chars.map { |op| [op[1], op[2]] }
  assert_equal [:window, 20, false, true, "#999999", [0, 0, 639, 479]], ops.find { |op| op[0] == :window }
end

assert "a full page waits for a click before the text carries on" do
  _, texts, = nscr_play(NSCR_GAME + "setwindow 0,0,2,1,20,20,0,0,20,0,1,#999999,0,0,639,479\nあいうえお\\\nend\n")
  assert_equal %w[あい うえ お], texts
end

assert "clickstr waits after its characters, and _ cancels one" do
  _, texts, = nscr_play("*define\nclickstr \"。」\",0\ngame\n*start\nはい。」いいえ_。おわり\nend\n")
  assert_equal ["はい。」"], texts
end

assert "!w and !d delay, !s sets the speed and !sd puts it back" do
  interp = NScr::Interpreter.new(NScr::Script.new(NSCR_GAME + "あ!w250い!d40!s10う!sd\\\nwait 100:delay 5\nend\n"))
  waits = []
  6.times do
    w = interp.run
    waits << w
    interp.resume
  end
  assert_equal [:delay, 250, false], waits[0]
  assert_equal [:delay, 40, true], waits[1]
  assert_equal [:click, "あいう"], waits[2]
  assert_equal [:delay, 100, false], waits[3]
  assert_equal [:delay, 5, true], waits[4]
  assert_equal [:end], waits[5]
  speeds = interp.ops.select { |op| op[0] == :textspeed }
  assert_equal [[:textspeed, 10], [:textspeed, nil]], speeds
end

# ---- choices ----------------------------------------------------------------

assert "select jumps, selgosub returns and selnum stores the index" do
  src = NSCR_GAME + "select \"左\",*l,\n \"右\",*r\n*l\nmov %0,1:goto *next\n*r\nmov %0,2\n*next\n" \
                    "selgosub \"a\",*sa,\"b\",*sb:mov %2,7\nselnum %3,\"x\",\"y\",\"z\"\nend\n" \
                    "*sa\nmov %1,1:return\n*sb\nmov %1,2:return\n"
  interp, texts, = nscr_play(src, [1, 0, 2])
  assert_equal ["左|右", "a|b", "x|y|z"], texts
  assert_equal [2, 1, 7, 2], (0..3).map { |i| interp.num(i) }
end

assert "choices are laid out on the rows after the text" do
  interp = NScr::Interpreter.new(NScr::Script.new(NSCR_GAME + "あ\nselect \"x\",*a,\"y\",*a\n*a\nend\n"))
  wait = interp.run
  assert_equal [:select, [[8, 16 + 28, "x"], [8, 16 + 56, "y"]]], wait
  assert_raise(NScr::Error) { interp.choose(2) }
end

# ---- screen and sound ops ---------------------------------------------------

assert "bg, ld, cl and print queue ops and wait only for timed effects" do
  interp = NScr::Interpreter.new(NScr::Script.new("*define\neffect 20,10,300\ngame\n*start\n" \
    "bg black,1\nbg \"bg\\a.jpg\",10,500\nld c,\":a;c.bmp\",20\nld l,\"l.bmp\",0\ncl a,1\nprint 10,200,\"m.bmp\"\nend\n"))
  waits = []
  ops = []
  5.times do
    waits << interp.run[0]
    ops.concat(interp.ops)
    interp.ops.clear
    interp.resume
  end
  assert_equal [:effect, :effect, :effect, :end, :end], waits
  assert_equal [[:bg, "#000000"], [:effect, 1, 0, nil], [:bg, "bg\\a.jpg"], [:effect, 10, 500, nil],
                [:ld, "c", ":a;c.bmp"], [:effect, 10, 300, nil], [:ld, "l", "l.bmp"], [:cl, "a"],
                [:effect, 1, 0, nil], [:effect, 10, 200, "m.bmp"]], ops
end

assert "the audio commands queue their ops" do
  _, _, ops = nscr_play(NSCR_GAME + "bgm \"a.ogg\":mp3 \"b.mp3\":wave \"c.wav\":dwaveloop 2,\"d.wav\"\n" \
                                    "dwavestop 2:dwavestop:bgmstop:stop\ncaption \"題\"\nend\n")
  assert_equal [[:bgm, "a.ogg", true, 0], [:bgm, "b.mp3", false, 0], [:se, 200, "c.wav", false], [:se, 2, "d.wav", true],
                [:se_stop, 2], [:se_stop, -1], [:bgm_stop, 0], [:bgm_stop, 0], [:se_stop, 200], [:caption, "題"]], ops
end

assert "loopbgm and bgmdownmode queue their ops, and reset ends every sound" do
  _, _, ops = nscr_play("*define\ngame\n*start\nbgmdownmode 1:loopbgm \"a.wav\",\"b.wav\":loopbgmstop\n" \
                        "if %200==0 mov %200,1:reset\nend\n")
  assert_equal [[:bgmdownmode, true], [:loopbgm, "a.wav", "b.wav"], [:loopbgm_stop],
                [:reset], [:bgm_stop, 0], [:se_stop, -1], [:bgmdownmode, false]], ops[0, 7]
end

assert "bgmfadein and bgmfadeout set the fades of the starts and stops to come" do
  _, _, ops = nscr_play("*define\nbgmfadeout 300\ngame\n*start\n" \
                             "mp3fadein 200:bgm \"a.ogg\":bgmstop:mp3fadeout 0:bgm \"b.ogg\":stop\n" \
                             "bgmfadeout 500:bgmonce \"c.ogg\":playstop:bgm \"d.ogg\"\nend\n")
  assert_equal [[:bgm, "a.ogg", true, 200], [:bgm_stop, 300], [:bgm, "b.ogg", true, 200], [:bgm_stop, 0],
                [:se_stop, 200], [:bgm, "c.ogg", false, 200], [:bgm_stop, 0], [:bgm, "d.ogg", true, 200]], ops
end

# ---- archives ---------------------------------------------------------------

assert "sprites queue their ops and btnwait stores the button pressed" do
  src = NSCR_GAME + "lsp 2,\":c/2,0,3;b.bmp\",10,20\nlsph 3,\"t.bmp\",1,2,128\n" \
                    "spbtn 2,7\nbtnwait %0\nbtnwait %1\nmsp 2,1,1:amsp 2,5,6,9:vsp 3,1:cell 2,1\n" \
                    "csp 2:btndef clear\nbtnwait %2\nend\n"
  interp, texts, ops = nscr_play(src, [7, -1, 0])
  assert_equal ["buttons 7", "buttons 7", "buttons "], texts
  assert_equal [7, -1, 0], [interp.num(0), interp.num(1), interp.num(2)]
  assert_equal [:lsp, 2, ":c/2,0,3;b.bmp", 10, 20, 255, true], ops.find { |op| op[0] == :lsp }
  assert_equal [:lsp, 3, "t.bmp", 1, 2, 128, false], ops.select { |op| op[0] == :lsp }[1]
  assert_equal [[:msp, 2, 1, 1, nil, true], [:msp, 2, 5, 6, 9, false]], ops.select { |op| op[0] == :msp }
  assert_true ops.include?([:vsp, 3, true])
  assert_true ops.include?([:cell, 2, 1])
  assert_true ops.include?([:csp, 2])
end

assert "btndef and btn give btnwait a picture and its areas" do
  script = NScr::Script.new(NSCR_GAME + "btndef \"b.bmp\"\nbtn 2,10,20,30,40,5,6\nbtnwait %0\nbtndef clear\nbtnwait %1\nend\n")
  interp = NScr::Interpreter.new(script)
  assert_equal [:button, [], "b.bmp", [[2, 10, 20, 30, 40, 5, 6]]], interp.run
  interp.press(2)
  assert_equal [:button, [], nil, []], interp.run
  interp.press(0)
  assert_equal [:end], interp.run
  assert_equal [2, 0], [interp.num(0), interp.num(1)]
end

assert "bexec buttons run their commands and answer with the sprite" do
  src = NSCR_GAME + "lsp 1,\"a.bmp\",0,0:lsph 2,\"b.bmp\",0,0:lsp 3,\":c/2;c.bmp\",0,0\n" \
                    "bclear:bdef \"C9\":bsp 1,\"P1C2\",\"C1P2,1\",\"C2\":bsp 3\n" \
                    "bexec $0,%5\nbexec $1\nend\n"
  interp, texts, ops = nscr_play(src, [1, nil])
  assert_equal ["bexec 1,3", "bexec 1,3"], texts
  assert_equal %w[S1 RCLICK], [interp.str(0), interp.str(1)]
  shown = ops.select { |op| op[0] == :vsp }
  # nothing hovered: the default command and each button's normal state
  assert_equal [[:vsp, 9, false], [:vsp, 1, true], [:vsp, 2, false]], shown[0, 3]
  # sprite 1 hovered, then clicked
  assert_equal [[:vsp, 1, false], [:vsp, 2, true], [:vsp, 2, false]], shown[3, 3]
  assert_true ops.include?([:cell, 2, 1])
  assert_true ops.include?([:cell, 3, 0])
end

assert "csel hands its choices to *customsel, and cselgoto takes one" do
  src = "*define\ngame\n*start\ncsel \"左\",*l,\"右\",*r\n*l\nmov %9,1\nend\n*r\nmov %9,2\nend\n" \
        "*customsel\ngetcselnum %1\ngetcselstr $1,1\nbclear\nbsp 94\nbsp 96\nbexec $50,%50\n" \
        "sub %50,94:div %50,2\ncselgoto %50\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:bexec, [94, 96]], interp.run
  assert_equal 2, interp.num(1)
  assert_equal "右", interp.str(1)
  interp.bexec_answer("S96", 96)
  assert_equal [:end], interp.run
  assert_equal 2, interp.num(9)
end

assert "nextcsel tells a textgosub whether a csel follows the text" do
  src = "*define\ntextgosub *t\ngame\n*start\nあ\\\nい\\\n  csel \"x\",*x\n*x\nend\n" \
        "*t\nnextcsel %1\nadd %2,%1\ntexec\nreturn\n*customsel\ncselgoto 0\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:end], interp.run
  assert_equal 1, interp.num(1)
  assert_equal 1, interp.num(2)
end

assert "cselbtn makes a choice a text button for btnwait" do
  src = "*define\ngame\n*start\ncsel \"左\",*l\n*l\nend\n*customsel\nbtndef clear\ncselbtn 0,7,10,20\nbtnwait %1\ncselgoto 0\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  wait = interp.run
  assert_equal :button, wait[0]
  assert_equal [[NScr::Interpreter::OWN_SPRITES, 7]], wait[1]
  interp.press(7)
  assert_equal [:end], interp.run
  assert_equal [:csp, NScr::Interpreter::OWN_SPRITES], interp.ops.find { |op| op[0] == :csp }
end

assert "textgosub takes the click waits, and texec turns the page" do
  src = "*define\ntextgosub *tw\npretextgosub *pre\ngame\n*start\nあ@い\\\nう\\\nend\n" \
        "*pre\ninc %9\nreturn\n" \
        "*tw\nispage %1\nadd $0,\"<\":itoa $2,%1:add $0,$2\ngettext $3\ntextbtnwait %2\ntexec\nreturn\n"
  interp, texts, ops = nscr_play(src)
  assert_equal ["buttons ", "buttons ", "buttons "], texts
  assert_equal "<0<1<1", interp.str(0)
  assert_equal "う", interp.str(3)
  assert_equal 2, interp.num(9)
  assert_equal ["あ", "い", "う"], ops.select { |op| op[0] == :said }.map { |op| op[1] }
  assert_equal 2, ops.count { |op| op[0] == :clear }
end

assert "_name runs the built-in under a defsub, and getparam takes references" do
  src = "*define\ndefsub csp\ndefsub setv\ngame\n*start\ncsp 4\nsetv $7,%3\nend\n" \
        "*csp\ngetparam %0\n_csp %0\nreturn\n*setv\ngetparam s%1,i%2\nmov $%1,\"x\":mov %%2,8\nreturn\n"
  interp, _texts, ops = nscr_play(src)
  assert_true ops.include?([:csp, 4])
  assert_equal [7, 3, "x", 8], [interp.num(1), interp.num(2), interp.str(7), interp.num(3)]
end

assert "conditions join with | as well as &, and text sprites show variables" do
  src = NSCR_GAME + "mov %0,1:mov $1,\"ab\"\nif %0==2 || $1==\"ab\" inc %5\nif %0==1 && %0==2 | %0==1 inc %5\n" \
                    "if %0==2 | %0==3 inc %5\nlsp 1,\":s#FFFFFF$1-%0\",0,0\nend\n"
  interp, _texts, ops = nscr_play(src)
  assert_equal 2, interp.num(5)
  assert_equal ":s#FFFFFFab-1", ops.find { |op| op[0] == :lsp }[2]
end

assert "NScr::Script reads the ;$ header's border and screen" do
  s = NScr::Script.new(";$V2000G1000S800,600L10000\n*define\ngame\n*start\nend\n")
  assert_equal [800, 600, 1000], [s.width, s.height, s.global_border]
end

assert "a `?` or `%` with no variable after it is text" do
  _, texts, _ = nscr_play("*define\ngame\n*start\nmov %0,7\n`Why? 50% of %0?@\nend\n")
  assert_equal ["Why? 50% of ７?"], texts
end

assert "a backquoted line breaks between words, and a quoted backquote is not shown" do
  _, texts, ops = nscr_play("*define\ngame\n*start\nsetwindow 0,0,6,4,20,20,0,0,0,0,0,#000000,0,0,639,479\n" \
                             "`Hello there, reader@\nselect \"`Read.\",*out\n*out\nend\n", [])
  rows = {}
  ops.each { |op| rows[op[2]] = (rows[op[2]] || "") + op[3] if op[0] == :char }
  assert_equal ["Hello there,", "reader"], rows.values
  assert_equal "Read.", texts[1]
end

assert "a UTF-8 script is told from a Japanese one, and CR line ends are read" do
  assert_equal "`caf\u00e9\n", NScr.script_to_utf8("\xEF\xBB\xBF`caf\xC3\xA9\r")
  assert_equal false, NScr.utf8_script?("\x82\xa0\x81\x42")
  assert_equal false, NScr.utf8_script?("plain")
end

assert "select skips blank lines, and lsp and setwindow allow parts left out" do
  _, texts, ops = nscr_play("*define\ngame\n*start\n" \
                            "setwindow 0,0,6,4,20,20,0,0,0,0,0,#000000,0,0,639,479,\n" \
                            "lsp 1,\"a.png\"\nselect\n\n; pick\n\"Go\",*out\n*out\nend\n", [])
  assert_equal "Go", texts[0]
  assert_equal [:lsp, 1, "a.png", 0, 0, 255, true], ops.find { |op| op[0] == :lsp }
end

assert "exbtn makes a sprite a button and shows what exbtn_d names" do
  _, texts, ops = nscr_play("*define\ngame\n*start\nlsph 1,\"a.png\",0,0\nlsp 2,\"b.png\",0,0\n" \
                            "exbtn 1,7,\"P1\"\nexbtn_d \"P1C2\"\nbtnwait %0\nend\n", [7])
  assert_equal ["buttons 7"], texts
  assert_equal [[1, true], [2, false]], ops.select { |op| op[0] == :vsp }.map { |op| [op[1], op[2]] }
end

assert "fileexist is 0 for a missing file, and spstr shows and hides sprites" do
  interp, _, ops = nscr_play("*define\ngame\n*start\nfileexist %0,\"no.png\"\nspstr \"C3\"\nend\n", [])
  assert_equal 0, interp.num(0)
  assert_equal [[3, false]], ops.select { |op| op[0] == :vsp }.map { |op| [op[1], op[2]] }
end

assert "gettag reads the tag before a line under pretextgosub" do
  _, texts, _ = nscr_play("*define\ngame\n*start\npretextgosub *t\n[Mai/3]Hi@\n`Ho@\nend\n" \
                          "*t\ngettag $1,%2\nreturn\n", [])
  assert_equal 2, texts.size
  interp, = nscr_play("*define\ngame\n*start\npretextgosub *t\n[Mai/3]Hi@\nend\n*t\ngettag $1,%2\nreturn\n", [])
  assert_equal "Mai", interp.str(1)
  assert_equal 3, interp.num(2)
  assert_equal false, texts.join.include?("[")
end

assert "allsphide hides the shown sprites until allspresume" do
  _, _, ops = nscr_play("*define\ngame\n*start\nlsp 1,\"a.png\"\nlsph 2,\"b.png\"\nallsphide\nallspresume\nend\n", [])
  assert_equal [[1, false], [1, true]], ops.select { |op| op[0] == :vsp }.map { |op| [op[1], op[2]] }
end

assert "a .utf script is read as Ponscripter's text and pixel windows" do
  script = NScr::Script.new("*define\ngame\n*start\n" \
                            "h_defwindow \"w\",10,20,210,120,20,0,5,#000000,0,0,639,479\nh_usewindow \"w\"\n" \
                            "h_centreline ^ab\n^~c3~ab~d~^\\\nselect ^~i~Go~i~^,*out\n*out\nend\n", ["0.utf"])
  interp = NScr::Interpreter.new(script)
  wait = interp.run
  chars = interp.ops.select { |op| op[0] == :char }
  assert_equal ["a", "b"], chars.map { |op| op[3] }
  assert_equal [100, 20], [chars[0][1], chars[0][2]]
  assert_equal "ab", wait[1]
  interp.resume
  assert_equal "Go", interp.run[1][0][2]
  assert_equal [], interp.errors
end

assert "erasetextwindow tells the screen whether effects hide the window" do
  _, _, ops = nscr_play("*define\ngame\n*start\nerasetextwindow 0\nend\n", [])
  assert_equal [[:erasetextwindow, false]], ops.select { |op| op[0] == :erasetextwindow }
end

def nscr_pons_chars(body)
  script = NScr::Script.new("*define\ngame\n*start\nsetwindow 0,0,10,5,20,20,0,4,0,0,0,#000000,0,0,639,479\n#{body}\nend\n",
                            ["0.utf"])
  interp = NScr::Interpreter.new(script)
  interp.run
  [interp, interp.ops.select { |op| op[0] == :char }]
end

assert "Ponscripter's tags pick font slots, sizes and positions" do
  _, chars = nscr_pons_chars("h_mapfont 1,\"it.ttf\"\n^a~i~b~i b~c~=30~d~%50 x+100~e~=0 x0 y48~f@")
  assert_equal ["a", "b", "c", "d", "e", "f"], chars.map { |op| op[3] }
  assert_equal [["face0.ttf", 20, false, false], ["it.ttf", 20, true, false], ["face2.ttf", 20, false, true],
                ["face2.ttf", 30, false, true], ["face2.ttf", 10, false, true], ["face2.ttf", 20, false, true]],
               chars.map { |op| op[5] }
  assert_equal [0, 10, 20, 30], chars[0, 4].map { |op| op[1] }
  assert_equal 145, chars[4][1]
  assert_equal [0, 48], [chars[5][1], chars[5][2]]
end

assert "Ponscripter wraps by width, braces variables and says it is running" do
  interp, chars = nscr_pons_chars("numalias PONSCRIPTER,7\nmov $1,\"xy\"\n^aaaaaaaaaaaaaaa bbbbbbbbbb \#\#{$1}@")
  assert_equal 1, interp.num(7)
  rows = {}
  chars.each { |op| rows[op[2]] = (rows[op[2]] || "") + op[3] }
  assert_equal ["aaaaaaaaaaaaaaa ", "bbbbbbbbbb #xy"], rows.values
end

assert "a pscript.dat or 0.utf game is found, ahead of the older names" do
  dir = "/tmp/nscr_pons_test"
  Dir.mkdir(dir) unless File.directory?(dir)
  dat = "#{dir}/pscript.dat"
  File.open(dat, "wb") { |f| f.write("x") }
  assert_equal [dat], NScr::Script.source_paths(dir)
  utf = "#{dir}/0.utf"
  File.open(utf, "wb") { |f| f.write("x") }
  assert_equal [utf], NScr::Script.source_paths(dir)
  File.delete(utf)
  File.delete(dat)
end

assert "trap2 catches clicks only while skipping" do
  interp = NScr::Interpreter.new(NScr::Script.new(NSCR_GAME + "language english\nlr_trap2 *out\ndelay 100\n*out\nend\n"))
  assert_equal :delay, interp.run[0]
  assert_equal false, interp.trap?
  assert_true interp.trap?(true)
  interp.spring_trap(true)
  assert_equal false, interp.trap?(true)
end

assert "a script error names its line" do
  interp = NScr::Interpreter.new(NScr::Script.new("*define\ngame\n*start\n`Item ?0[1]@\nend\n"))
  message = ""
  begin
    interp.run
  rescue NScr::Error => e
    message = e.message
  end
  assert_equal "line 4: ?0: not dimensioned", message
end

assert "trap jumps away from a delay until trap off" do
  script = NScr::Script.new(NSCR_GAME + "trap *out\ndelay 100\nmov %0,1\n*out\ntrap off\ndelay 5\nmov %1,1\nend\n")
  interp = NScr::Interpreter.new(script)
  assert_equal :delay, interp.run[0]
  assert_true interp.trap?
  interp.spring_trap
  assert_equal :delay, interp.run[0]
  assert_equal false, interp.trap?
  interp.resume
  assert_equal :end, interp.run[0]
  assert_equal [0, 1], [interp.num(0), interp.num(1)]
end

# Save files kept in memory.
class NscrTestStore
  attr_reader :files

  def initialize
    @files = {}
  end

  def read(name)
    @files[name]
  end

  def write(name, data)
    @files[name] = data
  end
end

assert "NScr::Save round-trips nested values" do
  value = { a: [1, -2, nil, true, false], "か" => { 3 => "x:y;z", k: :sym }, e: [] }
  assert_equal value, NScr::Save.load(NScr::Save.dump(value))
  assert_raise(NScr::Error) { NScr::Save.load("junk") }
  assert_raise(NScr::Error) { NScr::Save.load(NScr::Save.dump("abc")[0, 14]) }
end

assert "a save made in a click wait comes back with its screen, page and variables" do
  src = NSCR_GAME + "mov %0,1:bg \"a.bmp\",1:ld l,\"l.bmp\",1:lsp 4,\"s.bmp\",2,3\nbgmfadein 9:bgmfadeout 9:bgm \"m.ogg\"\n" \
                    "gosub *sub\nend\n*sub\nあい@う\\\nmov %0,2:bg black,1:csp 4:stop\nえ\\\nreturn\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.store = NscrTestStore.new
  assert_equal [:click, "あい"], interp.run
  interp.save_slot(3)
  title = interp.slot_title(3)
  assert_true title.end_with?("　あい")
  assert_true title.include?("/") && title.include?(":")
  assert_equal nil, interp.slot_title(1)
  interp.resume
  interp.run
  interp.resume
  assert_equal [:click, "え"], interp.run
  assert_equal 2, interp.num(0)
  interp.ops.clear
  interp.load_slot(3)
  assert_equal [:click, "あい"], interp.run
  assert_equal 1, interp.num(0)
  ops = interp.ops
  assert_equal :reset, ops[0][0]
  assert_true ops.include?([:bg, "a.bmp"])
  assert_true ops.include?([:ld, "l", "l.bmp"])
  assert_true ops.include?([:lsp, 4, "s.bmp", 2, 3, 255, true])
  # a load fades neither the old music nor the new
  assert_true ops.include?([:bgm_stop, 0])
  assert_true ops.include?([:bgm, "m.ogg", true, 0])
  assert_equal %w[あ い], ops.select { |op| op[0] == :char }.map { |op| op[3] }
  interp.resume
  assert_equal [:click, "う"], interp.run
  interp.resume
  assert_equal [:click, "え"], interp.run
  interp.resume
  assert_equal [:end], interp.run
  assert_raise(NScr::Error) { interp.load_slot(1) }
end

assert "loadgosub runs after a load, before the saved wait comes back" do
  src = "*define\nloadgosub *after\ndefaultspeed 40,15,5\ngame\n*start\nあ@\nend\n*after\ninc %300\nlsp 1,\"c.bmp\",0,0\nreturn\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.store = NscrTestStore.new
  assert_equal [:click, "あ"], interp.run
  assert_true interp.ops.include?([:defaultspeed, 15])
  interp.save_slot(1)
  interp.ops.clear
  interp.load_slot(1)
  assert_equal [:click, "あ"], interp.run
  assert_equal 1, interp.num(300)
  assert_equal :lsp, interp.ops.last[0]
  interp.resume
  assert_equal [:end], interp.run
end

assert "savegame / loadgame run from the script, and globals outlive both" do
  store = NscrTestStore.new
  src = NSCR_GAME + "savefileexist %1,1\nmov %0,5:savegame 1:savefileexist %2,1\n" \
                    "inc %0:inc %200\nif %200<3 loadgame 1\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.store = store
  assert_equal [:end], interp.run
  assert_equal [6, 0, 1, 3], [interp.num(0), interp.num(1), interp.num(2), interp.num(200)]
  again = NScr::Interpreter.new(NScr::Script.new(src))
  again.store = store
  assert_equal 3, again.num(200)
  assert_equal 0, again.num(0)
end

assert "rmenu, savename and systemcall set the menu up and ask for its screens" do
  src = NSCR_GAME + "rmenu \"セーブ\",save,\"もどる\",reset\nsavename \"S\",\"L\",\"slot\"\nsavenumber 5\n" \
                    "rmode 0\nsystemcall load\nsystemcall end\nmov %0,1\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:system, "load"], interp.run
  assert_equal [["セーブ", "save"], ["もどる", "reset"]], interp.rmenu
  assert_equal %w[S L slot], interp.save_names
  assert_equal 5, interp.save_slots
  assert_equal false, interp.menu?
  interp.resume
  assert_equal [:end], interp.run
  assert_equal 0, interp.num(0)
end

assert "NScr::Archive reads an ns2's quoted names and sequential files" do
  path = "nscr_test_00.ns2"
  index = "\"a.txt\"" + [2].pack("V") + "\"dir\\b.txt\"" + [3].pack("V") + "e"
  File.open(path, "wb") { |f| f.write([4 + index.bytesize].pack("V") + index + "hiyou") }
  begin
    a = NScr::Archive.new(path)
    assert_equal 2, a.entries.size
    assert_equal "hi", a.read("A.TXT")
    assert_equal "you", a.read("dir/b.txt")
  ensure
    File.delete(path)
  end
end

assert "NScr::Archive finds an ns2 behind the one or two bytes ns2 / ns3 put first" do
  path = "nscr_test_01.ns2"
  index = "\"a.txt\"" + [2].pack("V") + "e"
  File.open(path, "wb") { |f| f.write("\0\0" + [4 + index.bytesize].pack("V") + index + "hi") }
  begin
    assert_equal "hi", NScr::Archive.new(path).read("a.txt")
  ensure
    File.delete(path)
  end
end

assert "NScr::Bzip2 decodes what an NBZ packs" do
  packed = [66, 90, 104, 57, 49, 65, 89, 38, 83, 89, 24, 178, 100, 90, 0, 0, 34, 127, 128, 127, 255, 255, 255, 255, 255, 255, 255, 129, 32, 16, 0, 48, 0, 0, 16, 32, 0, 84, 66, 154, 70, 140, 134, 9, 166, 128, 98, 96, 141, 52, 209, 163, 67, 65, 129, 160, 48, 76, 77, 48, 19, 38, 0, 19, 19, 19, 0, 76, 76, 154, 100, 209, 147, 8, 16, 124, 63, 138, 40, 220, 71, 228, 65, 37, 22, 97, 167, 115, 61, 14, 136, 164, 154, 138, 172, 187, 12, 180, 219, 157, 93, 121, 254, 208, 67, 23, 120, 228, 150, 105, 232, 167, 191, 137, 60, 250, 247, 47, 207, 191, 191, 205, 61, 20, 148, 182, 88, 75, 132, 68, 2, 224, 0, 16, 40, 146, 241, 119, 36, 83, 133, 9, 1, 139, 38, 69, 160].pack("C*")
  got = NScr::Bzip2.decode(packed, 0, 156)
  assert_equal "RIFFababababababababababababababababababababababababababababababababababababababababzzzzzzzz".bytes + (0...64).to_a, got.bytes
  assert_raise(NScr::Error) { NScr::Bzip2.decode(packed, 0, 10) }
end

assert "nscript.___ and its archives are read through the EXE's first 256 different bytes" do
  run = (0...256).map { |i| (i * 7 + 3) % 256 }
  exe = ([1, 2, 1, 9, 9] + run + [0, 0]).pack("C*")
  table = NScr::Script.key_table(exe)
  # the window may open before the run, on bytes it does not repeat
  assert_equal (0...256).to_a, table.sort
  assert_equal nil, NScr::Script.key_table("\0" * 300)
  back = Array.new(256, 0)
  table.each_with_index { |v, i| back[v] = i }
  packed = "*define".bytes.map { |b| back[b ^ 0x84] }.pack("C*")
  assert_equal "*define".bytes, NScr::Script.decode_dat(NScr.map_bytes(packed, table)).bytes

  path = "nscr_test_key.___"
  arc = [1].pack("n") + [6 + 8 + 13 - 2].pack("N") + "a.txt\0" + [0].pack("C") + [0, 2, 2].pack("N*") + "hi"
  File.open(path, "wb") { |f| f.write(NScr.map_bytes(arc, back)) }
  begin
    assert_equal "hi", NScr::Archive.new(path, table).read("a.txt")
  ensure
    File.delete(path)
  end
end

assert "a button wait has a time limit, keys to ask for and a timer" do
  src = NSCR_GAME + "usewheel\nbtndef clear\nbtntime 500\ngetenter\nbtnwait %1\ngetbtntimer %2\n" \
                    "checkkey %3,\"RETURN\"\ncheckkey %4,\"SPACE\"\ntextbtnwait %5\ncheckkey %6,\"RETURN\"\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.clock_ms = 100
  assert_equal :button, interp.run[0]
  assert_equal 500, interp.button_ms
  assert_true interp.button_keys["getenter"]
  assert_true interp.wheel
  assert_equal false, interp.text_buttons
  interp.clock_ms = 350
  interp.press(-19, "RETURN")
  assert_equal :button, interp.run[0]
  assert_equal [-19, 250, 1, 0], [interp.num(1), interp.num(2), interp.num(3), interp.num(4)]
  assert_equal nil, interp.button_ms
  interp.press(0, "RETURN")
  interp.release_key
  assert_equal [:end], interp.run
  assert_equal 0, interp.num(6)
  assert_true interp.button_keys.empty?
  assert_true interp.text_buttons
end

assert "yesnobox asks, and quake shakes for its time" do
  src = NSCR_GAME + "yesnobox %1,\"text\",\"title\"\nokcancelbox %2,\"a\",\"b\"\nquakex 3,200\nquake 0,0\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:dialog, "text", "title", false], interp.run
  interp.answer_dialog(true)
  assert_equal [:dialog, "a", "b", true], interp.run
  interp.answer_dialog(false)
  assert_equal [:delay, 200, true], interp.run
  assert_equal [:quake, "quakex", 3, 200], interp.ops.last
  assert_equal [1, 0], [interp.num(1), interp.num(2)]
  interp.resume
  assert_equal [:end], interp.run
end

assert "the log commands read the pages before this one" do
  src = NSCR_GAME + "あ\nい\\\nう@\ncheckpage %1,1\ncheckpage %2,2\ngetlog $1,1\ngetlogtext $2,1\ngetlog $3,0\ngetlog $4,5\nend\n"
  interp, = nscr_play(src)
  assert_equal [1, 0], [interp.num(1), interp.num(2)]
  assert_equal ["あ\nい", "あい", "う", ""], [1, 2, 3, 4].map { |i| interp.str(i) }
end

assert "savegame2 keeps a note, and savetime tells when" do
  src = NSCR_GAME + "mov %2,9\nsavetime 1,%1,%2,%3,%4\nmov %5,%2\nsavegame2 1,\"note\"\nsavetime 1,%1,%2,%3,%4\n" \
                    "getsavestr $1,1\ngetsavestr $2,2\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.store = NscrTestStore.new
  assert_equal [:end], interp.run
  assert_equal 9, interp.num(5)
  assert_true interp.num(1) >= 1 && interp.num(1) <= 12
  assert_true interp.num(2) >= 1 && interp.num(2) <= 31
  assert_equal ["note", ""], [interp.str(1), interp.str(2)]
end

assert "exec_dll answers from dll.txt, and lrclick for a right click" do
  text = "[other.dll]\r\nret = 5\r\n[Input.dll]\r\n  str = \"abc\" x\r\n ret=7\r\n[input.dll]\r\nret=9\r\n"
  table = NScr::DllResults.parse(text)
  assert_equal [7, "abc"], table["input.dll"]
  assert_equal [5, ""], table["other.dll"]
  assert_equal "input.dll", NScr::DllResults.name_of("dll\\Input.dll/a\\b/c")

  src = NSCR_GAME + "lrclick\ngetret %1\nlrclick\ngetret %2\nexec_dll \"x.dll/1\"\ngetret %3\ngetret $3\nexec_dll \"x.dll/2\"\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:click, "", true], interp.run
  interp.resume
  interp.run
  interp.ret_int = 0
  interp.resume
  assert_equal [:end], interp.run
  assert_equal [1, 0, 0], [interp.num(1), interp.num(2), interp.num(3)]
  assert_equal "", interp.str(3)
  # said once for a DLL
  assert_equal 1, interp.errors.size
end

# Answers each request with the next reply given, and keeps the requests.
class NscrTestHost
  attr_reader :lines

  def initialize(replies)
    @replies = replies
    @lines = []
  end

  def request(line)
    @lines << line
    @replies.shift
  end
end

assert "a plugin host answers exec_dll, unless dll.txt does" do
  src = NSCR_GAME + "exec_dll \"dll\\Some.dll/a b\"\ngetret %1\ngetret $1\nexec_dll \"other.dll\"\ngetret %2\nend\n"
  host = NscrTestHost.new(["B 3 feffffff\nB 4 #{"8abf"}00414141\nR 1\n", "U\n"])
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.plugins = NScr::Plugins.new(host)
  assert_equal [:end], interp.run
  assert_equal [-2, 0], [interp.num(1), interp.num(2)]
  # up to the NUL, from Shift_JIS
  assert_equal "漢", interp.str(1)
  assert_true host.lines[0].start_with?("X dll\\Some.dll NScrPlugInMain l i0 i0 p612062 p00000000 p0000")
  assert_equal 1, interp.errors.size
end

assert "a plugin layer is set up, drawn, timed and sent messages" do
  src = "*define\nsetlayer 2,50,\"snow.dll/x\"\nsetlayer 3,50,\"none.dll/x\"\ngame\n*start\nlsp 9,\"*2\",0,0\n" \
        "layermessage 2,\"go\"\ngetret %1\nend\n"
  host = NscrTestHost.new(["R i77\n", "R 0\n", "R i78\n", "U\n", "B 1 05000000\nR 1\n",
                           "R s0102\n", "R 1\n", "R 0\n", "E fault\n"])
  plugins = NScr::Plugins.new(host)
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.plugins = plugins
  assert_equal [:end], interp.run
  assert_equal ["P 0 78", "X snow.dll Initialize l i77"], host.lines[0, 2]
  assert_equal [true, false], [plugins.layer?(2), plugins.layer?(3)]
  assert_equal 5, interp.num(1)
  assert_true interp.ops.include?([:layer_changed, 2])
  assert_equal [1, 2], plugins.draw(2, 4, 3, "\x01\x02").bytes
  assert_equal "D 2 snow.dll 4 3 0102", host.lines.last
  assert_equal false, plugins.tick(2, 49)
  assert_equal true, plugins.tick(2, 50)
  assert_equal false, plugins.tick(2, 60)
  assert_equal false, plugins.tick(2, 100)
  # a layer that faults is not asked again
  assert_equal nil, plugins.draw(2, 4, 3, nil)
  assert_equal false, plugins.layer?(2)
end

assert "plugins for types the engine reads are passed over" do
  src = "*define\nspi \"ifpng.spi|PNG\"\nsoundpressplgin \"nbzplgin.dll|WAV\"\nspi \"x.spi|XYZW\"\ngame\n*start\nend\n"
  interp, = nscr_play(src)
  assert_equal 1, interp.errors.size
  assert_true interp.errors[0].include?("XYZW")
  assert_equal 0, interp.unsupported.size
end

assert "lsp2 sprites are scaled, turned, moved and saved" do
  interp, _texts, ops = nscr_play(<<~'NS')
    *define
    game
    *start
    lsp2 1,":c;a.bmp",10,20,100,50,30
    lsp2add 2,"b.bmp",1,2,100,100,0,128
    lsp2sub 3,"c.bmp",1,2,100,100,0
    lsph2 4,"d.bmp",1,2,100,100,0
    msp2 1,5,-5,10,0,15,-55
    amsp2 2,7,8,-100,100,90
    vsp2 4,1
    csp2 3
    msp2 9,1,1,1,1,1
    end
  NS
  assert_equal [:lsp2, 1, ":c;a.bmp", 10, 20, 100, 50, 30, 255, 0, true], ops.find { |op| op[0] == :lsp2 }
  assert_equal [1, 2, 0], ops.select { |op| op[0] == :lsp2 }.map { |op| op[9] }[1, 3]
  assert_equal [[:msp2, 1, 15, 15, 110, 50, 45, 200], [:msp2, 2, 7, 8, -100, 100, 90, 128]],
               ops.select { |op| op[0] == :msp2 }
  assert_true ops.include?([:csp2, 3])
  assert_equal [], interp.errors
  interp.store = NscrTestStore.new
  interp.save_slot(1)
  interp.ops.clear
  interp.load_slot(1)
  assert_equal [[1, 15], [2, 7], [4, 1]], interp.ops.select { |op| op[0] == :lsp2 }.map { |op| [op[1], op[3]] }
  assert_true interp.ops.include?([:lsp2, 4, "d.bmp", 1, 2, 100, 100, 0, 255, 0, true])
end

assert "labelexist, mousemode and the mosaics" do
  interp, _texts, ops = nscr_play(<<~'NS')
    *define
    game
    *start
    labelexist %1,*START
    labelexist %2,*append
    mousemode 0
    mosaicout 32,4,200
    mosaicin 32,4,0
    mosaicin 0,4,10
    end
  NS
  assert_equal [1, 0], [interp.num(1), interp.num(2)]
  assert_true ops.include?([:pointer, false])
  assert_equal [[:mosaic, false, 32, 4, 200], [:mosaic, true, 32, 4, 0]], ops.select { |op| op[0] == :mosaic }
  assert_equal 1, interp.errors.size
end

assert "btime, btrans and bcursor last until bclear" do
  interp = NScr::Interpreter.new(NScr::Script.new(<<~'NS'))
    *define
    game
    *start
    bclear
    bcursor
    btrans
    btime 500
    bsp 1
    bexec $1
    bexec $1
    bclear
    bexec $1
    end
  NS
  seen = []
  3.times do
    assert_equal :bexec, interp.run[0]
    assert_true !interp.text_waiting?
    seen << [interp.button_ms, interp.bcursor, interp.btrans]
    interp.bexec_answer("TIMEOUT")
  end
  assert_equal [[500, true, true], [500, true, true], [nil, false, false]], seen
end

assert "monocro, nega and blt queue their ops, and auto mode shows in isskip" do
  src = NSCR_GAME + "monocro #ff8000\nnega 2\nmonocro off\nbtndef \"b.bmp\"\nblt 1,2,3,4,5,6,7,8\nautomode_time -50\n" \
                    "あい@\nisskip %1\nskipoff\nisskip %2\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.auto = true
  assert_equal [:click, "あい"], interp.run
  assert_equal [-50, 2], [interp.auto_ms, interp.said_chars]
  ops = interp.ops
  assert_true ops.include?([:monocro, "#ff8000"]) && ops.include?([:nega, 2]) && ops.include?([:monocro, nil])
  assert_true ops.include?([:blt, "b.bmp", [1, 2, 3, 4, 5, 6, 7, 8]])
  interp.resume
  assert_equal [:end], interp.run
  assert_equal [2, 0], [interp.num(1), interp.num(2)]
end

assert "strsp, logsp, bar and prnum are sprites of their own" do
  src = NSCR_GAME + "strsp 5,\"ab\",10,20,4,2,16,18,1,2,1,0,#ff0000,#00ff00\nbar 1,50,0,0,200,10,100,#0000ff\n" \
                    "prnum 2,-7,3,4,16,16,#ffffff\nbar 1,0,0,0,200,10,100,#0000ff\nprnumclear\nitoa2 $1,-12\nend\n"
  interp, _texts, ops = nscr_play(src)
  specs = ops.select { |op| op[0] == :lsp }.map { |op| op[2] }
  assert_equal ":t/4,2,16,18,1,2,1;#ff0000#00ff00ab", specs[0]
  assert_equal ":b/100,10;#0000ff", specs[1]
  assert_equal ":t/3,1,16,16,0,0,0;#ffffff　－７", specs[2]
  assert_equal 2, ops.select { |op| op[0] == :csp }.size
  assert_equal "－１２", interp.str(1)
  assert_equal 0, interp.unsupported.size
end

assert "NScr::Archive.decode_lzss copies literals and window matches" do
  # literal 'a', literal 'b', then a match of 4 bytes from window offset 239
  bits = "1" + "01100001" + "1" + "01100010" + "0" + "11101111" + "0010"
  assert_equal "ababab", NScr::Archive.decode_lzss(nscr_bits(bits), 6)
end

assert "NScr::Archive.decode_spb rebuilds a bottom-up BMP in serpentine order" do
  # 2x2, each plane: first value raw, then one group of four raw bytes (n=6)
  bits = ""
  [[1, 2, 3, 4], [10, 20, 30, 40], [100, 110, 120, 130]].each do |plane|
    bits += nscr_byte(plane[0]) + "110" + (plane[1, 3] + [0]).map { |v| nscr_byte(v) }.join
  end
  data = "\x00\x02\x00\x02" + nscr_bits(bits)
  bmp = NScr::Archive.decode_spb(data)
  assert_equal 54 + 16, bmp.bytesize
  assert_equal "BM", bmp[0, 2]
  # rows are padded to 8 bytes; the image's top row is the file's last
  top = bmp.bytes[62, 6]
  bottom = bmp.bytes[54, 6]
  assert_equal [1, 10, 100, 2, 20, 110], top
  assert_equal [4, 40, 130, 3, 30, 120], bottom
end

assert "NScr.cell_width counts half-width katakana as one cell" do
  assert_equal [1, 2, 1], [NScr.cell_width("a"), NScr.cell_width("あ"), NScr.cell_width("ｱ")]
end

assert "textfield and input wait for typed text" do
  src = NSCR_GAME + "mov $10,\"1\"\ntextfield $10,340,500,460,522,11,22,0\nif $10==\"137\" mov %1,1\n" \
                    "input $2,\"name\",\"abc\",10,0\ninput $3,\"t\",5,1\ntextfield %1,1,2,3,4,5,6,0\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  assert_equal [:textfield, "1", nil, [340, 500, 460, 522], [11, 22], 0], interp.run
  interp.answer_text("137")
  assert_equal [:textfield, "abc", "name", nil, nil, 10], interp.run
  interp.answer_text("x")
  assert_equal [:textfield, "", "t", nil, nil, 5], interp.run
  interp.answer_text("")
  assert_equal [:end], interp.run
  assert_equal [1, "137", "x", ""], [interp.num(1), interp.str(10), interp.str(2), interp.str(3)]
end

# Stands in for the Lua engine: its functions are procs, which call NS..
# functions with #ns.
class NScrFakeLua
  def initialize(functions)
    @functions = functions
    @block = nil
  end

  def _lua_open(_names, &block)
    @block = block
  end

  def _lua_run(_source, _name)
    nil
  end

  def _lua_call(name, args)
    function = @functions[name]
    return nil if function.nil?
    begin
      [true, function.call(self, args)]
    rescue RuntimeError => e
      [false, e.message]
    end
  end

  def ns(name, *args)
    out = @block.call(name, args)
    raise out if out.is_a?(String)
    out[0]
  end
end

class NScrLuaHost
  attr_reader :drawn

  def initialize(files)
    @files = files
    @drawn = []
  end

  # Texture 1 is a picture, texture 2 is empty.
  def direct(op)
    @drawn << op
    return op[1] == 1 ? [8, 4] : nil if op[0] == :size
    return op[1] == 1 ? "nsd:1" : nil if op[0] == :spec
    nil
  end

  def read_file(name)
    @files[name]
  end

  def file_info(_name)
    nil
  end

  def key_down?(name)
    name == "SPACE"
  end

  def playing?(channel)
    channel == 4
  end

  def take_clicks
    [true, false, 0, false, false]
  end

  def sprite_size(no, _second)
    no == 1 ? [10, 20, 2] : nil
  end
end

assert "each sound channel has its own file and volume" do
  _, _, ops = nscr_play(NSCR_GAME + "dwaveload 3,\"a.ogg\":dwaveplay 3:dwaveplayloop 3:chvol 3,40\n" \
                                    "voicevol 50:sevol 60:wavestop\nend\n")
  assert_equal [[:se, 3, "a.ogg", false], [:se, 3, "a.ogg", true], [:channel_volume, 3, 40], [:volume, :voice, 50],
                [:volume, :se, 60], [:se_stop, 200]], ops
  interp, = nscr_play(NSCR_GAME + "dwaveplay 3:dwave 200,\"a.ogg\"\nend\n")
  assert_equal 2, interp.errors.size
end

def nscr_lua(src, functions)
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.start_lua(NScrFakeLua.new(functions), NScrLuaHost.new({ "system.lua" => "" }))
  interp
end

assert "a load brings back a waveloop, not a dwaveloop" do
  src = NSCR_GAME + "waveloop \"a.wav\":dwaveloop 1,\"b.wav\":savegame 1:inc %200\nif %200<2 loadgame 1\nend\n"
  interp = NScr::Interpreter.new(NScr::Script.new(src))
  interp.store = NscrTestStore.new
  assert_equal [:end], interp.run
  assert_equal [[:se, 200, "a.wav", true], [:se, 1, "b.wav", true], [:se, 200, "a.wav", true]],
               interp.ops.select { |op| op[0] == :se }
end

assert "NSOgg.. functions work on the sound channels" do
  got = nil
  functions = { "NSCOM_go" => lambda { |lua, _args|
    lua.ns("NSOggLoad", 4, "a.ogg")
    lua.ns("NSOggPlay", 4, true)
    lua.ns("NSOggVolume", 4, -600)
    lua.ns("NSOggFade", 4, -10_000, 0, 500, true)
    got = lua.ns("NSOggIsPlaying", 4)
    lua.ns("NSOggClose", 4)
    lua.ns("NSOggPlay2", 4, 1.5)
    nil
  } }
  interp = nscr_lua("*define\nluasub go\ngame\n*start\ngo\nend\n", functions)
  assert_equal [:end], interp.run
  assert_equal [[:se, 4, "a.ogg", true, true], [:channel_volume, 4, 50], [:channel_fade, 4, -10_000, 0, 500, true],
                [:se_stop, 4], [:se, 4, "a.ogg", true, true, 1500]], interp.ops
  assert_true got
  assert_equal [100, 100, 10, 0], [5, 0, -2000, -10_000].map { |level| NScr::Interpreter.percent(level) }
end

if defined?(NScripter)
  assert "chvol holds until the next sound or sevol, and a fade ends at its own volume" do
    sounds = NScripter::Sounds.new
    sounds.se_volume = 60
    sounds.voice_volume = 50
    sounds.set_volume(3, 40)
    assert_equal [50, 60, 40], [0, 1, 3].map { |channel| sounds.volume(channel) }
    sounds.fade(1, 0, -2000, 2, false)
    3.times { sounds.update }
    assert_equal 10, sounds.volume(1)
    sounds.se_volume = 70
    assert_equal [50, 70, 70], [0, 1, 3].map { |channel| sounds.volume(channel) }
    sounds.set_volume(3, 40)
    sounds.play(3, "", false, true)
    assert_equal 40, sounds.volume(3)
    sounds.play(3, "", false, false)
    assert_equal 70, sounds.volume(3)
  end
end

assert "luasub commands read their arguments and set variables" do
  src = "*define\nluasub addup\ngame\n*start\nmov %1,5:addup %2,%1+1,\"ab\",*lab:inc %3\nend\n*lab\n"
  seen = []
  functions = { "NSCOM_addup" => lambda { |lua, _args|
    ref = lua.ns("NSPopIntRef")
    lua.ns("NSPopComma")
    sum = lua.ns("NSPopInt")
    seen << lua.ns("NSCheckComma")
    lua.ns("NSPopComma")
    seen << lua.ns("NSPopStr")
    lua.ns("NSPopComma")
    seen << lua.ns("NSPopLabel") << lua.ns("NSCheckComma")
    lua.ns("NSSetIntValue", ref, sum * 2)
  } }
  interp = nscr_lua(src, functions)
  assert_equal [:end], interp.run
  assert_equal [12, 1], [interp.num(2), interp.num(3)]
  assert_equal [true, "ab", "*lab", false], seen
end

assert "a Lua function waits inside NSExec, NSSleep and NSDoEvents" do
  src = "*define\nluasub go\ngame\n*start\ngo:mov %9,1\nend\n"
  functions = { "NSCOM_go" => lambda { |lua, _args|
    lua.ns("NSExec", "mov %1,1:wait 30:mov %1,2")
    lua.ns("NSSleep", 40)
    lua.ns("NSDoEvents")
    lua.ns("NSDoEvents")
    lua.ns("NSExec", "if %1==3 mov %2,1")
    lua.ns("NSExec", "if %1==2 mov %3,1")
    lua.ns("NSSetIntValue", 4, lua.ns("NSYesNoBox", "q", "t") ? 7 : 8)
  } }
  interp = nscr_lua(src, functions)
  assert_equal [:delay, 30], interp.run[0, 2]
  assert_equal 1, interp.num(1)
  interp.resume
  assert_equal [:delay, 40], interp.run[0, 2]
  assert_equal 2, interp.num(1)
  interp.resume
  assert_equal [:yield], interp.run
  assert_equal [:dialog, "q", "t", false], interp.run
  interp.answer_dialog(true)
  assert_equal [:end], interp.run
  assert_equal [0, 1, 7, 1], [interp.num(2), interp.num(3), interp.num(4), interp.num(9)]
end

assert "NSGoto, NSGosub and a gosub in NSExec move the script" do
  src = "*define\nluasub far\nluasub near\nluasub exec\ndefsub three\ngame\n*start\nnear 1:inc %1\n" \
        "exec 1:inc %1\nfar:inc %8\nend\n*sub\nadd %2,10\nreturn\n*three\ngetparam %4\nreturn\n" \
        "*over\nmov %3,1\nend\n"
  functions = {
    "NSCOM_far" => lambda { |lua, _args| lua.ns("NSGoto", "*over") },
    "NSCOM_near" => lambda { |lua, _args| lua.ns("NSGosub", "*sub") },
    "NSCOM_exec" => lambda { |lua, _args|
      lua.ns("NSPopInt")
      lua.ns("NSExec", "three 6")
    }
  }
  interp = nscr_lua(src, functions)
  assert_equal [:end], interp.run
  assert_equal [2, 10, 1, 6, 0], [1, 2, 3, 4, 8].map { |no| interp.num(no) }
end

assert "luacall text and tag take the text lines over" do
  src = "*define\nluacall tag\nluacall text\ngame\n*start\nmov %1,7\n[name]あ%1\n`plain@\nmov %2,1\nend\n"
  seen = []
  functions = { "NSCALL_tag" => lambda { |_lua, args| seen << args[0] },
                "NSCALL_text" => lambda { |_lua, args| seen << args[0] } }
  interp = nscr_lua(src, functions)
  assert_equal [:end], interp.run
  assert_equal ["name", "あ７", "", "plain@"], seen.map { |t| LCF.cp932_to_utf8(t) }
  assert_equal 1, interp.num(2)
end

assert "a Lua error is reported and the script goes on" do
  functions = { "NSCOM_bad" => lambda { |lua, _args| lua.ns("NSPopInt") } }
  interp = nscr_lua("*define\nluasub bad\nluasub none\ngame\n*start\nbad \"x\":mov %1,1\nnone\nmov %2,1\nend\n",
                    functions)
  assert_equal [:end], interp.run
  assert_equal [1, 1], [interp.num(1), interp.num(2)]
  assert_equal 2, interp.errors.size
end

assert "a reset ends the Lua function that waits" do
  ended = []
  functions = { "NSCOM_go" => lambda { |lua, _args|
    begin
      lua.ns("NSSleep", 10)
      ended << :slept
    ensure
      ended << :gone
    end
  }, "NSCALL_reset" => lambda { |_lua, _args| ended << :reset } }
  interp = nscr_lua("*define\nluasub go\nluacall reset\ngame\n*start\nif %1==0 mov %1,1:go\nend\n", functions)
  assert_equal :delay, interp.run[0]
  interp.reset!
  assert_equal %i[reset gone reset], ended
  assert_equal :delay, interp.run[0]
end

assert "a save during a Lua wait runs its command again" do
  functions = { "NSCOM_go" => lambda { |lua, _args| lua.ns("NSSleep", lua.ns("NSPopInt")) } }
  interp = nscr_lua("*define\nluasub go\ngame\n*start\nmov %1,3:go 25:inc %1\nend\n", functions)
  interp.store = NscrTestStore.new
  assert_equal [:delay, 25], interp.run[0, 2]
  interp.save_slot(1)
  interp.resume
  assert_equal [:end], interp.run
  interp.load_slot(1)
  assert_equal [:delay, 25], interp.run[0, 2]
  interp.resume
  assert_equal [:end], interp.run
  assert_equal 4, interp.num(1)
end

assert "NScr::Interpreter.lua_source keeps a backslash that ends a character" do
  # 0x95 0x5c is one character; the doubled one was escaped by its author
  assert_equal "a=\"\x95\x5c\x5c\"\\n".b, NScr::Interpreter.lua_source("a=\"\x95\x5c\"\\n".b)
  assert_equal "\"\x95\x5c\x5c\"".b, NScr::Interpreter.lua_source("\"\x95\x5c\x5c\"".b)
end

def nscr_frame(interp)
  interp.clock_ms += 16
  interp.run
end

assert "NSSpline goes through its points" do
  spline = NScr::Interpreter.spline([0, 10, 30], [0, 100, 50])
  assert_equal [0, 100, 50], [0.0, 10.0, 30.0].map { |x| NScr::Interpreter.spline_at(spline, x).round }
end

assert "NSD functions draw through the host, a frame for each NSDPresent" do
  sizes = []
  functions = { "NSCOM_go" => lambda { |lua, _args|
    sizes << lua.ns("NSDGetSize", 1) << lua.ns("NSDGetSize", 2)
    lua.ns("NSDSpAdd", 1, 2.9, 3, 4, 5, 6, 7, 128)
    lua.ns("NSDSp2", 1, 10, 20, 0, 0, 8, 4, 1.5, 2, 30.5, 255)
    3.times { lua.ns("NSDPresent") }
    call = lua.ns("NSDDLL", "a.dll", "F")
    lua.ns("NSDCall", 3, "*8,8", call, "p")
    lua.ns("NSDSetSprite", 5, 1, ":a/2,0,3;")
    lua.ns("NSDOffMode", true)
    lua.ns("NSDTransition", 10, 500)
    lua.ns("NSDTransitionF", 18, 100, "rule.png")
    lua.ns("NSDTransition")
  } }
  interp = NScr::Interpreter.new(NScr::Script.new("*define\nluasub go\ngame\n*start\ngo:mov %1,1\nend\n"))
  host = NScrLuaHost.new({ "system.lua" => "" })
  interp.start_lua(NScrFakeLua.new(functions), host)
  2.times { assert_equal [:yield], nscr_frame(interp) }
  assert_equal [:effect, true], nscr_frame(interp)
  interp.resume
  assert_equal [:effect, false], nscr_frame(interp)
  interp.resume
  assert_equal [:end], nscr_frame(interp)
  assert_equal 1, interp.num(1)
  assert_equal [8, 0], sizes
  assert_equal [[:blt, 1, [2, 3, 4, 5, 6, 7], 2, 128], [:turn, 1, [10, 20, 0, 0, 8, 4, 1.5, 2, 30.5], 1, 255]],
               host.drawn[2, 2]
  assert_equal [:call, 3, "*8,8", "a.dll", "F", "p"], host.drawn[7]
  assert_equal [[:transition, 10, 500, nil], [:transition, 18, 100, "rule.png"], [:transition, 1, 0, nil]],
               host.drawn[10, 3]
  assert_equal ":c/2,0,3;nsd:1", interp.ops.select { |op| op[0] == :lsp }[0][2]
  assert_true interp.ops.include?([:direct_end])
end

# The host checks (scripts/nscr/interpreter_check.rb) have no Lua engine.
if defined?(NSLua)
  assert "NSLua runs Lua 5.1" do
    calls = []
    NSLua._lua_open(%w[NSA NSB]) do |name, args|
      calls << [name, args]
      name == "NSA" ? [args[0] + 1, "s", true, nil] : "refused"
    end
    source = "function f(a, ...) local n, s = NSA(a) return n, s, arg.n, 7 / 2, {1, 2} end\n" \
             "function g() return pcall(NSB) end\nfunction h() error('no', 0) end\nlocal continue = 1\n"
    assert_equal nil, NSLua._lua_run(source, "t.lua")
    assert_equal [true, 5, "s", 2, 3.5, [1, 2]], NSLua._lua_call("f", [4, "x", nil])
    assert_equal [["NSA", [4]]], calls
    assert_equal [true, false], NSLua._lua_call("g", [])[0, 2]
    assert_equal [false, "no"], NSLua._lua_call("h", [])
    assert_equal nil, NSLua._lua_call("nothing", [])
    assert_true NSLua._lua_run("x = = 1", "t.lua").include?("t.lua:1:")
  end

  assert "a script's system.lua waits from inside Lua" do
    lua = "NSLuaAnimationInterval(20)\nfunction NSCOM_go()\n local r = NSPopIntRef()\n for i = 1, 3 do\n" \
          "  NSExec('wait '..(i * 10))\n  NSSetIntValue(r, NSGetIntValue(r) + i)\n end\nend\n"
    interp = NScr::Interpreter.new(NScr::Script.new("*define\nluasub go\ngame\n*start\ngo %1\nmov %2,1\nend\n"))
    interp.start_lua(NSLua, NScrLuaHost.new({ "system.lua" => lua }))
    [10, 20, 30].each do |ms|
      assert_equal [:delay, ms], interp.run[0, 2]
      interp.resume
    end
    assert_equal [:end], interp.run
    assert_equal [6, 1], [interp.num(1), interp.num(2)]
  end
end

assert "NSCALL_close may ask, and says whether the game ends" do
  functions = { "NSCALL_close" => lambda { |lua, _args| lua.ns("NSYesNoBox", "really?", "") } }
  interp = nscr_lua("*define\nluacall close\ngame\n*start\nyesnobox %1,\"hi\",\"\":wait 500\nmov %2,1\nend\n", functions)
  assert_equal [:dialog, "hi"], interp.run[0, 2]
  assert_equal [:hold_close], interp.ops[0]
  interp.close_window
  assert_equal [:dialog, "really?"], interp.run[0, 2]
  # a second press while it asks
  interp.close_window
  interp.answer_dialog(false)
  assert_equal [:dialog, "hi"], interp.run[0, 2]
  interp.answer_dialog(true)
  assert_equal [:delay, 500], interp.run[0, 2]
  interp.close_window
  assert_equal [:dialog, "really?"], interp.run[0, 2]
  interp.answer_dialog(true)
  assert_equal [:end], interp.run
  assert_equal [1, 0], [interp.num(1), interp.num(2)]
end

assert "NSCALL_close interrupts a waiting Lua function, and a broken one ends the game" do
  steps = []
  functions = {
    "NSCOM_go" => lambda { |lua, _args|
      lua.ns("NSExec", "wait 100")
      steps << 1
      lua.ns("NSExec", "wait 200")
      steps << 2
      nil
    },
    "NSCALL_close" => lambda { |lua, _args|
      lua.ns("NSExec", "wait 7")
      raise "broken" if steps.size == 2
      false
    }
  }
  interp = nscr_lua("*define\nluasub go\nluacall close\ngame\n*start\ngo\nwait 300\nend\n", functions)
  assert_equal [:delay, 100], interp.run[0, 2]
  interp.close_window
  assert_equal [:delay, 7], interp.run[0, 2]
  interp.resume
  assert_equal [:delay, 100], interp.run[0, 2]
  interp.resume
  assert_equal [:delay, 200], interp.run[0, 2]
  interp.resume
  assert_equal [:delay, 300], interp.run[0, 2]
  interp.close_window
  assert_equal [:delay, 7], interp.run[0, 2]
  interp.resume
  assert_equal [:end], interp.run
  assert_equal 1, interp.errors.size
end

assert "a reset inside NSCALL_close unwinds what it interrupted" do
  functions = { "NSCOM_go" => lambda { |lua, _args| lua.ns("NSExec", "wait 100:mov %1,9") },
                "NSCALL_close" => lambda { |lua, _args| lua.ns("NSSystemCall", "reset") } }
  interp = nscr_lua("*define\nluasub go\nluacall close\ngame\n*start\ninc %200:go\nend\n", functions)
  assert_equal [:delay, 100], interp.run[0, 2]
  interp.close_window
  assert_equal [:delay, 100], interp.run[0, 2]
  assert_equal [2, 0], [interp.num(200), interp.num(1)]
  interp.resume
  assert_equal [:end], interp.run
  assert_equal 9, interp.num(1)
end

if defined?(NSDraw)
  # The red bytes of each row of buffer `no`.
  def nsdraw_rows(no)
    w, h = NSDraw._size(no)
    bytes = NSDraw._rgba(no).bytes
    Array.new(h) { |y| Array.new(w) { |x| bytes[(y * w + x) * 4] } }
  end

  assert "NSDraw copies, blends and adds inside the screen" do
    assert_false NSDraw._put(16, 4, 2, "x")
    assert_true NSDraw._put(16, 4, 2, [100, 0, 0, 255].pack("C4") * 8)
    # 2x2: 10 opaque, 200 half, 30 transparent, 40 opaque
    NSDraw._put(0, 2, 2, [10, 0, 0, 255, 200, 0, 0, 128, 30, 0, 0, 0, 40, 0, 0, 255].pack("C16"))
    NSDraw._blit(16, 0, [0, 0, 2, 2, 0, 0], 0, 255)
    assert_equal [[10, 200, 100, 100], [30, 40, 100, 100]], nsdraw_rows(16)
    assert_equal 255, NSDraw._rgba(16).getbyte(7)
    NSDraw._blit(16, 0, [2, 0, 2, 2, 0, 0], 1, 255)
    assert_equal [[10, 200, 10, 150], [30, 40, 100, 40]], nsdraw_rows(16)
    NSDraw._blit(16, 0, [3, 1, 50, 50, 1, 1], 2, 255)
    NSDraw._blit(16, 0, [-1, 0, 2, 1, 0, 0], 2, 255)
    assert_equal [[110, 200, 10, 150], [30, 40, 100, 80]], nsdraw_rows(16)
    NSDraw._blit(16, 0, [2_000_000_000, -2_000_000_000, 2_000_000_000, 5, 0, 0], 0, 255)
    NSDraw._fill(16, [1, -5, 3, 1, 7, 0, 0])
    assert_equal [[110, 7, 7, 150], [30, 40, 100, 80]], nsdraw_rows(16)
    assert_false NSDraw._blit(16, 9, [0, 0, 1, 1, 0, 0], 0, 255)
    assert_equal nil, NSDraw._size(9)
  end

  assert "NSDraw turns and scales about the centre" do
    pixels = [1, 2, 3, 4].map { |red| [red, 0, 0, 255] }.flatten.pack("C16")
    NSDraw._put(0, 2, 2, pixels)
    turned = lambda do |scale_x, scale_y, angle|
      NSDraw._put(16, 4, 4, [0, 0, 0, 255].pack("C4") * 16)
      NSDraw._turn(16, 0, [2, 2, 0, 0, 2, 2, scale_x, scale_y, angle], 1, 255)
      nsdraw_rows(16)
    end
    assert_equal [[0, 0, 0, 0], [0, 1, 2, 0], [0, 3, 4, 0], [0, 0, 0, 0]], turned.call(1, 1, 0)
    assert_equal [[0, 0, 0, 0], [0, 2, 4, 0], [0, 1, 3, 0], [0, 0, 0, 0]], turned.call(1.0, 1.0, 90)
    assert_equal [[1, 1, 2, 2], [1, 1, 2, 2], [3, 3, 4, 4], [3, 3, 4, 4]], turned.call(2, 2, 0.0)
    assert_equal [[0, 0, 0, 0], [0, 2, 1, 0], [0, 4, 3, 0], [0, 0, 0, 0]], turned.call(-1, 1, 0)
    assert_equal "\x03\x02\x01\x04", NSDraw._swap("\x01\x02\x03\x04")
    [0, 16].each { |no| NSDraw._drop(no) }
  end
end
