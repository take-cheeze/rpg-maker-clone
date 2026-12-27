# Unit tests for mruby-renpy's .rpy parser and project layer, against
# small synthetic sources.
#
# Full projects are validated against a real Ren'Py-shaped tree instead of
# fixtures here -- scripts/renpy/testbed_check.rb drives this exact mrblib
# source under CRuby over a genuine project layout, the way
# scripts/rpgu2u/testbed_check.rb does for U2U.

# ---- Logical lines --------------------------------------------------------

assert "Renpy::Script folds backslash and paren continuations" do
  sc = Renpy::Script.parse("label start:\n    $ a = [1,\n         2]\n    \"hi\"\n")
  kinds = sc.stmts.map(&:kind)
  assert_equal [:label, :assign, :say], kinds
  assert_equal [1, 2], Renpy::Expr.value(sc.stmts[1].who, {})
end

assert "Renpy::Script strips comments but keeps # in strings" do
  sc = Renpy::Script.parse("label start: # comment\n    \"a # b\"\n")
  assert_equal [:label, :say], sc.stmts.map(&:kind)
  assert_equal "a # b", sc.stmts[1].text
end

# ---- Statements -----------------------------------------------------------

assert "Renpy::Script parses say with and without a speaker" do
  sc = Renpy::Script.parse("label start:\n    \"narr\"\n    e \"hi\"\n")
  assert_equal ["narr", "hi"], sc.stmts[1..2].map(&:text)
  assert_equal [nil, "e"], sc.stmts[1..2].map(&:who)
end

assert "Renpy::Script parses menu and choices" do
  src = "label start:\n    menu:\n        \"a\":\n            jump x\n        \"b\":\n            jump y\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :menu, :choice, :jump, :choice, :jump], sc.stmts.map(&:kind)
  assert_equal ["a", "b"], sc.stmts.select { |s| s.kind == :choice }.map(&:text)
end

assert "Renpy::Script records labels, defines and images" do
  src = "define e = Character(\"E\")\nimage bg = \"bg.png\"\nlabel start:\n    jump start\n"
  sc = Renpy::Script.parse(src)
  assert_equal 2, sc.labels["start"]
  assert_equal 'Character("E")', sc.defines["e"]
  assert_equal '"bg.png"', sc.images["bg"]
end

assert "Renpy::Script skips python and logs unknowns" do
  src = "label start:\n    $ renpy.pause()\n    python:\n        y = 2\n    frobnicate now\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :python_line, :python_line, :python_line, :unknown], sc.stmts.map(&:kind)
  assert_equal 1, sc.unknowns.size
end

assert "Renpy::Script skips init python blocks" do
  src = "label start:\n    init python:\n        x = 1\n    \"hi\"\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :python_line, :python_line, :say], sc.stmts.map(&:kind)
  assert_equal 0, sc.unknowns.size
end

assert "Renpy::Script parses assignments, defaults and comparisons" do
  src = "default g = 5\nlabel s:\n    $ g = 1\n    $ g += 2\n    $ g -= 1\n    $ g == 1\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:default, :label, :assign, :assign, :assign, :python_line], sc.stmts.map(&:kind)
  assert_equal "5", sc.defaults["g"]
  assert_equal ["1", "g + (2)", "g - (1)"], sc.stmts[2..4].map(&:who)
end

assert "Renpy::Script parses if/elif/else/while and conditional choices" do
  src = "label s:\n    if a > 1:\n        \"x\"\n    elif b:\n        \"y\"\n    else:\n        \"z\"\n" \
        "    while n < 3:\n        $ n += 1\n    menu:\n        \"Go\" if a == 'k:':\n            jump s\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :if, :say, :elif, :say, :else, :say, :while, :assign, :menu, :choice, :jump],
               sc.stmts.map(&:kind)
  assert_equal ["a > 1", "b", "n < 3"], [sc.stmts[1].text, sc.stmts[3].text, sc.stmts[7].text]
  assert_equal ["Go", "a == 'k:'"], [sc.stmts[10].text, sc.stmts[10].who]
  assert_equal 0, sc.unknowns.size
end

assert "Renpy.show_parts takes the tag of an as clause" do
  assert_equal ["eileen happy", "twin"], Renpy.show_parts("eileen happy as twin at left")
  assert_equal ["eileen happy", "twin"], Renpy.show_parts("eileen happy at left as twin")
  assert_equal ["eileen happy", "eileen"], Renpy.show_parts("eileen happy behind bob")
end

assert "Renpy.show_parts splits names, tags and properties" do
  assert_equal ["eileen happy", "eileen"], Renpy.show_parts("eileen happy")
  assert_equal ["eileen happy", "eileen"], Renpy.show_parts("eileen happy at right")
  assert_equal ["bg room", "bg"], Renpy.show_parts("bg room with dissolve")
  assert_equal ["moon", "moon"], Renpy.show_parts("moon behind mary")
  assert_equal ["", nil], Renpy.show_parts("   ")
end

assert "Renpy::Script parses scene/show/hide/with/jump/call/return" do
  src = "label s:\n    scene bg\n    show e\n    with d\n    hide e\n    call t\n    return\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :scene, :show, :with, :hide, :call, :return], sc.stmts.map(&:kind)
end

assert "Renpy::Script parses nvl show/clear/hide" do
  src = "label s:\n    nvl show\n    \"a\"\n    nvl clear\n    nvl hide\n"
  sc = Renpy::Script.parse(src)
  nvl = sc.stmts.select { |s| s.kind == :nvl }
  assert_equal ["show", "clear", "hide"], nvl.map(&:text)
  assert_equal 0, sc.unknowns.size
end

assert "Renpy::Script parses pause and window" do
  src = "label s:\n    pause\n    pause 0.5\n    window hide\n    window show\n    window auto\n"
  sc = Renpy::Script.parse(src)
  assert_equal ["", "0.5"], sc.stmts.select { |s| s.kind == :pause }.map(&:text)
  assert_equal ["hide", "show", "auto"], sc.stmts.select { |s| s.kind == :window }.map(&:text)
  assert_equal 0, sc.unknowns.size
end

assert "Renpy::Script parses audio statements" do
  src = "label s:\n    play music \"tune.ogg\" fadein 1.5\n    play sound click.ogg\n    stop music fadeout 2\n    queue music next.ogg\n"
  sc = Renpy::Script.parse(src)
  plays = sc.stmts.select { |s| s.kind == :play }
  assert_equal ["music \"tune.ogg\" fadein 1.5", "sound click.ogg"], plays.map(&:text)
  assert_equal ["music", "sound"], plays.map(&:who)
  assert_equal ["music fadeout 2"], sc.stmts.select { |s| s.kind == :stop }.map(&:text)
  assert_equal ["music next.ogg"], sc.stmts.select { |s| s.kind == :queue }.map(&:text)
  assert_equal 0, sc.unknowns.size
end

assert "Renpy.expand_text keeps plain text whole" do
  segs = Renpy.expand_text("hello there")
  assert_equal [["hello there", {}]], segs
end

assert "Renpy.expand_text applies nested style tags" do
  segs = Renpy.expand_text("a{b}b{color=#f00}c{/color}{/b}d")
  assert_equal ["a", "b", "c", "d"], segs.map { |s| s[0] }
  assert_equal({}, segs[0][1])
  assert_equal({ bold: true }, segs[1][1])
  assert_equal({ bold: true, color: "#f00" }, segs[2][1])
  assert_equal({}, segs[3][1])
end

assert "Renpy.expand_text handles escapes" do
  segs = Renpy.expand_text("x\\ny\\\\z\\{w\\[v")
  assert_equal "x\ny\\z{w[v", segs[0][0]
  assert_equal [["{", {}]], Renpy.expand_text("{{")
end

assert "Renpy.expand_text closes unclosed tags at the end" do
  segs = Renpy.expand_text("{b}bold to the end")
  assert_equal [["bold to the end", { bold: true }]], segs
end

assert "Renpy.expand_text reports unknown tags and drops stray closes" do
  assert_equal [["a", {}], [:unknown, "foo"], ["b", {}]], Renpy.expand_text("a{foo}b")
  assert_equal [[" ", { space: 10 }], ["x", {}]], Renpy.expand_text("{space=10}x")
  assert_equal [["a", { bold: true }], ["\n", { bold: true, vspace: 20 }], ["b", { bold: true }]],
               Renpy.expand_text("{b}a{vspace=20}b")
  assert_equal [["ab", {}]], Renpy.expand_text("a{/b}b")
  assert_equal [["x", { italic: true, underline: true }], ["y", {}]], Renpy.expand_text("{i}{u}x{/u}{/i}{a=l}y{/a}")
end

assert "Renpy.text_stages cuts a line at its waits" do
  st = Renpy.text_stages(Renpy.expand_text("one{w}two{w=0.5}three"))
  assert_equal [[["one", {}]], [:wait, nil]], st[0]
  assert_equal [[["two", {}]], [:wait, 30]], st[1]
  assert_equal [[["three", {}]], nil], st[2]
  st = Renpy.text_stages(Renpy.expand_text("a{p}b{nw}"))
  assert_equal [[["a", {}]], [:page, nil]], st[0]
  assert_equal [[["\n", {}], ["b", {}]], :nowait], st[1]
  assert_equal [[[], nil]], Renpy.text_stages([])
end

assert "Renpy.text_stages drops waits before {fast}" do
  st = Renpy.text_stages(Renpy.expand_text("a{w}b{nw}{fast}c{w}d"))
  # The runs before {fast} are marked to show at once, never typed out.
  f = { fast: true }
  assert_equal [[[["a", f], ["b", f], ["c", {}]], [:wait, nil]], [[["d", {}]], nil]], st
end

assert "Renpy.expand_text keeps {cps} speeds" do
  segs = Renpy.expand_text("{cps=20}a{cps=*2}b{/cps}{/cps}c")
  assert_equal [["a", { cps: 20.0 }], ["b", { cps: 20.0, cps_mult: 2.0 }], ["c", {}]], segs
  assert_equal 20.0, Renpy.run_cps(segs[0][1], 0)
  assert_equal 40.0, Renpy.run_cps(segs[1][1], 0)
  assert_equal 0, Renpy.run_cps({ cps_mult: 2.0 }, 0)
  assert_equal 30.0, Renpy.run_cps({ cps_mult: 2.0 }, 15.0)
  assert_equal 15.0, Renpy.run_cps({}, 15.0)
end

assert "Renpy.reveal_rows types the current stage's runs in order" do
  typed = { tw: 1, tw_cps: 30.0 }
  rows = [[["old ", { tw: 0, tw_cps: 30.0 }], ["abc", typed]], [["de", typed], ["!", {}]]]
  # 2 frames a character at 30 cps; the earlier stage's run is free.
  assert_equal [[[["old ", { tw: 0, tw_cps: 30.0 }]]], 4, false], Renpy.reveal_rows(rows, 1, 1)
  assert_equal [[[["old ", { tw: 0, tw_cps: 30.0 }], ["ab", typed]]], 6, false], Renpy.reveal_rows(rows, 1, 5)
  out, n, done = Renpy.reveal_rows(rows, 1, 9)
  assert_equal [[["d", typed]], 8, false], [out[1], n, done]
  assert_equal [rows, 10, true], Renpy.reveal_rows(rows, 1, 10)
end

assert "Renpy.character_of reads what_slow_cps" do
  assert_equal({ name: "S", slow_cps: 25.0 }, Renpy.character_of('Character("S", what_slow_cps=25)'))
end

assert "Renpy.expand_text reports wait, page and nowait markers" do
  segs = Renpy.expand_text("one{w}two{p=1}three{nw}four{w=0.5}")
  markers = segs.reject { |s| s[1].is_a?(Hash) }
  assert_equal [[:wait, nil], [:page, "1"], [:nowait, nil], [:wait, "0.5"]], markers
  assert_equal ["one", "two", "three", "four"], segs.select { |s| s[1].is_a?(Hash) }.map { |s| s[0] }
end

assert "Renpy.expand_text handles the empty string" do
  assert_equal [], Renpy.expand_text("")
end

# ---- Expressions ------------------------------------------------------------

assert "Renpy::Expr evaluates Python operators" do
  st = { "n" => 3, "s" => "ab", "persistent.x" => 1 }
  assert_equal 7, Renpy::Expr.value("1 + 2 * 3", st)
  assert_equal(-4, Renpy::Expr.value("-7 // 2", st))
  assert_equal 2, Renpy::Expr.value("-7 % 3", st)
  assert_equal 3.5, Renpy::Expr.value("7 / 2", st)
  assert_equal true, Renpy::Expr.value("1 < n <= 3 and 'a' in s", st)
  assert_equal "ab", Renpy::Expr.value("n == 3 and s", st)
  assert_equal nil, Renpy::Expr.value("0 or None", st)
  assert_equal true, Renpy::Expr.value("not persistent.y", st)
  assert_equal 1, Renpy::Expr.value("persistent.x", st)
  assert_equal "abab", Renpy::Expr.value("s * 2", st)
  assert_equal [1, 2], Renpy::Expr.value("[1] + [2]", st)
end

assert "Renpy::Expr gives None for what it cannot evaluate" do
  assert_nil Renpy::Expr.value("1 / 0", {})
  assert_nil Renpy::Expr.value("undefined_name", {})
  assert_nil Renpy::Expr.value("len(x)", {})
  assert_nil Renpy::Expr.value("1 +", {})
  assert_nil Renpy::Expr.value("'a' < 1", {})
  assert_nil Renpy::Expr.value("foo(1)", {})
  assert_nil Renpy::Expr.value("[1][3]", {})
  assert_nil Renpy::Expr.value("int('x')", {})
end

assert "Renpy::Expr calls builtins and subscripts" do
  st = { "s" => "abc", "l" => [3, 1, 2], "d" => { "k" => 5 } }
  assert_equal 3, Renpy::Expr.value("len(s)", st)
  assert_equal "3x", Renpy::Expr.value("str(len(l)) + 'x'", st)
  assert_equal(-12, Renpy::Expr.value("int(' -12 ')", st))
  assert_equal 2.5, Renpy::Expr.value("float('2.5')", st)
  assert_equal 4, Renpy::Expr.value("abs(-4)", st)
  assert_equal 1, Renpy::Expr.value("min(l)", st)
  assert_equal 3, Renpy::Expr.value("max(1, 3, 2)", st)
  assert_equal 2, Renpy::Expr.value("round(2.5)", st)
  assert_equal true, Renpy::Expr.value("bool(l)", st)
  assert_equal "c", Renpy::Expr.value("s[-1]", st)
  assert_equal "bc", Renpy::Expr.value("s[1:]", st)
  assert_equal 5, Renpy::Expr.value("d['k']", st)
  assert_equal({ "a" => [1] }, Renpy::Expr.value("{'a': [1]}", st))
  r = Renpy::Expr.value("renpy.random.randint(1, 6)", st)
  assert_true r >= 1 && r <= 6
  assert_true [3, 1, 2].include?(Renpy::Expr.value("renpy.random.choice(l)", st))
end

assert "Renpy::Python runs assignments, calls and if, skips the rest" do
  st = { "l" => [] }
  lines = [[0, "x = 2"], [0, "x *= 3  # six"], [0, "l.append(x)"], [0, "if x > 5:"],
           [4, "y = 'big'"], [0, "else:"], [4, "y = 'small'"], [0, "with open('f') as h:"], [4, "z = 1"],
           [0, "renpy.pause()"]]
  assert_equal %w[x x y], Renpy::Python.run(lines, st)
  assert_equal 6, st["x"]
  assert_equal [6], st["l"]
  assert_equal "big", st["y"]
  assert_false st.key?("z")
end

assert "Renpy::Python runs def with defaults, keywords and a local scope" do
  st = { "t" => 100 }
  lines = [[0, "def add(a, b=10):"], [4, "'''Docstring.'''"], [4, "t = a + b"], [4, "return t"],
           [0, "def bump(n):"], [4, "global t"], [4, "t += n"],
           [0, "x = add(1)"], [0, "y = add(1, b=2)"], [0, "z = add(b=3, a=4)"], [0, "bump(5)"],
           [0, "def fact(n):"], [4, "if n <= 1:"], [8, "return 1"], [4, "return n * fact(n - 1)"],
           [0, "f = fact(5)"]]
  Renpy::Python.run(lines, st)
  assert_equal [11, 3, 7, 105, 120], [st["x"], st["y"], st["z"], st["t"], st["f"]]
  assert_equal "<function add>", Renpy::Expr.repr(st["add"])
  assert_equal 9, Renpy::Expr.value("add(4, 5)", st)
  assert_nil Renpy::Expr.value("add(1, c=2)", st)
  assert_nil Renpy::Expr.value("add()", st)
  assert_equal 2.5, Renpy::Expr.value("round(2.54, ndigits=1)", st)
end

assert "Renpy::Python runs for and while with break and continue" do
  st = { "d" => { "a" => 1, "b" => 2 } }
  lines = [[0, "s = 0"], [0, "for i in range(10):"], [4, "if i % 2 == 0:"], [8, "continue"],
           [4, "if i > 7:"], [8, "break"], [4, "s += i"],
           [0, "keys = ''"], [0, "for k in d:"], [4, "keys += k"],
           [0, "chars = []"], [0, "for c in 'hi':"], [4, "chars.append(c)"],
           [0, "pairs = 0"], [0, "for k, v in d.items():"], [4, "pairs += v"],
           [0, "n = 0"], [0, "while True:"], [4, "n += 1"], [4, "if n == 3:"], [8, "break"]]
  Renpy::Python.run(lines, st)
  assert_equal [16, "ab", ["h", "i"], 3, 3], [st["s"], st["keys"], st["chars"], st["pairs"], st["n"]]
  assert_equal [5, 3, 1], Renpy::Expr.value("range(5, 0, -2)", {})
  assert_equal [[0, "a"]], Renpy::Expr.value("enumerate(['a'])", {})
end

assert "Renpy::Python assigns subscripts and unpacks tuples" do
  st = { "d" => {}, "l" => [1, 2] }
  Renpy::Python.run([[0, "d['k'] = 1"], [0, "l[0] += 5"], [0, "l[-1] = 'x'"], [0, "a, b = 1, 2"],
                     [0, "a, b = b, a"], [0, "[p, (q, r)] = [0, 'qr']"]], st)
  assert_equal({ "k" => 1 }, st["d"])
  assert_equal [6, "x"], st["l"]
  assert_equal [2, 1, 0, "q", "r"], [st["a"], st["b"], st["p"], st["q"], st["r"]]
end

assert "Renpy::Python imports only the modules it provides" do
  st = {}
  assert_equal ["randint"], Renpy::Python.run([[0, "import random, renpy"], [0, "import socket"],
                                               [0, "from random import randint"]], st)
  assert_equal 4, Renpy::Expr.value("randint(4, 4)", st)
  assert_equal 4, Renpy::Expr.value("random.randint(4, 4)", st)
  assert_false Renpy.slot_var?("randint", st["randint"])
  assert_false Renpy.slot_var?("persistent.seen", true)
  assert_true Renpy.slot_var?("seen", true)
end

assert "Renpy::Expr truthiness and repr round trip" do
  assert_false Renpy::Expr.truthy?(0)
  assert_false Renpy::Expr.truthy?("")
  assert_false Renpy::Expr.truthy?([])
  assert_true Renpy::Expr.truthy?("0")
  [nil, true, false, 42, -1.5, "it's\nhere", [1, "a"]].each do |v|
    assert_equal v, Renpy::Expr.value(Renpy::Expr.repr(v), {})
  end
  assert_equal "None", Renpy::Expr.to_str(nil)
  assert_equal "['a', 1]", Renpy::Expr.to_str(["a", 1])
end

assert "Renpy::Python generators run lazily and serve the iterator protocol" do
  st = {}
  Renpy::Python.run([[0, "def countdown(n):"], [4, "while n > 0:"], [8, "yield n"], [8, "n -= 1"],
                     [0, "def both():"], [4, "yield 0"], [4, "yield from countdown(2)"], [4, "got = yield"],
                     [4, "if got is None:"], [8, "return"], [4, "yield 'never'"],
                     [0, "def forever():"], [4, "i = 0"], [4, "while True:"], [8, "yield i"], [8, "i += 1"],
                     [0, "class Steps(object):"], [4, "def __init__(self, n):"], [8, "self.n = n"],
                     [4, "def __iter__(self):"], [8, "return self"],
                     [4, "def __next__(self):"], [8, "if self.n == 0:"], [12, "raise StopIteration"],
                     [8, "self.n -= 1"], [8, "return self.n"],
                     [0, "g = countdown(3)"], [0, "first = next(g)"], [0, "rest = list(g)"],
                     [0, "again = list(g)"], [0, "seq = list(both())"], [0, "s = Steps(3)"],
                     [0, "walked = [x * 2 for x in Steps(2)]"], [0, "one = next(s)"], [0, "tail = list(s)"],
                     [0, "done = next(s, 'end')"], [0, "it = iter([7, 8])"], [0, "a = next(it)"],
                     [0, "big = len(list(zip(forever(), range(50))))"],
                     [0, "try:"], [4, "next(iter([]))"], [0, "except StopIteration:"], [4, "stopped = True"]], st)
  assert_equal [3, [2, 1], [], [0, 2, 1, nil]], [st["first"], st["rest"], st["again"], st["seq"]]
  assert_equal [[2, 0], 2, [1, 0], "end", 7, true], [st["walked"], st["one"], st["tail"], st["done"], st["a"], st["stopped"]]
  assert_equal 50, st["big"]
  assert_equal [true, "generator", 6], Renpy::Expr.value("[next((x for x in [1, 2])) == 1, type(countdown(1)).__name__, " \
                                                          "sum(x for x in countdown(3))]", st)
  assert_true Renpy::Expr.value("2 in countdown(3)", st)
  assert_false Renpy.slot_var?("g", st["g"])
end

assert "Renpy::Python generators pause at each yield: endless ones, send, return values" do
  st = {}
  Renpy::Python.run([[0, "trace = []"],
                     [0, "def forever():"], [4, "i = 0"], [4, "while True:"], [8, "trace.append(i)"], [8, "yield i"],
                     [8, "i += 1"],
                     [0, "def echo():"], [4, "total = 0"], [4, "while True:"], [8, "got = yield total"],
                     [8, "if got is None:"], [12, "return total"], [8, "total += got"],
                     [0, "def outer():"], [4, "r = yield from echo()"], [4, "yield 'r=%d' % r"],
                     [0, "g = forever()"], [0, "a = next(g)"], [0, "b = next(g)"], [0, "seen = list(trace)"],
                     [0, "pairs = list(zip(forever(), 'xy'))"],
                     [0, "for n in forever():"], [4, "if n == 3:"], [8, "break"],
                     [0, "import itertools"], [0, "from itertools import islice, count"],
                     [0, "sl = list(itertools.islice(forever(), 2, 8, 2))"], [0, "cn = list(islice(count(5), 3))"],
                     [0, "squares = (x * x for x in count())"], [0, "sq = [next(squares), next(squares), next(squares)]"],
                     [0, "en = list(islice(enumerate(forever()), 2))"],
                     [0, "e = echo()"], [0, "s0 = next(e)"], [0, "s1 = e.send(5)"], [0, "s2 = e.send(2)"],
                     [0, "try:"], [4, "e.send(None)"], [0, "except StopIteration as stop:"], [4, "ret = stop.value"],
                     [0, "o = outer()"], [0, "o0 = next(o)"], [0, "o1 = o.send(4)"], [0, "o2 = o.send(None)"],
                     [0, "late = next(o, 'gone')"]], st)
  assert_equal [0, 1, [0, 1]], [st["a"], st["b"], st["seen"]]
  assert_equal [[0, "x"], [1, "y"]], st["pairs"]
  assert_equal [3, [2, 4, 6], [5, 6, 7], [0, 1, 4], [[0, 0], [1, 1]]], [st["n"], st["sl"], st["cn"], st["sq"], st["en"]]
  assert_equal [0, 5, 7, 7], [st["s0"], st["s1"], st["s2"], st["ret"]]
  assert_equal [0, 4, "r=4", "gone"], [st["o0"], st["o1"], st["o2"], st["late"]]
end

assert "Renpy::PyTask pauses a block at a waiting call nested in if/for/def" do
  st = {}
  waits = []
  hook = lambda do |code, scope|
    m = code.match(/\Await\((.*)\)\z/)
    m.nil? ? nil : lambda { waits.push(Renpy::Expr.value(m[1], scope)) }
  end
  task = Renpy::PyTask.new([[0, "def helper(k):"], [4, "wait(30)"], [4, "return k"],
                            [0, "log = []"], [0, "for i in range(2):"], [4, "wait(i)"], [4, "log.append(i)"],
                            [0, "if log:"], [4, "try:"], [8, "got = helper(3)"], [4, "finally:"], [8, "fin = 1"],
                            [0, "done = True"]], st, hook)
  assert_true task.resume
  assert_equal [[0], []], [waits, st["log"]]
  assert_equal %w[helper log i], task.assigned
  assert_true task.resume
  assert_equal [[0, 1], [0]], [waits, st["log"]]
  assert_true task.resume
  assert_equal [0, 1, 30], waits
  # Paused inside the try: the caller's state has no try in progress.
  assert_false Renpy::Python.trying?
  assert_false task.resume
  assert_equal [3, 1, true, [0, 1]], [st["got"], st["fin"], st["done"], st["log"]]
  assert_false Renpy::Python.trying?
  assert_false Renpy::Python.in_function?
end

assert "Renpy::PyTask waits on locals, as values, in generators and in a sorted() key" do
  st = {}
  waits = []
  hook = lambda do |code, scope|
    m = code.match(/\Await\((.*)\)\z/)
    m.nil? ? nil : lambda { waits.push(Renpy::Expr.value(m[1], scope)) }
  end
  task = Renpy::PyTask.new([[0, "def f(k):"], [4, "wait(k)"], [4, "return k"],
                            [0, "a = f(7)"], [0, "x = wait(3)"],
                            [0, "def g():"], [4, "for i in range(2):"], [8, "wait(100 + i)"], [8, "yield i"],
                            [0, "got = [v for v in g()]"],
                            [0, "s = sorted([3, 1], key=lambda v: (wait(v), v)[1])"]], st, hook)
  n = 0
  n += 1 while task.resume(n)
  assert_equal [7, 3, 100, 101, 3, 1], waits
  # x is what the task was resumed with at that wait.
  assert_equal [7, 2, [0, 1], [1, 3]], [st["a"], st["x"], st["got"], st["s"]]
end

assert "Renpy::PyRef Characters and transitions as values, called through the task's say" do
  st = { "e" => Renpy::PyRef.new(:character, "e") }
  said = []
  say = lambda do |ch, args, kw, _scope|
    lambda do
      said.push([ch.src, args, kw])
      false
    end
  end
  hook = lambda { |_code, _scope| nil }
  task = Renpy::PyTask.new([[0, "def f(who, t):"], [4, "who('hi', interact=False)"], [4, "return t"],
                            [0, "got = f(e, Dissolve(0.5, alpha=True))"], [0, "n = narrator"], [0, "w = wipeleft"],
                            [0, "r = repr(MultipleTransition([False, dissolve, True]))"]], st, hook, nil, say)
  assert_false task.resume
  assert_equal [["e", ["hi"], [["interact", false]]]], said.map { |s, a, k| [s, a, k.to_a] }
  assert_equal "Dissolve(0.5, alpha=True)", st["got"].src
  assert_equal [true, "narrator", "wipeleft"], [st["n"].character?, st["n"].src, st["w"].src]
  assert_equal "MultipleTransition([False, dissolve, True])", st["r"]
end

assert "Renpy::PyRef Characters made in Python: attributes, str, equality and the save text" do
  e = Renpy::PyRef.new(:character, "e", nil, { name: "Eileen", kind: "adv", color: "#fff", image: "eileen" })
  st = { "e" => e, "hero" => "Lee" }
  Renpy::PyRef.store = st
  Renpy::Python.run([[0, "g = Character('Guest', kind=e, who_color='#f00', what_suffix='!')"],
                     [0, "d = Character('hero', dynamic=True)"], [0, "n = NVLCharacter(None)"],
                     [0, "facts = [g.name, g.who_args, g.what_suffix, g.image_tag, str(d), d.name, n.mode, str(e)]"],
                     [0, "same = [e == e, g == Character('Guest', kind=e, who_color='#f00', what_suffix='!'), g == e]"]], st)
  assert_equal ["Guest", { "color" => "#f00" }, "!", "eileen", "Lee", "hero", "nvl", "Eileen"], st["facts"]
  assert_equal [true, true, false], st["same"]
  assert_equal "__pyref__('character', 'e')", Renpy::Expr.dump(e)
  text = Renpy::Expr.dump(st["g"])
  back = Renpy::Expr.load(text, st)
  assert_equal st["g"], back
  assert_equal "#f00", back.spec[:color]
  assert_true Renpy::Expr.load(Renpy::Expr.dump(st["n"]), st) == st["n"]
  assert_true Renpy::Expr.load("__pyref__('character', 'e')", st).equal?(e)
  assert_equal "Dissolve(1.0)", Renpy::Expr.load("__pyref__('transition', 'Dissolve(1.0)')", st).src
  assert_true Renpy.slot_var?("g", st["g"])
  # Two names (and a list) holding one Character load back holding one.
  vals = [st["g"], st["g"], [st["g"]]]
  refs = Renpy::Expr.shared_refs(vals)
  memo = {}
  out = vals.map { |v| Renpy::Expr.load(Renpy::Expr.dump(v, refs), st, memo) }
  assert_true out[0].equal?(out[1]) && out[2][0].equal?(out[0]) && !out[0].equal?(st["g"])
  Renpy::PyRef.store = nil
end

assert "Renpy::PyTask#abandon runs finally blocks and closes the generators it left paused" do
  st = {}
  hook = lambda do |code, _scope|
    code == "wait()" ? lambda { true } : nil
  end
  task = Renpy::PyTask.new([[0, "trail = []"],
                            [0, "def gen(tag):"], [4, "try:"], [8, "yield tag"], [8, "yield tag"],
                            [4, "finally:"], [8, "trail.append(tag)"],
                            [0, "keep = gen('kept')"], [0, "next(keep)"],
                            [0, "def run():"], [4, "g = gen('local')"], [4, "next(g)"],
                            [4, "try:"], [8, "wait()"], [4, "except BaseException:"], [8, "trail.append('caught')"],
                            [4, "finally:"], [8, "trail.append('run')"],
                            [0, "run()"], [0, "trail.append('after')"]], st, hook)
  assert_true task.resume
  task.abandon("test")
  # No except takes the abandonment; the finally runs, then the paused
  # generator the store does not hold is closed.
  assert_equal %w[run local], st["trail"]
  assert_false st["keep"].done
  assert_equal [], task.gens
  assert_false task.resume
  assert_false Renpy::Python.in_function?
end

# The order CPython 3 gives (an exception raised where the block waits):
# every finally first, as the traceback keeps the frames; then the frames'
# paused generators, innermost frame first. A returning frame's dropped
# generator closes at the return; one a lazy builtin in the store holds
# lives on.
assert "Renpy::PyTask closes paused generators in CPython's order" do
  st = {}
  hook = lambda { |code, _scope| code == "wait()" ? lambda { true } : nil }
  task = Renpy::PyTask.new([[0, "trail = []"],
                            [0, "def g(tag):"], [4, "try:"], [8, "yield 1"], [8, "yield 2"], [4, "finally:"],
                            [8, "trail.append(tag)"],
                            [0, "def inner():"], [4, "x = g('inner')"], [4, "next(x)"],
                            [4, "try:"], [8, "wait()"], [4, "finally:"], [8, "trail.append('inner finally')"],
                            [0, "def run():"], [4, "y = g('run')"], [4, "next(y)"],
                            [4, "try:"], [8, "inner()"], [4, "finally:"], [8, "trail.append('run finally')"],
                            [0, "def made():"], [4, "z = g('returned')"], [4, "next(z)"], [4, "w = g('ret-local')"],
                            [4, "next(w)"], [4, "trail.append('made returns')"], [4, "return z"],
                            [0, "keep = g('kept')"], [0, "next(keep)"],
                            [0, "def top():"], [4, "t = made()"], [4, "trail.append('top got')"],
                            [4, "global held, box"], [4, "held = zip(g('zipped'), [1, 2])"], [4, "next(held)"],
                            [4, "mapped = map(str, g('mapped'))"], [4, "box = [mapped]"], [4, "next(mapped)"],
                            [4, "run()"],
                            [0, "try:"], [4, "top()"], [0, "finally:"], [4, "trail.append('outer finally')"]], st, hook)
  assert_true task.resume
  task.abandon("test")
  assert_equal ["made returns", "ret-local", "top got", "inner finally", "run finally", "outer finally",
                "inner", "run", "returned"], st["trail"]
  assert_false st["keep"].done
  Renpy::Python.run([[0, "h = next(held)"], [0, "m = next(box[0])"]], st)
  assert_equal [[2, 2], "2"], [st["h"], st["m"]]
end

assert "Renpy::PyTask closes the generators a finished block left paused and nothing holds" do
  st = {}
  task = Renpy::PyTask.new([[0, "trail = []"],
                            [0, "def g(tag):"], [4, "try:"], [8, "yield 1"], [8, "yield 2"], [4, "finally:"],
                            [8, "trail.append(tag)"],
                            [0, "kept = g('kept')"], [0, "next(kept)"], [0, "next(g('temp'))"],
                            [0, "it = iter(enumerate(g('wrapped')))"], [0, "next(it)"],
                            [0, "trail.append('end')"]], st, lambda { |_c, _s| nil })
  assert_false task.resume
  assert_equal %w[temp end], st["trail"]
  assert_equal [false, false], [st["kept"].done, st["it"].holds[0].done]
end

# Python 3.14's order: a generator made and dropped in one statement
# closes as that statement ends (an if/while test before its body, a for
# loop's iterator as the loop ends); one a caller's except catches the
# exception of closes as the handler ends (before its finally), a
# raising statement's own temporary before the handler runs.
assert "Renpy::PyTask closes statement temporaries and handled tracebacks' generators in CPython's order" do
  src = ["trail = []",
         "def g(tag):", "    try:", "        yield 1", "        yield 2", "    finally:", "        trail.append(tag)",
         "next(g('temp'))", "trail.append('after next')",
         "for x in g('loop'):", "    break",
         "trail.append('after for')",
         "r = list(zip(g('zip'), [1]))", "trail.append('after zip')",
         "if next(g('cond')):", "    trail.append('if body')",
         "while next(g('while')):", "    trail.append('while body')", "    break",
         "def raiser():", "    gg = g('raiser')", "    next(gg)", "    raise ValueError('x')",
         "def caller():", "    try:", "        raiser()", "    except ValueError:", "        trail.append('handler')",
         "    finally:", "        trail.append('finally')",
         "    trail.append('after try')",
         "caller()",
         "def same():", "    try:", "        x = [next(g('same temp')), 1 / 0]", "    except ZeroDivisionError:",
         "        trail.append('handler 2')",
         "same()",
         "def early():", "    try:", "        raiser()", "    except ValueError:", "        trail.append('handler 3')",
         "        return 5",
         "early()",
         "def f():", "    loc = g('callee local')", "    next(loc)", "    x = [next(g('callee temp')), 1 / 0]",
         "try:", "    f()", "except ZeroDivisionError:", "    trail.append('handler 4')",
         "def gy():", "    yield next(g('yield temp'))", "    trail.append('resumed')", "    yield 2",
         "it = gy()", "next(it)", "trail.append('paused')", "next(it)", "trail.append('end')"]
  lines = src.map { |l| [l.size - l.lstrip.size, l.strip] }
  st = {}
  assert_false Renpy::PyTask.new(lines, st, lambda { |_c, _s| nil }).resume
  assert_equal ["temp", "after next", "loop", "after for", "zip", "after zip", "cond", "if body", "while", "while body",
                "handler", "raiser", "finally", "after try", "same temp", "handler 2", "handler 3", "raiser",
                "callee temp", "handler 4", "callee local", "yield temp", "paused", "resumed", "end"],
               st["trail"]
end

assert "Renpy::Python random/math helpers, pow, callable, print and more str/dict methods" do
  st = {}
  Renpy::Python.run([[0, "import math"], [0, "from random import shuffle, sample, uniform, randrange"],
                     [0, "xs = [1, 2, 3, 4]"], [0, "shuffle(xs)"], [0, "s = sorted(xs)"],
                     [0, "smp = sorted(sample([5, 6, 7], 3))"], [0, "u = 1 <= uniform(1, 2) <= 2"],
                     [0, "rr = (randrange(0, 10, 5) in (0, 5), renpy.random.randrange(1), randrange(3, 0, -3))"],
                     [0, "fl = (math.floor(2.7), math.ceil(2.1), math.sqrt(16))"],
                     [0, "p = (pow(2, 10), pow(3, 4, 5), callable(len), callable(3))"],
                     [0, "print('hi', 3, sep='-')"],
                     [0, "fk = dict.fromkeys(['a', 'b'], 0)"], [0, "pi = fk.popitem()"],
                     [0, "sp = ('a,b,c'.split(',', 1), 'a,b,c'.rsplit(',', 1), '  a b  c '.split(None, 1), " \
                         "'  a b  c '.rsplit(None, 1), 'a b'.rsplit())"],
                     [0, "sm = ('Hello'.casefold(), 'v1.2'.removeprefix('v'), 'x.rpy'.removesuffix('.rpy'), " \
                         "'12'.isnumeric(), 'a'.isdecimal())"]], st)
  assert_equal [[1, 2, 3, 4], [5, 6, 7], true, [true, 0, 3]], [st["s"], st["smp"], st["u"], st["rr"]]
  assert_equal [[2, 3, 4.0], [1024, 1, true, false]], [st["fl"], st["p"]]
  assert_equal [{ "a" => 0 }, ["b", 0]], [st["fk"], st["pi"]]
  assert_equal [%w[a b,c], %w[a,b c], ["a", "b  c "], ["  a b", "c"], %w[a b]], st["sp"]
  assert_equal ["hello", "1.2", "x", true, false], st["sm"]
end

assert "Renpy::Python yield expressions, close() and throw()" do
  st = {}
  Renpy::Python.run([[0, "def acc():"], [4, "total = 0"], [4, "while True:"], [8, "total += yield"], [8, "out.append(total)"],
                     [0, "out = []"], [0, "c = acc()"], [0, "next(c)"], [0, "c.send(2)"], [0, "c.send(5)"],
                     [0, "def pr():"], [4, "seen.append((yield 1))"], [4, "x = f2((yield 2))"], [4, "yield x"],
                     [0, "def f2(v):"], [4, "return v * 10"],
                     [0, "seen = []"], [0, "q = pr()"], [0, "q0 = next(q)"], [0, "q1 = q.send('a')"], [0, "q2 = q.send(4)"],
                     [0, "fin = []"],
                     [0, "def guarded():"], [4, "try:"], [8, "yield 1"], [8, "yield 2"], [4, "finally:"],
                     [8, "fin.append('closed')"],
                     [0, "gg = guarded()"], [0, "next(gg)"], [0, "gg.close()"], [0, "after = next(gg, 'gone')"],
                     [0, "def catcher():"], [4, "while True:"], [8, "try:"], [12, "yield 'ok'"],
                     [8, "except ValueError as e:"], [12, "yield 'caught ' + str(e)"],
                     [0, "ct = catcher()"], [0, "c0 = next(ct)"], [0, "c1 = ct.throw(ValueError('bad'))"], [0, "c2 = next(ct)"],
                     [0, "try:"], [4, "ct.throw(KeyError, 'k')"], [0, "except KeyError as e:"], [4, "kerr = repr(e)"],
                     [0, "def stubborn():"], [4, "try:"], [8, "yield 1"], [4, "except GeneratorExit:"], [8, "yield 2"],
                     [0, "sb = stubborn()"], [0, "next(sb)"],
                     [0, "try:"], [4, "sb.close()"], [0, "except RuntimeError as e:"], [4, "ign = str(e)"],
                     [0, "def inner():"], [4, "try:"], [8, "yield 1"], [4, "finally:"], [8, "fin.append('inner')"],
                     [0, "def outer():"], [4, "yield from inner()"],
                     [0, "oo = outer()"], [0, "next(oo)"], [0, "oo.close()"],
                     [0, "srt = sorted(['bb', 'a', 'cc', 'd'], key=len, reverse=True)"],
                     [0, "mx = max([1, 5, 3], key=lambda v: -v)"]], st)
  assert_equal [[2, 7], ["a"], 1, 2, 40], [st["out"], st["seen"], st["q0"], st["q1"], st["q2"]]
  assert_equal [%w[closed inner], "gone"], [st["fin"], st["after"]]
  assert_equal ["ok", "caught bad", "ok", "KeyError('k')"], [st["c0"], st["c1"], st["c2"], st["kerr"]]
  assert_equal "generator ignored GeneratorExit", st["ign"]
  assert_equal [%w[bb cc a d], 1], [st["srt"], st["mx"]]
end

assert "Renpy::Expr hashes objects by __hash__/__eq__ and has exception classes as values" do
  st = {}
  Renpy::Python.run([[0, "class P(object):"], [4, "def __init__(self, x):"], [8, "self.x = x"],
                     [4, "def __eq__(self, o):"], [8, "return isinstance(o, P) and o.x == self.x"],
                     [4, "def __hash__(self):"], [8, "return hash(('P', self.x))"],
                     [0, "class Bare(object):"], [4, "def __eq__(self, o):"], [8, "return True"],
                     [0, "d = {P(1): 'one'}"], [0, "hit = d[P(1)]"], [0, "has = P(1) in d"], [0, "uniq = len(set([P(2), P(2)]))"],
                     [0, "try:"], [4, "bad = {Bare(): 1}"], [0, "except TypeError as e:"], [4, "unhash = str(e)"],
                     [0, "class MyErr(ValueError):"], [4, "pass"],
                     [0, "try:"], [4, "int('x')"], [0, "except Exception as e:"],
                     [4, "info = [isinstance(e, ValueError), isinstance(e, KeyError), type(e).__name__, str(e)]"],
                     [0, "try:"], [4, "raise MyErr('mine')"], [0, "except ValueError as e:"],
                     [4, "mine = [isinstance(e, MyErr), isinstance(e, Exception), type(e) is MyErr, e.args]"],
                     [0, "err = KeyError('k')"]], st)
  assert_equal ["one", true, 1], [st["hit"], st["has"], st["uniq"]]
  assert_equal "unhashable type: 'Bare'", st["unhash"]
  assert_equal [true, false, "ValueError", "invalid literal for int(): 'x'"], st["info"]
  assert_equal [true, true, true, ["mine"]], st["mine"]
  assert_equal [true, true, true, true, false, true],
               Renpy::Expr.value("[type(1) == int, type('') is str, type(None).__name__ == 'NoneType', " \
                                 "issubclass(MyErr, Exception), issubclass(KeyError, ValueError), issubclass(bool, int)]", st)
  assert_equal [true, "KeyError", "<class 'int'>"], Renpy::Expr.value("[isinstance(err, LookupError), err.__class__.__name__, repr(int)]", st)
  assert_equal [true, true], Renpy::Expr.value("[hash(1) == hash(1.0), hash((1, 'a')) == hash((1, 'a'))]", st)
end

assert "Renpy::Expr dumps shared references and cycles once and loads them shared" do
  st = {}
  Renpy::Python.run([[0, "class Node(object):"], [4, "pass"], [0, "a = [1]"], [0, "b = {'x': a, 'y': a}"],
                     [0, "n = Node()"], [0, "n.me = n"], [0, "n.items = a"]], st)
  refs = Renpy::Expr.shared_refs([st["a"], st["b"], st["n"]])
  text = [st["a"], st["b"], st["n"]].map { |v| Renpy::Expr.dump(v, refs) }
  assert_equal ["__ref__(1, [1])", "{'x': __ref__(1), 'y': __ref__(1)}",
                "__ref__(2, __pyobj__('Node', {'me': __ref__(2), 'items': __ref__(1)}))"], text
  memo = {}
  a, b, n = text.map { |t| Renpy::Expr.load(t, st, memo) }
  assert_true b["x"].equal?(a) && b["y"].equal?(a) && n.attrs["me"].equal?(n) && n.attrs["items"].equal?(a)
  assert_true Renpy.slot_var?("n", st["n"])
  # A save from before __ref__ still loads; a dangling reference is logged.
  assert_equal [[1], [1]], Renpy::Expr.load("[[1], [1]]", {})
  assert_nil Renpy::Expr.load("__ref__(3)", {})
  loop = [1]
  loop.push(loop)
  assert_equal "[1, [...]]", Renpy::Expr.repr(loop)
  assert_false Renpy::Python.plain?(loop)
end

assert "Renpy::Python scope and builtin odds: global in nested defs, shared defaults, str and round" do
  st = { "x" => 1 }
  Renpy::Python.run([[0, "def outer():"], [4, "x = 'local'"], [4, "def inner():"], [8, "global x"], [8, "x += 1"],
                     [8, "return x"], [4, "return [inner(), x]"], [0, "got = outer()"],
                     [0, "def add(v, acc=[]):"], [4, "acc.append(v)"], [4, "return acc"],
                     [0, "add(1)"], [0, "shared = add(2)"]], st)
  assert_equal [[2, "local"], 2, [1, 2]], [st["got"], st["x"], st["shared"]]
  assert_equal [["a", "=", "b=c"], ["a=b", "=", "c"], ["abc", "", ""], ["", "", "abc"]],
               Renpy::Expr.value("['a=b=c'.partition('='), 'a=b=c'.rpartition('='), 'abc'.partition('-'), " \
                                 "'abc'.rpartition('-')]", {})
  assert_equal [["a", "b", "", "c"], ["a\n", "b\r\n"], "a       b", "ab  c"],
               Renpy::Expr.value("['a\\nb\\r\\n\\rc'.splitlines(), 'a\\nb\\r\\n'.splitlines(keepends=True), " \
                                 "'a\\tb'.expandtabs(), 'ab\\tc'.expandtabs(4)]", {})
  assert_equal [{ "a" => 1, "b" => 2 }, [["b", 1], ["a", 2]], [3, 4], [3]],
               Renpy::Expr.value("[dict(zip(['a', 'b'], [1, 2])), sorted({'a': 2, 'b': 1}.items(), key=lambda kv: kv[1]), " \
                                 "max([1, 2], [3, 4]), min([1, 2], [3], key=len)]", {})
  assert_equal [0, 2, 2, 2.67, 0.12, 1200, 1400, 1200.0, -2],
               Renpy::Expr.value("[round(0.5), round(1.5), round(2.5), round(2.675, 2), round(0.125, 2), " \
                                 "round(1250, -2), round(1350, -2), round(1250.0, -2), round(-2.5)]", {})
end

assert "Renpy::Python runs classes with methods, inheritance and super" do
  st = {}
  Renpy::Python.run([[0, "class Bag(object):"], [4, "cap = 2"], [4, "def __init__(self, owner, *items):"],
                     [8, "self.owner = owner"], [8, "self.items = list(items)"],
                     [4, "def add(self, x):"], [8, "if len(self.items) < Bag.cap:"], [12, "self.items.append(x)"],
                     [4, "def __str__(self):"], [8, "return self.owner + ':' + ','.join(self.items)"],
                     [0, "class Big(Bag):"], [4, "cap = 3"],
                     [4, "def __init__(self):"], [8, "super().__init__('big')"],
                     [0, "b = Bag('e', 'map')"], [0, "b.add('key')"], [0, "b.add('x')"],
                     [0, "g = Big()"], [0, "g.n = 1"], [0, "g.n += 1"]], st)
  assert_equal "e:map,key", Renpy.interpolate("[b]", st)
  assert_equal [2, "big", 3], Renpy::Expr.value("[g.n, g.owner, g.cap]", st)
  assert_equal [true, false], Renpy::Expr.value("[isinstance(g, Bag), isinstance(b, Big)]", st)
  assert_nil Renpy::Expr.value("b.missing", st)
  assert_true Renpy.slot_var?("b", st["b"])
  text = Renpy::Expr.dump([st["b"]])
  assert_equal "[__pyobj__('Bag', {'owner': 'e', 'items': ['map', 'key']})]", text
  back = Renpy::Expr.load(text, { "Bag" => st["Bag"] })[0]
  assert_equal ["Bag", "e:map,key"], [back.cls.name, Renpy::Expr.to_str(back)]
  assert_nil Renpy::Expr.load(text, {})[0]
  memo = {}
  snap = Renpy::Python.snapshot([st["b"], st["b"]], memo)
  assert_true snap[0].equal?(snap[1]) && !snap[0].equal?(st["b"])
  st["b"].attrs["items"].push("later")
  assert_equal ["map", "key"], snap[0].attrs["items"]
end

assert "Renpy::Expr formats with str.format, % and f-strings" do
  st = { "x" => 3, "y" => 2.345, "n" => "eve", "l" => [1, 2, 3, 4, 5] }
  assert_equal ["1 and b", "aba", "hi!"],
               Renpy::Expr.value("['{} and {}'.format(1, 'b'), '{0}{1}{0}'.format('a', 'b'), '{name}!'.format(name='hi')]", st)
  assert_equal ["2.35", "   ab|", "-0042", "1,234,567", "ff 0xff", "25.6%"],
               Renpy::Expr.value("['{:.2f}'.format(2.345001), '{:>5}|'.format('ab'), '{:05d}'.format(-42), " \
                                 "'{:,}'.format(1234567), '{:x} {:#x}'.format(255, 255), '{:.1%}'.format(0.256)]", st)
  assert_equal ["3", "eve 3", "3.50", "    a|b    |", "007%", "[1, 2]"],
               Renpy::Expr.value("['%d' % x, '%s %s' % (n, x), '%.2f' % 3.5, '%5s|%-5s|' % ('a', 'b'), " \
                                 "'%03d%%' % 7, '%s' % [1, 2]]", st)
  assert_equal "3 and 2.3, 'eve', {x}", Renpy::Expr.value("f\"{x} and {y:.1f}, {n!r}, {{x}}\"", st)
  assert_equal "x=  3", Renpy.interpolate("x=[x:>3]", st)
end

assert "Renpy::Expr reads step slices and more str, list and dict methods" do
  st = { "l" => [1, 2, 3, 4, 5], "d" => { "a" => 1 } }
  assert_equal [[5, 4, 3, 2, 1], [2, 4], "olleh", [5, 3]],
               Renpy::Expr.value("[l[::-1], l[1:4:2], 'hello'[::-1], l[-1:0:-2]]", st)
  assert_equal ["hi", 1, 3, 3, "Hello World", "Hello", "00042", true, true],
               Renpy::Expr.value("['xxhixx'.strip('x'), 'banana'.find('an'), 'banana'.rfind('an'), " \
                                 "'banana'.count('a'), 'hello world'.title(), 'hELLO'.capitalize(), '42'.zfill(5), " \
                                 "'abc'.startswith(('x', 'a')), 'abc'.endswith('c')]", st)
  assert_equal [[3, 1], [-4, 1], "A", 65, "0xff", "-0x1", "0b101"],
               Renpy::Expr.value("[divmod(7, 2), divmod(-7, 2), chr(65), ord('A'), hex(255), hex(-1), bin(5)]", st)
  Renpy::Python.run([[0, "d.update({'b': 2}, c=3)"], [0, "s = d.setdefault('e', 5)"], [0, "p = d.pop('a')"],
                     [0, "l.insert(0, 9); l.reverse(); l.remove(9)"], [0, "n = l.index(3) + l.count(1)"]], st)
  assert_equal [{ "b" => 2, "c" => 3, "e" => 5 }, 5, 1, [5, 4, 3, 2, 1], 3],
               [st["d"], st["s"], st["p"], st["l"], st["n"]]
end

assert "Renpy::Python runs dunder methods and property setters" do
  st = {}
  Renpy::Python.run([[0, "class V(object):"], [4, "def __init__(self, n): self.n = n"],
                     [4, "def __eq__(self, o): return isinstance(o, V) and self.n == o.n"],
                     [4, "def __lt__(self, o): return self.n < o.n"],
                     [4, "def __add__(self, o): return V(self.n + o.n)"],
                     [4, "def __bool__(self): return self.n != 0"],
                     [4, "def __call__(self, k): return self.n * k"],
                     [4, "def __contains__(self, k): return k == self.n"],
                     [4, "def __iter__(self): return list(range(self.n))"],
                     [4, "def __getitem__(self, k): return k * 10"],
                     [4, "@property"], [4, "def half(self): return self.n // 2"],
                     [4, "@half.setter"], [4, "def half(self, v): self.n = v * 2"],
                     [0, "a = V(2); c = V(5)"],
                     [0, "r = [a == V(2), a != c, a < c, c > a, [v.n for v in sorted([c, a])], (a + c).n]"],
                     [0, "r += [bool(V(0)), c(3), 5 in c, list(a), a[4]]"],
                     [0, "a.half = 4"]], st)
  assert_equal [true, true, true, true, [2, 5], 7, false, 15, true, [0, 1], 40], st["r"]
  assert_equal 8, st["a"].attrs["n"]
end

assert "Renpy::Python runs del, assert, nonlocal, with and one-line bodies" do
  st = {}
  Renpy::Python.run([[0, "x = 1; y = [1, 2, 3]; d = {'a': 1, 'b': 2}"], [0, "del x, y[0], d['a']"],
                     [0, "z = [0, 1, 2, 3, 4, 5]"], [0, "del z[::2]"],
                     [0, "def outer():"], [4, "n = 0"], [4, "def inc():"], [8, "nonlocal n"], [8, "n += 1"],
                     [4, "inc(); inc()"], [4, "return n"], [0, "nl = outer()"],
                     [0, "try:"], [4, "assert False, 'boom'"], [0, "except AssertionError as e: am = str(e)"],
                     [0, "try: q = 1 / 0"], [0, "except ZeroDivisionError as e: ea = e.args"],
                     [0, "class Ctx:"], [4, "def __enter__(self): return 42"],
                     [4, "def __exit__(self, t, v, tb): return True"],
                     [0, "with Ctx() as got:"], [4, "inside = got"],
                     [0, "if not nl: neg = 1"], [0, "else: neg = 0"]], st)
  assert_false st.key?("x")
  assert_equal [[2, 3], { "b" => 2 }, [1, 3, 5], 2, "boom", ["division by zero"], 42, 0],
               [st["y"], st["d"], st["z"], st["nl"], st["am"], st["ea"], st["inside"], st["neg"]]
end

assert "Renpy::Expr reads lambdas, comprehensions and conditional expressions" do
  st = { "l" => [3, 1, 2] }
  assert_equal [9, 1], Renpy::Expr.value("[x * x for x in l if x != 2]", st)
  assert_equal({ 3 => 1 }, Renpy::Expr.value("{k: 1 for k in l if k > 2}", st))
  assert_equal 6, Renpy::Expr.value("sum(x for x in l)", st)
  assert_equal [3, 2, 1], Renpy::Expr.value("sorted(l, key=lambda v: -v)", st)
  assert_equal "big", Renpy::Expr.value("'big' if max(l) > 2 else 'small'", st)
  assert_equal [true, false], Renpy::Expr.value("[any(l), all([1, 0])]", st)
  assert_equal [[3, "a"]], Renpy::Expr.value("list(zip(l, 'a'))", st)
  assert_equal 1024, Renpy::Expr.value("2 ** 10", st)
end

assert "Renpy::Python runs try/except/finally, raise and loop else" do
  st = {}
  Renpy::Python.run([[0, "try:"], [4, "v = {}['k']"], [0, "except (KeyError, IndexError) as e:"], [4, "v = str(e)"],
                     [0, "finally:"], [4, "f = 1"],
                     [0, "def chk(n):"], [4, "if n < 0:"], [8, "raise ValueError('neg')"], [4, "return n"],
                     [0, "try:"], [4, "chk(-1)"], [0, "except ValueError as e:"], [4, "w = str(e)"],
                     [0, "for i in range(2):"], [4, "pass"], [0, "else:"], [4, "fe = i"],
                     [0, "a = b = 0"], [0, "l = [0, 1, 2]"], [0, "l[0:2] = [5]"]], st)
  assert_equal ["'k'", 1, "neg", 1, 0, 0, [5, 2]], [st["v"], st["f"], st["w"], st["fe"], st["a"], st["b"], st["l"]]
end

assert "Renpy.interpolate substitutes [var] before text tags" do
  st = { "name" => "Eve", "n" => 2 }
  assert_equal "Hi Eve, 2!", Renpy.interpolate("Hi [name], [n]!", st)
  assert_equal "[name]", Renpy.interpolate("[[name]", st)
  assert_equal "EVE", Renpy.interpolate("[name!u]", st)
  assert_equal "x[name]", Renpy.expand_text(Renpy.interpolate("x\\[name]", st))[0][0]
end

assert "Renpy.interpolate reads whole expressions, flags and format specs" do
  st = { "facts" => [1, "two", 2.5], "d" => { "k" => "v", "a:b" => "c" }, "name" => "eve", "s" => "{b}", "t" => "[name]" }
  assert_equal "2.5", Renpy.interpolate("[facts[-1]]", st)
  assert_equal "v c", Renpy.interpolate("[d['k']] [d['a:b']]", st)
  assert_equal "Eve EVE eve", Renpy.interpolate("[name!c] [name!u] [name!t]", st)
  assert_equal "{{b}", Renpy.interpolate("[s!q]", st)
  assert_equal "eve", Renpy.interpolate("[t!i]", st)
  assert_equal "2.50|  'eve'", Renpy.interpolate("[facts[2]:.2f]|[name!r:>7]", st)
  assert_equal "True", Renpy.interpolate("[len(facts) != 2]", st)
  assert_equal "name='eve'", Renpy.interpolate("[name=]", st)
end

assert "Renpy.say_attributes takes an expression speaker" do
  assert_equal ["store.e", "hi", nil], Renpy.say_attributes('store.e "hi"')
  assert_equal ["cast[0]", "hi", [["happy"], [], nil]], Renpy.say_attributes('cast[0] happy "hi"')
  assert_equal ["e.copy()", "hi", [[], ["sad"], "dissolve"]], Renpy.say_attributes('e.copy() @ sad "hi" with dissolve')
  assert_equal ["d['a b']", "hi", nil], Renpy.say_attributes("d['a b'] \"hi\"")
  assert_nil Renpy.say_attributes('show eileen "x"')
  assert_nil Renpy.say_attributes('call f("x")')
  assert_true Renpy.expr_who?("cast[0]")
  assert_false Renpy.expr_who?("e")
  assert_false Renpy.expr_who?('"Name"')
end

assert "Renpy.ctc_of and menu_action_call" do
  assert_equal [:image, "arrow"], Renpy.ctc_of('"arrow"')
  assert_equal [:text, "a, b"], Renpy.ctc_of('Text("a, b", size=10)')
  assert_nil Renpy.ctc_of("None")
  assert_equal ["Quit", ["confirm=True"]], Renpy.menu_action_call("renpy.run(Quit(confirm=True))")
  assert_equal ["MainMenu", []], Renpy.menu_action_call("MainMenu()()")
  assert_nil Renpy.menu_action_call("renpy.full_restart()")
end

# ---- Archive ----------------------------------------------------------------
# The unpickler is pure (bytes in, value out), so it is testable without zlib;
# the full header + index + member read is covered by
# scripts/renpy/testbed_check.rb over a genuine fixture archive.

assert "Renpy::Unpickler reads a dict of lists of tuples" do
  # PROTO 4, EMPTY_DICT, MEMOIZE, MARK, SHORT_BINUNICODE "a", EMPTY_LIST,
  # MEMOIZE, BININT1 7, BININT2 256, SHORT_BINBYTES "x", TUPLE3, MEMOIZE,
  # APPEND, SETITEMS, STOP
  blob = ("\x80\x04" "\x7d\x94" "\x28" "\x8c\x01a" "\x5d\x94" "\x4b\x07" \
          "\x4d\x00\x01" "\x43\x01x" "\x87\x94" "\x61" "\x75" "\x2e").b
  v = Renpy::Unpickler.new(blob).run
  assert_equal({ "a" => [[7, 256, "x"]] }, v)
end

assert "Renpy::Unpickler refuses unknown opcodes" do
  assert_raise(Renpy::Error) { Renpy::Unpickler.new("\x80\x04\xff".b).run }
end

assert "Renpy::Unpickler stops a truncated stream" do
  assert_raise(Renpy::Error) { Renpy::Unpickler.new("\x80\x04\x8c\x05ab".b).run }
end

assert "Renpy::Archive refuses non-RPA files" do
  assert_raise(Renpy::Error) { Renpy::Archive.new(__FILE__) }
end

assert "Renpy::Unpickler reads signed and long integers without bignums" do
  # BININT -2, LONG1 0xff (-1), LONG1 0x00 0x80 (-32768), LONG1 5 bytes (raw)
  blob = ("\x80\x02" "\x28" "\x4a\xfe\xff\xff\xff" "\x8a\x01\xff" "\x8a\x02\x00\x80" \
          "\x8a\x05\xef\xbe\xad\xde\x00" "\x74" "\x2e").b
  v = Renpy::Unpickler.new(blob).run
  assert_equal [-2, -1, -32768, true], [v[0], v[1], v[2], v[3].is_a?(Renpy::PyObject)]
  assert_equal "builtins.int", v[3].cls
end

assert "Renpy::Unpickler rebuilds objects as data and maps containers" do
  # GLOBAL renpy.ast Say, EMPTY_TUPLE, NEWOBJ, EMPTY_DICT, "what"="hi",
  # BUILD; then REDUCE builtins.set(["a"]) -- a list, never a call.
  blob = ("\x80\x02" "\x28" "\x63renpy.ast\nSay\n" "\x29\x81" "\x7d\x8c\x04what\x8c\x02hi\x73" "\x62" \
          "\x63builtins\nset\n" "\x5d\x8c\x01a\x61\x85\x52" "\x74" "\x2e").b
  say, set = Renpy::Unpickler.new(blob).run
  assert_equal ["renpy.ast.Say", "Say", "hi"], [say.cls, say.short, say["what"]]
  assert_equal ["a"], set
end

assert "Renpy::Unpickler keeps a non-dict BUILD state whole" do
  # PyCode-style tuple state (1, "x = 1").
  blob = ("\x80\x02" "\x63renpy.ast\nPyCode\n" "\x29\x81" "\x4b\x01\x8c\x05x = 1\x86" "\x62" "\x2e").b
  code = Renpy::Unpickler.new(blob).run
  assert_equal [1, "x = 1"], code.state
end

assert "Renpy::Unpickler refuses an unset memo slot" do
  assert_raise(Renpy::Error) { Renpy::Unpickler.new("\x80\x02\x68\x05\x2e".b).run }
end

# ---- Compiled (.rpyc) --------------------------------------------------------
# A protocol-4 pickle of (data, [Label start: Say, Menu, Return]) in Ren'Py 8's
# cslot state shape, as scripts/renpy/gen_rpyc_fixture.rb writes it.
RPYC_TEST_AST = (
  "\x80\x04\x95\xf1\x01\x00\x00\x00\x00\x00\x00\x7d\x5d\x8c\x09\x72" \
  "\x65\x6e\x70\x79\x2e\x61\x73\x74\x94\x8c\x05\x4c\x61\x62\x65\x6c" \
  "\x93\x29\x81\x4e\x7d\x28\x8c\x08\x66\x69\x6c\x65\x6e\x61\x6d\x65" \
  "\x94\x8c\x0f\x67\x61\x6d\x65\x2f\x73\x63\x72\x69\x70\x74\x2e\x72" \
  "\x70\x79\x94\x8c\x0a\x6c\x69\x6e\x65\x6e\x75\x6d\x62\x65\x72\x94" \
  "\x4b\x01\x8c\x0a\x63\x6f\x6c\x5f\x6f\x66\x66\x73\x65\x74\x94\x4b" \
  "\x00\x8c\x04\x6e\x65\x78\x74\x94\x4e\x8c\x05\x5f\x6e\x61\x6d\x65" \
  "\x8c\x05\x73\x74\x61\x72\x74\x8c\x05\x62\x6c\x6f\x63\x6b\x5d\x28" \
  "\x68\x00\x8c\x03\x53\x61\x79\x93\x94\x29\x81\x4e\x7d\x28\x68\x01" \
  "\x68\x02\x68\x03\x4b\x02\x68\x04\x4b\x00\x68\x05\x4e\x8c\x03\x77" \
  "\x68\x6f\x94\x8c\x01\x65\x8c\x04\x77\x68\x61\x74\x94\x8c\x02\x68" \
  "\x69\x8c\x05\x77\x69\x74\x68\x5f\x94\x4e\x8c\x0a\x61\x74\x74\x72" \
  "\x69\x62\x75\x74\x65\x73\x94\x4e\x75\x86\x62\x68\x00\x8c\x04\x4d" \
  "\x65\x6e\x75\x93\x29\x81\x4e\x7d\x28\x68\x01\x68\x02\x68\x03\x4b" \
  "\x03\x68\x04\x4b\x00\x68\x05\x4e\x8c\x05\x69\x74\x65\x6d\x73\x5d" \
  "\x28\x8c\x01\x61\x8c\x04\x54\x72\x75\x65\x5d\x68\x00\x8c\x04\x4a" \
  "\x75\x6d\x70\x93\x29\x81\x4e\x7d\x28\x68\x01\x68\x02\x68\x03\x4b" \
  "\x04\x68\x04\x4b\x00\x68\x05\x4e\x8c\x06\x74\x61\x72\x67\x65\x74" \
  "\x8c\x01\x78\x8c\x0a\x65\x78\x70\x72\x65\x73\x73\x69\x6f\x6e\x94" \
  "\x89\x8c\x0c\x67\x6c\x6f\x62\x61\x6c\x5f\x6c\x61\x62\x65\x6c\x8c" \
  "\x00\x75\x86\x62\x61\x87\x8c\x01\x62\x8c\x10\x72\x65\x6e\x70\x79" \
  "\x2e\x61\x73\x74\x73\x75\x70\x70\x6f\x72\x74\x8c\x06\x50\x79\x45" \
  "\x78\x70\x72\x93\x8c\x01\x66\x68\x02\x4b\x01\x87\x81\x5d\x68\x06" \
  "\x29\x81\x4e\x7d\x28\x68\x01\x68\x02\x68\x03\x4b\x06\x68\x04\x4b" \
  "\x00\x68\x05\x4e\x68\x07\x4e\x68\x08\x8c\x02\x62\x21\x68\x09\x4e" \
  "\x68\x0a\x4e\x75\x86\x62\x61\x87\x65\x8c\x03\x73\x65\x74\x4e\x68" \
  "\x09\x4e\x8c\x0b\x68\x61\x73\x5f\x63\x61\x70\x74\x69\x6f\x6e\x89" \
  "\x8c\x09\x61\x72\x67\x75\x6d\x65\x6e\x74\x73\x4e\x8c\x0e\x69\x74" \
  "\x65\x6d\x5f\x61\x72\x67\x75\x6d\x65\x6e\x74\x73\x4e\x75\x86\x62" \
  "\x68\x00\x8c\x06\x52\x65\x74\x75\x72\x6e\x93\x29\x81\x4e\x7d\x28" \
  "\x68\x01\x68\x02\x68\x03\x4b\x07\x68\x04\x4b\x00\x68\x05\x4e\x68" \
  "\x0b\x4e\x75\x86\x62\x65\x75\x86\x62\x61\x86\x2e").b

def rpyc_node(cls, attrs)
  n = Renpy::PyObject.new("renpy.ast.#{cls}", [])
  attrs.each { |k, v| n.attrs[k] = v }
  n
end

assert "Renpy::Compiled translates a pickled label, say and menu" do
  pair = Renpy::Unpickler.new(RPYC_TEST_AST).run
  sc = Renpy::Compiled.new(pair[1], "t.rpyc")
  got = sc.stmts.map { |s| [s.kind, s.indent, s.text, s.who] }
  want = [[:label, 0, "start", nil], [:say, 4, "hi", "e"], [:menu, 4, nil, nil],
          [:choice, 8, "a", nil], [:jump, 12, "x", nil], [:choice, 8, "b", "f"],
          [:say, 12, "b!", nil], [:return, 4, nil, nil]]
  assert_equal want, got
  assert_equal 0, sc.labels["start"]
  assert_equal 2, sc.stmts[1].line_no
end

assert "Renpy::Compiled unwraps init statements and splits python" do
  code = Renpy::PyObject.new("renpy.ast.PyCode", [])
  code.state = [1, "a = 1\nb = 2"]
  one = Renpy::PyObject.new("renpy.ast.PyCode", [])
  one.state = [1, "c = 3"]
  expr = Renpy::PyObject.new("renpy.ast.PyCode", [])
  expr.state = [1, Renpy::PyObject.new("renpy.astsupport.PyExpr", ["Character('E')", "f", 1])]
  nodes = [
    rpyc_node("Init", "priority" => 0, "block" => [rpyc_node("Define", "varname" => "e", "store" => "store", "code" => expr)]),
    rpyc_node("Init", "priority" => -1, "block" => [rpyc_node("Python", "code" => code)]),
    rpyc_node("Python", "code" => one),
    rpyc_node("Init", "priority" => 0, "block" => [rpyc_node("Pass", {}), rpyc_node("Pass", {})])
  ]
  sc = Renpy::Compiled.new(nodes)
  got = sc.stmts.map { |s| [s.kind, s.indent, s.text] }
  want = [[:define, 0, "e"], [:python_line, 0, "init -1 python:"], [:python_line, 4, "a = 1"],
          [:python_line, 4, "b = 2"], [:assign, 0, "c"], [:init_begin, 0, "init:"]]
  assert_equal want, got
  assert_equal "Character('E')", sc.defines["e"]
end

assert "Renpy::Compiled maps user statements, with and if like the .rpy parser" do
  nodes = [
    rpyc_node("UserStatement", "line" => "window show"),
    rpyc_node("UserStatement", "line" => "call screen pick"),
    rpyc_node("With", "expr" => "None", "paired" => "fade"),
    rpyc_node("Show", "imspec" => [["eileen", "happy"], nil, "e", ["right"], nil, nil, []]),
    rpyc_node("With", "expr" => "fade", "paired" => nil),
    rpyc_node("If", "entries" => [["x", [rpyc_node("Return", {})]], ["True", [rpyc_node("Pass", {})]]]),
    rpyc_node("Screen", {}),
    rpyc_node("With", "expr" => "dissolve", "paired" => nil),
    # The Return Ren'Py's parser appends to every file.
    rpyc_node("Return", {})
  ]
  sc = Renpy::Compiled.new(nodes)
  got = sc.stmts.map { |s| [s.kind, s.indent, s.text] }
  want = [[:window, 0, "show"], [:call_screen, 0, "pick"], [:show, 0, "eileen happy as e at right with fade"],
          [:if, 0, "x"], [:return, 4, nil], [:else, 0, nil],
          [:unknown, 0, "renpy.ast.Screen statement"], [:with, 0, "dissolve"]]
  assert_equal want, got
  assert_equal 1, sc.unknowns.size
end

assert "Renpy::Compiled.slot1 reads the RPC2 table and passes legacy files" do
  body = "ZZ"
  table = [1, 46, 2, 0, 0, 0, 0, 0, 0].map { |w| [w & 0xff, (w >> 8) & 0xff, 0, 0].map(&:chr).join }.join
  file = "RENPY RPC2" + table + body
  assert_equal "ZZ", Renpy::Compiled.slot1(file, "t")
  assert_equal "raw", Renpy::Compiled.slot1("raw", "t")
  assert_raise(Renpy::Error) { Renpy::Compiled.slot1("RENPY RPC2" + "\0" * 12, "t") }
end

# ---- Layout -----------------------------------------------------------------

assert "Renpy.place puts the built-in transforms on screen" do
  assert_equal [628, 688], Renpy.place("default", 24, 32, 1280, 720)
  assert_equal [628, 688], Renpy.place("center", 24, 32, 1280, 720)
  assert_equal [0, 688], Renpy.place("left", 24, 32, 1280, 720)
  assert_equal [1256, 688], Renpy.place("right", 24, 32, 1280, 720)
  assert_equal [628, 344], Renpy.place("truecenter", 24, 32, 1280, 720)
  assert_equal [628, 0], Renpy.place("top", 24, 32, 1280, 720)
  assert_equal [0, 0], Renpy.place("topleft", 24, 32, 1280, 720)
  assert_equal [1256, 0], Renpy.place("topright", 24, 32, 1280, 720)
  assert_equal [-24, 688], Renpy.place("offscreenleft", 24, 32, 1280, 720)
  assert_equal [1280, 688], Renpy.place("offscreenright", 24, 32, 1280, 720)
  assert_nil Renpy.place("sideways", 24, 32, 1280, 720)
end

assert "Renpy.show_at reads the at clause" do
  assert_equal [], Renpy.show_at("eileen happy")
  assert_equal ["left"], Renpy.show_at("eileen happy at left")
  assert_equal ["left", "Position(xalign=0.3, yalign=1)"],
               Renpy.show_at("eileen at left, Position(xalign=0.3, yalign=1) with dissolve")
end

assert "Renpy.transition_spec reads Dissolve and Fade" do
  assert_equal({ kind: "dissolve", frames: 30 }, Renpy.transition_spec("dissolve"))
  assert_equal({ kind: "dissolve", frames: 60 }, Renpy.transition_spec("Dissolve(1.0)"))
  assert_equal({ kind: "fade", out: 30, hold: 0, in: 30, color: "#000" }, Renpy.transition_spec("fade"))
  assert_equal({ kind: "fade", out: 30, hold: 60, in: 15, color: "#fff" },
               Renpy.transition_spec('Fade(0.5, 1, 0.25, color="#fff")'))
  assert_equal({ kind: "none" }, Renpy.transition_spec("None"))
  assert_nil Renpy.transition_spec("swirl")
  assert_nil Renpy.transition_spec("Dissolve(t)")
  assert_equal "dissolve", Renpy.with_clause("bg room with dissolve")
  assert_nil Renpy.with_clause("eileen happy at left")
end

assert "Renpy.transition_spec reads moves, wipes, slides and punches" do
  assert_equal({ kind: "move", frames: 30, warp: "ease", enter: "right", leave: nil, enter_warp: "easein" },
               Renpy.transition_spec("easeinright"))
  assert_equal({ kind: "move", frames: 15, warp: "linear", enter: nil, leave: "top" },
               Renpy.transition_spec("MoveTransition(0.25, leave=offscreentop)"))
  assert_equal({ kind: "crop", frames: 60, mode: "slideawaydown" }, Renpy.transition_spec("slideawaydown"))
  assert_equal({ kind: "crop", frames: 30, mode: "pushleft" }, Renpy.transition_spec('PushMove(0.5, "pushleft")'))
  assert_equal({ kind: "punch", frames: 17, axis: "x" }, Renpy.transition_spec("hpunch"))
  assert_equal({ kind: "pixellate", frames: 30, steps: 4 }, Renpy.transition_spec("Pixellate(0.5, 4)"))
  assert_nil Renpy.transition_spec('CropMove(1.0, "spin")')
  assert_equal [[0, 0, 0, 0, 100, 30], nil], Renpy.crop_frame("wipeup", 0.25, 100, 40)
  assert_equal [-20, 5], Renpy.offscreen("left", [7, 5], 20, 10, 100, 40)
  # There and back within the 0.1s period (bounce halves each way).
  assert_equal [10, -10, 10], [0, 3, 6].map { |f| Renpy.punch_offset(f) }
end

assert "Renpy pixellate, compose and multiple transitions" do
  assert_equal [false, 2], Renpy.pixellate_block(0, 30, 3)
  assert_equal [false, 8], Renpy.pixellate_block(14, 30, 3)
  assert_equal [true, 8], Renpy.pixellate_block(15, 30, 3)
  assert_equal [true, 2], Renpy.pixellate_block(29, 30, 3)
  defs = { "slow" => "Dissolve(1.0)" }
  multi = Renpy.transition_spec('MultipleTransition([False, slow, "black", pixellate, True])', defs)
  assert_equal "multiple", multi[:kind]
  assert_equal 120, multi[:frames]
  assert_equal ['"black"', "True"], multi[:phases].map { |ph| ph[1] }
  cmp = Renpy.transition_spec("ComposeTransition(slow, before=moveoutleft, after=moveinright)", defs)
  assert_equal "compose", cmp[:kind]
  assert_equal({ kind: "move", frames: 30, warp: "linear", enter: "right", leave: "left" }, Renpy.compose_move(cmp))
  assert_equal 0.0, Renpy.compose_old_weight(cmp, 10)
  assert_equal({ kind: "imagedissolve", frames: 30, mask: '"m.png"', ramp: 8, reverse: false },
               Renpy.transition_spec('ImageDissolve("m.png", 0.5)'))
  assert_equal ["with_statement", "None", nil], Renpy.transition_call("renpy.with_statement(None)")
  assert_equal({ kind: "dissolve", frames: 30, rect: [10, 20, 300, 200] },
               Renpy.transition_spec("SubTransition((10, 20, 300, 200), Dissolve(0.5))"))
  assert_equal "SubTransition: runs on the whole screen", Renpy.transition_spec("SubTransition((0, 0, 9, 9), wipeleft)")[:approx]
  assert_equal ["transition", "fade", "master"], Renpy.transition_call("renpy.transition(fade, layer='master')")
  assert_equal [50, 0, 50, 0, 50, 40], Renpy.clip_old([0, 0, 0, 0, 100, 40], -50, 0, 100, 40)
end

# ---- ATL ----------------------------------------------------------------------

assert "Renpy::Script reads transform and show ATL blocks" do
  src = "transform slide:\n    left\n    linear 1.0 xalign 1.0\n    repeat\n" \
        "label start:\n    show e:\n        alpha 0.5\n    \"hi\"\n"
  sc = Renpy::Script.parse(src, "t.rpy")
  assert_equal [:transform, :label, :show, :say], sc.stmts.map(&:kind)
  assert_equal [[:inherit, "left"],
                [:interp, "linear", 1.0, [["xpos", 1.0], ["xanchor", 1.0]], "linear 1.0 xalign 1.0"],
                [:repeat, nil, 0]], sc.transforms["slide"]
  assert_equal "e", sc.stmts[2].text
  assert_equal [[:set, [["alpha", 0.5]]]], sc.transforms[sc.stmts[2].who]
end

assert "Renpy::ATL.parse_line reads the statement subset" do
  assert_equal [:pause, 0.5], Renpy::ATL.parse_line("0.5")
  assert_equal [:pause, 2.0], Renpy::ATL.parse_line("pause 2")
  assert_equal [:repeat, 3], Renpy::ATL.parse_line("repeat 3")
  assert_equal [:set, [["xpos", 10], ["ypos", 0.5]]], Renpy::ATL.parse_line("pos (10, 0.5)")
  assert_equal [:set, [["xpos", 0.0], ["xanchor", 0.0], ["ypos", 1.0], ["yanchor", 1.0]]],
               Renpy::ATL.parse_line("align (0.0, 1.0)")
  assert_equal [:set, [["rotate", 45]]], Renpy::ATL.parse_line("rotate 45")
  assert_nil Renpy::ATL.parse_line("mystery 3")
  assert_equal [:set, [["blur", 4]]], Renpy::ATL.parse_line("blur 4")
  assert_nil Renpy::ATL.parse_line("linear xpos 1")
  assert_equal [:child, "vfx/fx-rain-bg1.png"],
               Renpy::ATL.parse_line('"vfx/fx-rain-bg1.png" with rain_trans')
  assert_equal [:child, "x.png"], Renpy::ATL.parse_line('"x.png"')
end

assert "Renpy::ATL.parse_line accepts inline placement keywords" do
  tc = [["xpos", 0.5], ["xanchor", 0.5], ["ypos", 0.5], ["yanchor", 0.5]]
  assert_equal [:set, tc + [["alpha", 0.5]]], Renpy::ATL.parse_line("truecenter alpha 0.5")
  assert_equal [:interp, "easein", 0.5, tc + [["alpha", 1.0]], "easein 0.5 truecenter alpha 1.0"],
               Renpy::ATL.parse_line("easein 0.5 truecenter alpha 1.0")
  c = [["xpos", 0.5], ["xanchor", 0.5], ["ypos", 1.0], ["yanchor", 1.0]]
  assert_equal [:interp, "ease", 0.5, c, "ease 0.5 center"],
               Renpy::ATL.parse_line("ease 0.5 center")
end

assert "Renpy::ATL.parse_line reads the compiled warp prefix" do
  assert_equal [:interp, "acdc_warp", 0.5, [["xpos", 0.5], ["xanchor", 0.5]],
                "warp acdc_warp 0.5 xalign 0.5"],
               Renpy::ATL.parse_line("warp acdc_warp 0.5 xalign 0.5")
end

assert "Renpy::ATL steps linear and eased moves by frame time" do
  ins = [[:inherit, "left"], [:interp, "linear", 1.0, [["xpos", 1.0], ["xanchor", 1.0]], "linear 1.0 xalign 1.0"],
         [:interp, "ease", 1.0, [["alpha", 0.0]], "ease 1.0 alpha 0.0"]]
  pl = Renpy::ATL.new(Renpy::ATL.expand(ins, {}), "e t", 1280, 720, 24, 32).advance(0.0)
  assert_equal [0, 688, 255, 1.0], pl.sprite[0, 4]
  pl.advance(0.5)
  assert_equal [628, 688, 255, 1.0], pl.sprite[0, 4]
  pl.advance(0.75)
  assert_equal 1256, pl.sprite[0]
  assert_equal 218, pl.sprite[2]
  assert_false pl.done?
  pl.advance(1.0)
  assert_true pl.done?
  assert_equal [1256, 688, 0, 1.0], pl.sprite[0, 4]
end

assert "Renpy::ATL scales each axis and flips on a negative xzoom / yzoom" do
  assert_equal [:set, [["xzoom", -1], ["yzoom", 0.5]]], Renpy::ATL.parse_line("xzoom -1 yzoom 0.5")
  assert_equal [:set, [["xoffset", 4], ["yoffset", -2]]], Renpy::ATL.parse_line("offset (4, -2)")
  assert_equal [:delay, [:var, "d"]], Renpy::ATL.parse_line("delay d", ["d"])
  assert_equal [:pass], Renpy::ATL.parse_line("events False")
  pl = Renpy::ATL.new([[:set, [["xpos", 100], ["ypos", 200], ["xanchor", 0.0], ["yanchor", 0.0], ["xzoom", -2], ["yzoom", 0.5]]]],
                      "e", 1280, 720, 40, 60).advance(0.0)
  assert_equal [2.0, 0.5, true], [pl.zoom_x, pl.zoom_y, pl.mirror?]
  assert_equal [100, 200], pl.sprite[0, 2]
  assert_nil pl.sprite[4]
  up = Renpy::ATL.new([[:set, [["yzoom", -1]]]], "e", 1280, 720, 40, 60).advance(0.0)
  assert_equal [180.0, true], [up.sprite[4], up.mirror?]
end

assert "Renpy::ATL places by angle and radius around a point" do
  assert_equal [:set, [["xaround", 640], ["yaround", 360], ["angle", 0], ["radius", 100]]],
               Renpy::ATL.parse_line("around (640, 360) angle 0 radius 100")
  ins = [[:set, [["xanchor", 0], ["yanchor", 0], ["xaround", 640], ["yaround", 360], ["angle", 0], ["radius", 100]]],
         [:interp, "linear", 1.0, [["angle", 90]], "linear 1.0 angle 90"]]
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 0, 0).advance(0.0)
  assert_equal [640, 260], pl.sprite[0, 2]
  pl.advance(0.5)
  assert_equal [711, 289], pl.sprite[0, 2]
  pl.advance(0.5)
  assert_equal [740, 360], pl.sprite[0, 2]
  # A position set outright ends the polar hold; the next angle reads it back.
  back = Renpy::ATL.new([[:set, [["xanchor", 0], ["yanchor", 0], ["xpos", 100], ["ypos", 0]]], [:set, [["radius", 50]]]],
                        "e", 1280, 720, 0, 0).advance(0.0)
  assert_equal [50, 0], back.sprite[0, 2]
end

assert "Renpy::ATL moves in circles" do
  assert_equal [:interp, "linear", 2.0, [["xpos", 5]], "linear 2.0 xpos 5 clockwise circles 3", [], ["clockwise", 3]],
               Renpy::ATL.parse_line("linear 2.0 xpos 5 clockwise circles 3")
  assert_nil Renpy::ATL.parse_line("linear 2.0 clockwise circles")
  # The places Ren'Py 8.5.2 gives at a tenth of a second.
  at = lambda do |lines, times|
    instrs, bad = Renpy::ATL.parse(lines.each_with_index.map { |l, i| [i + 1, 4, l] })
    assert_equal [], bad
    pl = Renpy::ATL.new(instrs, "e", 1280, 720, 100, 60)
    now = 0.0
    times.map do |t|
      pl.advance(t - now)
      now = t
      pd = pl.placed(100, 60)
      none = [:px, 0.0]
      [pd["xpos"].to_f, pd["ypos"].to_f, Renpy::ATL.in_box(pd["xanchor"] || none, 100), Renpy::ATL.in_box(pd["yanchor"] || none, 60)].map(&:round)
    end
  end
  assert_equal [[1280, 0, 50, 30], [752, 1036, 52, 29], [0, -1280, 38, 30], [1280, 0, 50, 0]],
               at.call(["xalign 1.0 yalign 0.0", "anchor (0.5, 0.5)", "linear 2.0 yalign 0.0 clockwise circles 3"], [0.0, 0.1, 0.5, 2.0])
  # An angle alone goes the short way round, counterclockwise the other.
  short = ["anchor (0, 0) around (640, 360) angle 30 radius 100", "linear 1.0 angle 350"]
  assert_equal [[657, 262, 0, 0], [623, 262, 0, 0]], at.call(short, [0.5, 1.0])
  long = ["anchor (0, 0) around (640, 360) angle 350 radius 100", "linear 1.0 angle 30 counterclockwise"]
  assert_equal [[623, 458, 0, 0], [690, 273, 0, 0]], at.call(long, [0.5, 1.0])
  # An anchor in pixels round a point that is a fraction.
  assert_equal [[640, 360, 150, 30], [640, 360, 50, 130]],
               at.call(["pos (640, 360) anchorradius 100 anchorangle 90", "linear 1.0 anchorangle 180"], [0.0, 1.0])
end

assert "Renpy::ATL reads function, contains and in-line displayables" do
  assert_equal [:function, "mod.slide"], Renpy::ATL.parse_line("function mod.slide")
  assert_equal [:child, "a.png"], Renpy::ATL.parse_line('contains "a.png"')
  assert_equal [:child, 'Solid("#f00")'], Renpy::ATL.parse_line('Solid("#f00")')
  lines = [[1, 4, "contains:"], [2, 8, '"a.png"'], [3, 8, "xpos 10"], [4, 4, "contains:"], [5, 8, '"b.png"'], [6, 4, "alpha 0.5"]]
  ins, bad = Renpy::ATL.parse(lines)
  assert_equal [], bad
  assert_equal [[:contains, [[[:child, "a.png"], [:set, [["xpos", 10]]]], [[:child, "b.png"]]]], [:set, [["alpha", 0.5]]]], ins
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 0, 0).advance(0.0)
  assert_equal 2, pl.take_contains.size
  assert_nil pl.take_contains
  assert_equal [[:xpos, 3]].map { |k, v| [k.to_s, v] }, Renpy::ATL.function_pairs({ "xpos" => 3, "alpha" => 1.0, "bogus" => 2 }, { "xpos" => 0, "alpha" => 1.0 })
end

assert "Renpy::ColorMatrix builds Ren'Py's colour matrices" do
  cm = Renpy::ColorMatrix
  near = lambda { |x, y| x.size == y.size && x.each_with_index.all? { |v, i| (v - y[i]).abs < 0.0001 } }
  assert_true near.call([1.0, 0.0, 0.0, 1.0], cm.parse('TintMatrix("#f00")').values_at(0, 5, 10, 15))
  grey = cm.parse("SaturationMatrix(0.0)")
  assert_true near.call([0.2126, 0.7152, 0.0722, 0.0], grey[4, 4])
  assert_true near.call(cm::IDENTITY, cm.parse("SaturationMatrix(1.0)"))
  assert_true near.call([1.0, 0.0, 0.0, 0.25], cm.parse("BrightnessMatrix(0.25)")[0, 4])
  assert_true near.call([-1.0, 0.0, 0.0, 1.0], cm.parse("InvertMatrix()")[0, 4])
  assert_true near.call([2.0, 0.0, 0.0, -0.5], cm.parse("ContrastMatrix(2.0)")[0, 4])
  assert_true near.call(cm::IDENTITY, cm.parse("HueMatrix(0)"))
  assert_true near.call(cm.mul(cm.parse('TintMatrix("#ffeec2")'), grey), cm.parse("SepiaMatrix()"))
  # A * B applies B first: grey, then the red tint.
  both = cm.parse('TintMatrix("#f00") * SaturationMatrix(0.0)')
  assert_true near.call([0.2126, 0.7152, 0.0722, 0.0, 0.0, 0.0, 0.0, 0.0], both[0, 8])
  assert_nil cm.parse("TintMatrix(colour)")
  assert_nil cm.parse("Whatever(1)")
  v = Renpy::Expr.value('TintMatrix("#f00") * SaturationMatrix(0.0)', {})
  assert_equal :matrix, v.kind
  assert_true near.call(both, v.data[:m])
end

assert "Renpy image specs take matrixcolor, im.Grayscale and im.Sepia" do
  cm = Renpy::ColorMatrix
  spec = Renpy.call_spec(nil, "Transform", ['"a.png"', "matrixcolor=InvertMatrix(1.0)", "blur=4", "gl_depth=True"], 0)
  assert_equal cm.parse("InvertMatrix(1.0)"), spec[2]["matrixcolor"]
  assert_equal 4.0, spec[2]["blur"]
  assert_equal ["gl_depth"], spec[3]
  assert_equal cm.parse("SepiaMatrix()"), Renpy.call_spec(nil, "im.Sepia", ['"a.png"'], 0)[2]["matrixcolor"]
  assert_equal cm.parse("SaturationMatrix(0.0)"), Renpy.call_spec(nil, "im.Grayscale", ['"a.png"'], 0)[2]["matrixcolor"]
end

assert "Renpy::ATL sets and interpolates matrixcolor" do
  assert_equal [:set, [["matrixcolor", Renpy::ColorMatrix.parse("BrightnessMatrix(0.5)")], ["alpha", 0.5]]],
               Renpy::ATL.parse_line("matrixcolor BrightnessMatrix(0.5) alpha 0.5")
  two = Renpy::ATL.parse_line('matrixcolor TintMatrix("#f00") * SaturationMatrix(0.0) xpos 10')
  assert_equal %w[matrixcolor xpos], two[1].map(&:first)
  ins, bad = Renpy::ATL.parse([[1, 4, "linear 2.0 matrixcolor BrightnessMatrix(0.5)"]])
  assert_equal [], bad
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 0, 0)
  assert_nil pl.matrix
  pl.advance(1.0)
  assert_true (pl.matrix[3] - 0.25).abs < 0.0001
  pl.advance(1.5)
  assert_true (pl.matrix[3] - 0.5).abs < 0.0001
  # Arguments from the store or the transform's own wait for the step.
  held = Renpy::ATL.parse_line("matrixcolor TintMatrix(c)", ["c"])
  assert_equal [:set, [["matrixcolor", [:mexpr, "TintMatrix(c)"]]]], held
  bound = Renpy::ATL.bind([[:params, "c"], held], ["#f00"], {}, "t")
  got = Renpy::ATL.new(bound, "e", 1280, 720, 0, 0).advance(0.0).matrix
  assert_equal Renpy::ColorMatrix.parse('TintMatrix("#f00")'), got
  soft = Renpy::ATL.new(Renpy::ATL.parse([[1, 4, "linear 1.0 blur 8"]])[0], "e", 1280, 720, 0, 0).advance(0.5)
  assert_equal 4.0, soft.blur
end

assert "Renpy::Shader builds a program from registered parts" do
  sh = Renpy::Shader
  sh.register("test.wave", { "variables" => "uniform float u_amount;\n uniform float u_time;\nuniform vec2 u_model_size;",
                             "vertex_250" => "v_tex_coord.x += u_amount;",
                             "fragment_300" => "gl_FragColor.rgb *= sin(u_time);",
                             "fragment_functions" => "float twice(float x) { return x * 2.0; }" })
  v, f, clocked, = sh.program(["test.wave"])
  assert_true clocked
  assert_true v.start_with?("#version 100\n")
  assert_true v.include?("attribute vec4 a_position;")
  assert_true v.include?("uniform float u_amount;")
  assert_false v.include?("u_time")
  # Its parts run in priority order, the texture fetch before the custom one.
  assert_true v.index("v_tex_coord = a_tex_coord;") < v.index("v_tex_coord.x += u_amount;")
  assert_true f.index("texture2D(tex0") < f.index("gl_FragColor.rgb *= sin(u_time);")
  assert_true f.include?("precision mediump float;")
  assert_true f.include?("varying vec2 v_tex_coord;")
  assert_false f.include?("attribute")
  assert_false f.include?("u_model_size")
  assert_true f.index("float twice") < f.index("void main()")
  assert_nil sh.program(["test.missing"])
  # "-name" takes a base part out.
  assert_false sh.program(["test.wave", "-renpy.texture"])[1].include?("texture2D")
  assert_equal [0.5], sh.floats(0.5)
  assert_equal [1.0, 2.0], sh.floats([1, 2])
  assert_equal [0.5, 0.0, 0.0, 0.5], sh.floats("#ff000080").map { |x| x.round(2) }
  assert_nil sh.floats("no colour")
  e = sh.effect(["test.wave"], { "u_amount" => [0.25] })
  assert_equal "u_amount 0.25\n", e[2]
  assert_nil sh.effect(nil, {})
end

assert "Renpy::Shader takes GLSL ES 3.00 parts, defaults and names of its own" do
  sh = Renpy::Shader
  sh.register("test.new", { "variables" => "uniform vec4 u__tint; uniform float u__list[3]; flat out int v__n; in vec2 a_tex_coord;",
                            "vertex_300" => "v__n = 1;", "local" => ["u__tint"],
                            "fragment_300" => "fragment_color *= u__tint__premul * u__list[0]; vec4 l__x = texture(tex0, vec2(0.0));",
                            "default_u__tint" => [1, 0.5, 0, 0.5] })
  sh.register("test.old", { "fragment_400" => "gl_FragColor = texture2DLod(tex0, vec2(0.0), 0.0);" })
  v, f, = sh.program(["test.new", "test.old"])
  assert_true v.start_with?("#version 300 es\n")
  assert_true v.include?("flat out int v_test_new_n;")
  assert_true v.include?("in vec4 a_position;")
  assert_true f.include?("flat in int v_test_new_n;")
  assert_true f.include?("uniform float u_test_new_list[3];")
  assert_true f.include?("out vec4 fragment_color;")
  assert_true f.include?("fragment_color = textureLod(tex0, vec2(0.0), 0.0);")
  assert_true f.include?("vec4 l_test_new_x")
  assert_false f.include?("gl_FragColor")
  # The default, and the premultiplied copy the part reads.
  lines = sh.effect(["test.new"], {})[2].split("\n")
  assert_true lines.include?("u_test_new_tint 1.0 0.5 0.0 0.5")
  assert_true lines.include?("u_test_new_tint_LOCAL_premul 0.5 0.25 0.0 0.5")
  # WebGL refuses a name with "__".
  assert_false f.include?("__")
  assert_true sh.program(["test.old"])[0].start_with?("#version 100\n")
end

assert "Renpy::Shader's inputs: textures, meshes and matrices" do
  sh = Renpy::Shader
  assert_equal "mask.png", sh.value("u_mask", "mask.png")
  assert_equal [1.0, 0.0, 0.0, 1.0], sh.value("u_mask", "#f00")
  assert_nil sh.value("gl_color_mask", "mask.png")
  assert_equal [4.0, 8.0], sh.value("mesh", [4, 8])
  assert_nil sh.value("mesh", [1, 8])
  assert_equal [1.0, 2.0, 3.0, 4.0], sh.floats([[1, 2], [3, 4]])
  m = [2.0, 0.0, 0.0, 5.0, 0.0, 4.0, 0.0, 6.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
  assert_equal [0.0, 0.0, 0.0, 1.0], [m[1], m[4], m[8], m[15]]
  assert_equal m, sh.transposed(sh.transposed(m))
  assert_equal [0.5, 0.0, 0.0, -2.5, 0.0, 0.25, 0.0, -1.5], sh.inverted(m)[0, 8].map { |x| x + 0.0 }
  assert_equal ["u_a", "inverse_transpose"], sh.suffix("u_a__inverse_transpose")
  assert_nil sh.suffix("u_plain")
  sh.register("test.sized", { "variables" => "uniform sampler2D u_mask; uniform vec2 u_mask__res;",
                              "fragment_300" => "gl_FragColor *= u_mask__res.x;" })
  e = sh.effect(["test.sized"], { "u_mask" => "mask.png" })
  assert_equal({ "u_mask" => "mask.png" }, e[4])
  lines = sh.standard(e, { "tex0" => [10, 20], "u_mask" => [3, 4] }).split("\n")
  assert_true lines.include?("u_mask_LOCAL_res 3 4")
  assert_true lines.include?("res0 10 20")
end

assert "Renpy::PyLib Models build a mesh of textures" do
  st = {}
  m = Renpy::Expr.value('Model((40, 30)).grid_mesh(5, 6).child("#f00").texture("#0f0").shader("test.wave").uniform("u_amount", 1.0).property("gl_mipmap", True)', st)
  r = Renpy::PyLib.render(m, 100, 100, 0.0, st)
  assert_equal [40, 30], [r.data[:w], r.data[:h]]
  assert_equal ["test.wave"], r.data[:shaders]
  assert_equal [5.0, 6.0], r.data[:uniforms]["mesh"]
  assert_equal [1.0], r.data[:uniforms]["u_amount"]
  assert_equal :render, r.data[:uniforms]["tex1"].kind
  assert_equal 3, r.data[:uniforms].size
  # test.wave reads u_time, so the Model is drawn every frame.
  assert_true Renpy::PyLib.live?(m)
  assert_false Renpy::PyLib.live?(Renpy::Expr.value('Model((40, 30)).texture("#f00")', st))
  # No texture: nothing for the base part to sample.
  bare = Renpy::PyLib.render(Renpy::Expr.value('Model((4, 4)).shader("test.wave")', st), 100, 100, 0.0, st)
  assert_equal ["-renpy.texture", "test.wave"], bare.data[:shaders]
end

assert "Renpy::ATL sets and interpolates a shader's uniforms" do
  assert_equal [:set, [["shader", ["test.wave"]], ["u_amount", [0.5]]]],
               Renpy::ATL.parse_line('shader "test.wave" u_amount 0.5')
  assert_equal [:set, [["shader", ["a", "b"]], ["u_tint", [1.0, 0.0, 0.0, 1.0]], ["u_at", [0.5, 2.0]]]],
               Renpy::ATL.parse_line('shader ["a", "b"] u_tint "#f00" u_at (0.5, 2)')
  assert_equal [:pass], Renpy::ATL.parse_line("mesh True")
  assert_equal [:set, [["mesh", [9.0, 2.0]], ["u_mask", "mask.png"], ["gl_texture_scaling", [0.0]]]],
               Renpy::ATL.parse_line('mesh (9, 2) u_mask "mask.png" gl_mipmap True gl_texture_scaling "nearest"')
  ins, bad = Renpy::ATL.parse([[1, 4, 'shader "test.wave" u_amount 0.0'], [2, 4, "linear 2.0 u_amount 1.0 alpha 0.0"]])
  assert_equal [], bad
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 0, 0).advance(0.0)
  assert_equal ["test.wave"], pl.shader
  assert_equal [0.0], pl.uniforms["u_amount"]
  pl.advance(1.0)
  assert_equal [0.5], pl.uniforms["u_amount"]
  pl.advance(1.5)
  assert_equal [1.0], pl.uniforms["u_amount"]
  held = Renpy::ATL.parse_line("u_amount amt", ["amt"])
  assert_equal [:set, [["u_amount", [:mexpr, "amt"]]]], held
  bound = Renpy::ATL.bind([[:params, "amt"], held], [0.75], {}, "t")
  assert_equal [0.75], Renpy::ATL.new(bound, "e", 1280, 720, 0, 0).advance(0.0).uniforms["u_amount"]
end

assert "Renpy::PyLib Renders take a shader and its uniforms" do
  py = Renpy::PyLib
  r = py.new_render(10, 10)
  py.render_method(r, "add_shader", ["a"])
  py.render_method(r, "add_shader", ["b"])
  py.render_method(r, "add_uniform", ["u_amount", 0.5])
  py.render_method(r, "add_uniform", ["u_at", [1, 2]])
  py.setattr(r, "mesh", true)
  assert_equal %w[a b], r.data[:shaders]
  assert_equal({ "u_amount" => [0.5], "u_at" => [1.0, 2.0] }, r.data[:uniforms])
end

assert "Renpy image specs leave a Transform with a shader to Python" do
  assert_nil Renpy.call_spec(nil, "Transform", ['"a.png"', 'shader="test.wave"', "u_amount=0.5", "mesh=True"], 0)
end

assert "Renpy::ATL time cuts the step before it short and restarts with repeat" do
  lines = [[1, 4, "xpos 0"], [2, 4, "linear 4.0 xpos 400"], [3, 4, "time 1.0"], [4, 4, "xpos 800"], [5, 4, "time 1.5"], [6, 4, "repeat"]]
  ins, bad = Renpy::ATL.parse(lines)
  assert_equal [], bad
  assert_equal [:time, 1.0], ins[2]
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 0, 0).advance(0.5)
  assert_equal 50, pl.sprite[0]
  pl.advance(0.75)
  assert_equal 800, pl.sprite[0]
  pl.advance(0.5)
  assert_equal 25, pl.sprite[0]
  assert_false pl.done?
end

WRAP_MEASURE = lambda { |s, _st| s.size * 10 }

assert "Renpy.wrap_segments breaks at spaces" do
  rows = Renpy.wrap_segments([["aaa bbb ccc", {}]], 70, WRAP_MEASURE)
  assert_equal [[["aaa bbb ", {}]], [["ccc", {}]]], rows
end

assert "Renpy::PyLib.displayable_of builds the displayable calls written in add" do
  st = {}
  ['Transform("a.png", zoom=0.5)', 'Composite((9, 9), (0, 0), "a.png")', 'Image("a.png")', 'im.Flip("a.png", horizontal=True)',
   'im.Grayscale("a.png")', 'GLTFModel("a.glb", shader="renpy.texture")'].each do |src|
    assert_true Renpy::PyLib.displayable?(Renpy::PyLib.displayable_of(src, st)), src
  end
  assert_nil Renpy::PyLib.displayable_of('"a.png"', st)
  # Its own position fills in only what the add line leaves unset.
  d = Renpy::PyLib.displayable_of('Transform("a.png", xpos=7, yalign=0.5, xoffset=3)', st)
  got = Renpy::PyLib.added_props(d, { "pos" => "(1, 2)" })
  assert_equal({ "pos" => "(1, 2)", "yanchor" => "0.5", "xoffset" => "3" }, got)
  assert_equal({ "xpos" => "7", "ypos" => "0.5", "yanchor" => "0.5", "xoffset" => "3" }, Renpy::PyLib.added_props(d, {}))
end

assert "Renpy.wrap_segments honours newlines and splits overlong words" do
  assert_equal [[["ab", {}]], [["cd", {}]]], Renpy.wrap_segments([["ab\ncd", {}]], 100, WRAP_MEASURE)
  rows = Renpy.wrap_segments([["abcdefgh", {}]], 30, WRAP_MEASURE)
  assert_equal ["abc", "def", "gh"], rows.map { |r| r[0][0] }
end

assert "Renpy.wrap_segments keeps styles per run" do
  b = { bold: true }
  rows = Renpy.wrap_segments([["aa ", {}], ["bb", b], [" cc", {}]], 1000, WRAP_MEASURE)
  assert_equal [[["aa ", {}], ["bb", b], [" cc", {}]]], rows
  rows = Renpy.wrap_segments([["aa ", {}], ["bb", b], [" cc", {}]], 50, WRAP_MEASURE)
  assert_equal [[["aa ", {}], ["bb", b], [" ", {}]], [["cc", {}]]], rows
  assert_equal [[]], Renpy.wrap_segments([], 50, WRAP_MEASURE)
end

assert "Renpy.paginate splits rows past the cap" do
  assert_equal [[1, 2, 3]], Renpy.paginate([1, 2, 3], 3)
  assert_equal [[1, 2], [3]], Renpy.paginate([1, 2, 3], 2)
  assert_equal [[1], [2]], Renpy.paginate([1, 2], 0)
end

assert "Renpy.nvl_page_start clears the page when the new line overflows" do
  assert_equal 0, Renpy.nvl_page_start([30, 30], 60)
  assert_equal 2, Renpy.nvl_page_start([30, 30, 1], 60)
  assert_equal 0, Renpy.nvl_page_start([100], 60)
end

# ---- Speakers ---------------------------------------------------------------

assert "Renpy::Script keeps a string speaker quoted" do
  sc = Renpy::Script.parse("label s:\n    \"Sylvie\" \"Hi\"\n    extend \" more\"\n")
  assert_equal ["\"Sylvie\"", "extend"], sc.stmts[1..2].map(&:who)
  assert_equal ["Hi", " more"], sc.stmts[1..2].map(&:text)
end

assert "Renpy.character_of reads Character arguments" do
  ch = Renpy.character_of('Character("Eileen", color="#c8ffc8", what_prefix="<", what_suffix=\'>\', image="e")')
  assert_equal({ name: "Eileen", color: "#c8ffc8", what_prefix: "<", what_suffix: ">", image: "e" }, ch)
  assert_equal({ name: nil, kind: "nvl" }, Renpy.character_of("Character(None, kind=nvl)"))
  assert_equal({ kind: "nvl", name: "N" }, Renpy.character_of("NVLCharacter(_('N'))"))
  assert_equal({ name: "P", kind: "nvl" }, Renpy.character_of("Character(\"P\", nvl)"))
  assert_equal({ name: "a, b" }, Renpy.character_of("Character(name=\"a, b\")"))
  assert_nil Renpy.character_of("\"Eileen\"")
end

assert "Renpy.speaker resolves defines, literals and built-ins" do
  defs = { "e" => 'Character("Eileen", color="#c8ffc8")',
           "e2" => 'Character("E2", kind=e)',
           "n" => "Character(None, kind=nvl)",
           "x" => "1" }
  assert_equal({ name: "Eileen", kind: "adv", color: "#c8ffc8" }, Renpy.speaker(defs, "e"))
  assert_equal({ name: "E2", kind: "adv", color: "#c8ffc8" }, Renpy.speaker(defs, "e2"))
  assert_equal({ name: nil, kind: "nvl" }, Renpy.speaker(defs, "n"))
  assert_equal({ name: "Sylvie", kind: "adv" }, Renpy.speaker(defs, "\"Sylvie\""))
  assert_equal({ name: nil, kind: "adv" }, Renpy.speaker(defs, nil))
  assert_equal({ name: nil, kind: "centered" }, Renpy.speaker(defs, "centered"))
  assert_equal({ name: "x", kind: "adv" }, Renpy.speaker(defs, "x"))
end

assert "Renpy.speaker follows a redefined narrator and stops kind cycles" do
  defs = { "narrator" => "Character(None, kind=nvl)",
           "a" => 'Character("A", kind=b)', "b" => "Character(kind=a)" }
  assert_equal({ name: nil, kind: "nvl" }, Renpy.speaker(defs, nil))
  assert_equal "A", Renpy.speaker(defs, "a")[:name]
end

# ---- Screens --------------------------------------------------------------

SCREEN_CTX = { measure: ->(s, _size) { [s.size * 10, 28] }, image: ->(_n) { [24, 32] } }

def screen_items(screens, name, store, pos = [])
  sc = screens[name]
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: store, screens: screens,
          timers: [], keys: [] }
  scope = Renpy::ScreenScope.new(Renpy.screen_bind(sc, pos, {}, store), store, store)
  Renpy.screen_layout(sc, scope, ctx, 1280, 720).map { |it| [it.kind, it.x, it.y, it.w, it.h, it.text] }
end

assert "Renpy::Script reads screen blocks and screen statements" do
  src = "screen ask(x=1):\n    frame:\n        xalign 0.5\n        vbox:\n            spacing 4\n" \
        "            text \"Hi [n]\"\n            textbutton \"Go\" action Return(1)\n" \
        "            if n > 1:\n                textbutton \"Big\" action Jump(\"b\")\n            use other\n" \
        "label start:\n    show screen ask\n    call screen ask(2)\n    hide screen ask\n"
  sc = Renpy::Script.parse(src)
  assert_equal [:label, :show_screen, :call_screen, :hide_screen], sc.stmts.map(&:kind)
  assert_equal ["ask", "ask", "ask"], sc.stmts[1..3].map(&:text)
  assert_equal "2", sc.stmts[2].who
  assert_equal 0, sc.unknowns.size
  ask = sc.screens["ask"]
  assert_equal [], ask.ignored
  assert_equal [["x", "1"]], ask.params
  assert_equal ["ask: use other: no such screen"], Renpy.screen_problems(ask, sc.screens)
  assert_equal({ "xalign" => "0.5" }, ask.root.children[0].props)
  assert_equal [[:frame, 620, 0, 40, 60, nil], [:text, 620, 0, 40, 28, "Hi 1"], [:button, 620, 32, 20, 28, "Go"]],
               screen_items(sc.screens, "ask", { "n" => 1 })
  assert_equal [:button, 620, 64, 30, 28, "Big"], screen_items(sc.screens, "ask", { "n" => 2 }).last
end

assert "Renpy.screen_actions splits action lists" do
  assert_equal [["Return", ["1"]]], Renpy.screen_actions("Return(1)")
  assert_equal [["SetVariable", ['"v"', "[1, 2]"]], ["Return", []]],
               Renpy.screen_actions('[SetVariable("v", [1, 2]), Return()]')
  assert_equal [["None", nil]], Renpy.screen_actions("None")
end

assert "Renpy.screen_place honors align, anchor and pixel or fraction pos" do
  assert_equal 10, Renpy.screen_place({ "xpos" => "10" }, {}, "x", 100, 1280)
  assert_equal 310, Renpy.screen_place({ "ypos" => "0.5", "yanchor" => "0.5" }, {}, "y", 100, 720)
  assert_equal 590, Renpy.screen_place({ "xalign" => "0.5" }, {}, "x", 100, 1280)
  assert_equal 620, Renpy.screen_place({ "align" => "(0.5, 1.0)" }, {}, "y", 100, 720)
  assert_equal 15, Renpy.screen_place({ "pos" => "(20, 0)", "anchor" => "(0.5, 0)", "xoffset" => "5" }, {}, "x", 20, 1280)
  assert_equal 0, Renpy.screen_place({}, {}, "x", 100, 1280)
end

assert "Screen layout runs for, use, $, hbox, grid and the choice items" do
  src = "screen choice(items):\n    hbox:\n        spacing 5\n        for i in items:\n" \
        "            textbutton i.caption action i.action\n" \
        "screen g():\n    grid 2 1:\n        use cell(\"a\")\n        use cell(\"bb\")\n" \
        "screen cell(t):\n    $ u = t + \"!\"\n    text u\n"
  sc = Renpy::Script.parse(src)
  items = Renpy.choice_items(["One", "Two"])
  got = screen_items(sc.screens, "choice", {}, [items])
  assert_equal [[:button, 0, 0, 30, 28, "One"], [:button, 35, 0, 30, 28, "Two"]], got
  assert_equal [[:text, 0, 0, 20, 28, "a!"], [:text, 30, 0, 30, 28, "bb!"]], screen_items(sc.screens, "g", {})
end

# ---- Player controls ---------------------------------------------------------

assert "Renpy.auto_forward_frames counts characters, not tags" do
  # Ren'Py's defaults: (chars + 25) / 250 * 15s, at 60 frames a second.
  assert_equal 90, Renpy.auto_forward_frames("")
  assert_equal 111, Renpy.auto_forward_frames("picked")
  assert_equal 111, Renpy.auto_forward_frames("{b}pick{/b}{w}ed")
end

# ---- Labels, calls, menus, translations, image definitions -----------------

LABEL_CALL_SRC = "label start:\n    call greet(\"Eileen\") from _c1\n    call greet(name = \"x\", polite=False)\n" \
                 "    call expression \"gr\" + \"eet\" pass (\"y\")\n    jump expression target\n" \
                 "    menu where:\n        e \"Pick?\"\n        \"A\":\n            return\n" \
                 "label greet(name, polite = True):\n    return\n"

assert "Renpy::Script parses label parameters, call arguments and expressions" do
  sc = Renpy::Script.parse(LABEL_CALL_SRC)
  got = sc.stmts.map { |s| [s.kind, s.indent, s.text, s.who] }
  want = [[:label, 0, "start", nil], [:call, 4, "greet", '"Eileen"'], [:label, 4, "_c1", nil],
          [:call, 4, "greet", 'name="x", polite=False'], [:call_expr, 4, '"gr" + "eet"', '"y"'],
          [:jump_expr, 4, "target", nil], [:label, 4, "where", nil], [:menu, 4, nil, nil],
          [:say, 8, "Pick?", "e"], [:choice, 8, "A", nil], [:return, 12, nil, nil],
          [:label, 0, "greet", "name, polite=True"], [:return, 4, nil, nil]]
  assert_equal want, got
  assert_equal 2, sc.labels["_c1"]
  assert_equal 6, sc.labels["where"]
  assert_equal 0, sc.unknowns.size
end

assert "Renpy::Script keeps translate blocks by language" do
  src = "translate french start_abc:\n    e \"Bonjour\"\ntranslate french strings:\n    old \"Hi\"\n" \
        "    new \"Salut\"\ntranslate french python:\n    a = 1\ntranslate french style x:\n    size 3\n" \
        "label start:\n    \"hi\"\n"
  sc = Renpy::Script.parse(src, "t.rpy")
  assert_equal [:label, :say], sc.stmts.map(&:kind)
  assert_equal [], sc.unknowns
  assert_equal ["x"], sc.tl_styles["french"].keys
  assert_equal [[:say, "e", "Bonjour"]], sc.translations["french"]["start_abc"].map { |s| [s.kind, s.who, s.text] }
  assert_equal({ "french" => { "Hi" => "Salut" } }, sc.tl_strings)
  assert_equal({ "french" => [[[0, "a = 1"]]] }, sc.tl_python)
end

assert "Renpy::Script names each say as Ren'Py's translation files do" do
  assert_equal "d41d8cd98f00b204e9800998ecf8427e", Renpy.md5_hex("")
  assert_equal "9e107d9d372bb6826bd81d3542a419d6", Renpy.md5_hex("The quick brown fox jumps over the lazy dog")
  src = "\"before\"\nlabel start:\n    e \"Hello, world.\"\n    e \"Hello, world.\"\n    voice \"a.ogg\"\n" \
        "    e happy \"Second\" id mine\n    menu:\n        e \"Pick\"\n        \"A\":\n            pass\n" \
        "    menu:\n        \"Bare caption\"\n        \"B\":\n            pass\n" \
        "label _hidden:\n    e \"Hello, world.\"\n"
  sc = Renpy::Script.parse(src)
  ids = sc.stmts.map { |s| s.tl }.compact
  assert_equal [["bcb26d04", 1], ["start_558d6c23", 1], ["start_558d6c23_1", 1], ["mine", 2], ["start_86d9626c", 1],
                ["start_558d6c23_2", 1]], ids
  # Two lines of Ren'Py's own the_question, as its translation files name them.
  real = Renpy::Script.parse("label start:\n    \"It's a question that I've been meaning to ask a certain someone.\"\n" \
                             "    \"I've had a lot of other thoughts on my mind...thoughts that culminate in a question.\"\n")
  assert_equal %w[start_5aee3489 start_622654e3], real.stmts.map { |s| s.tl }.compact.map(&:first)
  say = Renpy::Stmt.new(:say, 0, "a  \"b\"\nc", "e")
  say.attrs = [["happy"], ["sad"], "dissolve", "x = 1"]
  assert_equal 'e happy @ sad "a \\ \\"b\\"\\nc" nointeract (x=1) with dissolve', Renpy.tl_code(say, true)
end

assert "Renpy.interpolate shows the chosen language's strings" do
  Renpy.set_language("french", { "Yes" => "Oui", "[n] left" => "reste [n]" }, ["french"])
  assert_equal "Oui", Renpy.interpolate("Yes", {})
  assert_equal "reste 3", Renpy.interpolate("[n] left", { "n" => 3 })
  assert_equal "Yes / Oui", Renpy.interpolate("[w] / [w!t]", { "w" => "Yes" })
  assert_equal ["french"], Renpy::Expr.value("renpy.known_languages()", {})
  assert_equal "Oui", Renpy::Expr.value("__('Yes')", {})
  assert_equal "Yes", Renpy::Expr.value("_('Yes')", {})
  Renpy.set_language(nil, nil)
  assert_equal "Yes", Renpy.interpolate("Yes", {})
end

assert "Renpy::Compiled translates parameters, arguments, captions and translations like the source" do
  param = lambda { |name, default| rpyc_node("Parameter", "name" => name, "kind" => 1, "default" => default) }
  sig = rpyc_node("Signature", "parameters" => { "name" => param.call("name", nil), "polite" => param.call("polite", "True") })
  args = lambda { |list| rpyc_node("ArgumentInfo", "arguments" => list) }
  ret = lambda { rpyc_node("Return", {}) }
  nodes = [
    rpyc_node("Label", "name" => "start", "parameters" => nil, "block" => [
      rpyc_node("Call", "label" => "greet", "expression" => false, "arguments" => args.call([[nil, '"Eileen"']])),
      rpyc_node("Label", "name" => "_c1", "parameters" => nil, "block" => []),
      rpyc_node("Call", "label" => "greet", "expression" => false,
                        "arguments" => args.call([["name", '"x"'], ["polite", "False"]])),
      rpyc_node("Pass", {}),
      rpyc_node("Call", "label" => '"gr" + "eet"', "expression" => true, "arguments" => args.call([[nil, '"y"']])),
      rpyc_node("Jump", "target" => "target", "expression" => true),
      rpyc_node("Label", "name" => "where", "parameters" => nil, "block" => []),
      rpyc_node("Say", "who" => "e", "what" => "Pick?", "interact" => false),
      rpyc_node("Menu", "items" => [["A", "True", [ret.call]]])
    ]),
    rpyc_node("Label", "name" => "greet", "parameters" => sig, "block" => [ret.call]),
    rpyc_node("Translate", "language" => "french", "identifier" => "start_abc", "block" => [rpyc_node("Say", {})]),
    rpyc_node("Init", "priority" => 0, "block" => [rpyc_node("TranslateString", "language" => "french"),
                                                   rpyc_node("TranslateString", "language" => "french")]),
    rpyc_node("Translate", "language" => nil, "identifier" => "x", "block" => [rpyc_node("Say", "what" => "hi")])
  ]
  sc = Renpy::Compiled.new(nodes)
  src = Renpy::Script.parse(LABEL_CALL_SRC + "translate french start_abc:\n    \"x\"\n" \
                                             "translate french strings:\n    old \"a\"\n    new \"b\"\n\"hi\"\n")
  shape = lambda { |list| list.map { |s| [s.kind, s.indent, s.text, s.who] } }
  assert_equal shape.call(src.stmts), shape.call(sc.stmts)
  old = rpyc_node("ParameterInfo", "parameters" => [["a", nil], ["b", "1"]], "extrapos" => "rest", "extrakw" => nil)
  sc = Renpy::Compiled.new([rpyc_node("Label", "name" => "l", "parameters" => old, "block" => [])])
  assert_equal "a, b=1, *rest", sc.stmts[0].who
end

# renpy.atl / renpy.sl2.slast nodes, located like Ren'Py's (file, line).
def py_node(cls, line, attrs)
  n = Renpy::PyObject.new(cls, [])
  n.attrs[cls.start_with?("renpy.atl.") ? "loc" : "location"] = ["t.rpy", line]
  attrs.each { |k, v| n.attrs[k] = v }
  n
end

def atl_mp(line, warper, duration, props, exprs = [])
  py_node("renpy.atl.RawMultipurpose", line, "warper" => warper, "duration" => duration, "properties" => props,
                                             "expressions" => exprs, "splines" => [], "revolution" => nil,
                                             "circles" => "0", "warp_function" => nil)
end

COMPILED_ATL_SRC = "transform slide:\n    xalign 0.0\n    linear 1.0 xalign 1.0 alpha 0.5\n    pause 0.5\n" \
                   "    block:\n        alpha 1.0\n    repeat 2\nlabel start:\n    show eileen happy:\n" \
                   "        ease 0.5 pos (0.25, 1.0)\n        0.5\n        slide\n"

assert "Renpy::Compiled reads Transform and show ATL blocks like the source" do
  block = lambda { |line, stmts| py_node("renpy.atl.RawBlock", line, "statements" => stmts, "animation" => false) }
  slide = block.call(1, [
    atl_mp(2, nil, "0", [["xalign", "0.0"]]),
    atl_mp(3, "linear", "1.0", [["xalign", "1.0"], ["alpha", "0.5"]]),
    atl_mp(4, "pause", "0.5", []),
    block.call(5, [atl_mp(6, nil, "0", [["alpha", "1.0"]])]),
    py_node("renpy.atl.RawRepeat", 7, "repeats" => "2")
  ])
  show = block.call(9, [atl_mp(10, "ease", "0.5", [["pos", "(0.25, 1.0)"]]),
                        atl_mp(11, nil, "0", [], [["0.5", nil]]), atl_mp(12, nil, "0", [], [["slide", nil]])])
  nodes = [
    rpyc_node("Init", "priority" => 0, "block" => [rpyc_node("Transform", "linenumber" => 1, "varname" => "slide",
                                                                          "atl" => slide, "parameters" => nil)]),
    rpyc_node("Label", "linenumber" => 8, "name" => "start", "parameters" => nil, "block" => [
      rpyc_node("Show", "linenumber" => 9, "imspec" => [["eileen", "happy"], nil, nil, [], nil, nil, []], "atl" => show)
    ])
  ]
  sc = Renpy::Compiled.new(nodes, "t.rpyc")
  src = Renpy::Script.parse(COMPILED_ATL_SRC, "t.rpy")
  assert_equal src.stmts.map { |s| [s.kind, s.indent, s.text] }, sc.stmts.map { |s| [s.kind, s.indent, s.text] }
  assert_equal src.transforms["slide"], sc.transforms["slide"]
  assert_equal "t.rpyc:9", sc.stmts[2].who
  assert_equal src.transforms[src.stmts[2].who], sc.transforms[sc.stmts[2].who]
  assert_equal src.unknowns.map { |u| u[1..] }, sc.unknowns.map { |u| u[1..] }
  odd = block.call(1, [py_node("renpy.atl.RawSomething", 2, {})])
  sc = Renpy::Compiled.new([rpyc_node("Transform", "varname" => "odd", "atl" => odd)], "t.rpyc")
  assert_equal [], sc.transforms["odd"]
  assert_equal [["t.rpyc", 2, "atl: renpy.atl.RawSomething not read"]], sc.unknowns
end

COMPILED_SCREEN_SRC = "screen hud():\n    modal True\n    vbox xalign 0.5 spacing 4:\n" \
                      "        text \"Score [score]\" size 20\n        if score > 1:\n" \
                      "            textbutton \"Go\" action Jump(\"x\")\n        else:\n" \
                      "            null height 10\n        $ y = 1\n        add \"a.png\"\n"

def screen_shape(node)
  [node.kind, node.arg, node.props, node.line_no, node.children.map { |c| screen_shape(c) }]
end

assert "Renpy::Compiled reads SL2 screens like the source" do
  sl = lambda do |line, fn, style, pos, kw, kids = []|
    py_node("renpy.sl2.slast.SLDisplayable", line, "displayable" => Renpy::PyGlobal.new(fn), "style" => style,
                                                   "positional" => pos, "keyword" => kw, "children" => kids)
  end
  blk = lambda { |line, kids| py_node("renpy.sl2.slast.SLBlock", line, "keyword" => [], "children" => kids) }
  code = Renpy::PyObject.new("renpy.ast.PyCode", [])
  code.state = [1, "y = 1"]
  vbox = sl.call(3, "renpy.display.layout.MultiBox", "vbox", [], [["xalign", "0.5"], ["spacing", "4"]], [
    sl.call(4, "renpy.text.text.Text", "text", ['"Score [score]"'], [["size", "20"]]),
    py_node("renpy.sl2.slast.SLIf", 5, "entries" => [
      ["score > 1", blk.call(5, [sl.call(6, "renpy.ui._textbutton", "button", ['"Go"'], [["action", 'Jump("x")']])])],
      [nil, blk.call(7, [sl.call(8, "renpy.display.layout.Null", "default", [], [["height", "10"]])])]
    ]),
    py_node("renpy.sl2.slast.SLPython", 9, "code" => code),
    sl.call(10, "renpy.sl2.sldisplayables.sl2add", nil, ['"a.png"'], [])
  ])
  screen = py_node("renpy.sl2.slast.SLScreen", 1, "name" => "hud", "parameters" => nil,
                                                  "keyword" => [["modal", "True"]], "children" => [vbox])
  sc = Renpy::Compiled.new([rpyc_node("Init", "priority" => -500, "block" => [
                             rpyc_node("Screen", "linenumber" => 1, "screen" => screen)
                           ])], "t.rpyc")
  src = Renpy::Script.parse(COMPILED_SCREEN_SRC, "t.rpy")
  assert_equal [], sc.stmts
  assert_equal screen_shape(src.screens["hud"].root), screen_shape(sc.screens["hud"].root)
  assert_equal src.screens["hud"].ignored, sc.screens["hud"].ignored
  old = Renpy::PyObject.new("renpy.ast.PyCode", [])
  old.state = [1, "vbox:\n    text \"Hi\"\n"]
  sc = Renpy::Compiled.new([rpyc_node("Screen", "screen" => py_node("renpy.screenlang.ScreenLangScreen", 1,
                                                                    "name" => "old", "code" => old))])
  assert_equal :text, sc.screens["old"].root.children[0].children[0].kind
  moved = sl.call(2, "renpy.text.text.Text", "text", ['"a"'], [])
  moved.attrs["atl_transform"] = py_node("renpy.atl.RawBlock", 3, "statements" => [atl_mp(4, nil, "0", [["zoom", "2.0"]])],
                                                                  "animation" => false)
  sc = Renpy::Compiled.new([rpyc_node("Screen", "screen" => py_node("renpy.sl2.slast.SLScreen", 1, "name" => "z",
                                                                    "children" => [moved]))])
  assert_equal [[:set, [["zoom", 2.0]]]], sc.screens["z"].root.children[0].props["at transform"]
  sc = Renpy::Compiled.new([rpyc_node("Screen", "screen" => py_node("renpy.sl2.slast.SLScreen", 1, "name" => "x",
                                                                    "children" => [py_node("renpy.sl2.slast.SLOdd", 2, {})]))])
  assert_equal [[:screen, "x", {}, 0, []]], [screen_shape(sc.screens["x"].root)]
  assert_equal [["<rpyc>", 2, "screen: renpy.sl2.slast.SLOdd not read"]], sc.unknowns
end

ImageProject = Struct.new(:images, :dir, :transforms, :layered)

assert "Renpy.image_spec reads Solid, Composite, Transform and im images" do
  pr = ImageProject.new({ "bg black" => 'Solid("#000")', "bg white" => "#fff", "f" => "a.png",
                          "pair" => 'Composite((48, 32), (0, 0), "a.png", (24, 0), "bg black")',
                          "small" => 'Transform("a.png", zoom=0.5, rotate=45, gl_depth=True)',
                          "sc" => 'im.Scale("a.png", 10, 20)', "fl" => 'im.Flip("a.png", horizontal=True)',
                          "mov" => 'Movie(play="x.webm")', "ref" => "bg black", "loop" => "loop",
                          "bad" => 'Composite((1, 1), (0, 0), Movie())' }, "/nonexistent")
  file = [:file, "game/a.png"]
  assert_equal [:solid, "#000"], Renpy.image_spec(pr, "bg black")
  assert_equal [:solid, "#fff"], Renpy.image_spec(pr, "bg white")
  assert_equal [:solid, "#123"], Renpy.image_spec(pr, "#123")
  assert_equal [:file, "game/pics/Card.png"], Renpy.image_spec(pr, "pics/Card.png")
  assert_equal [:solid, "#000"], Renpy.image_spec(pr, "ref")
  assert_equal [:solid, "#c00", 200, 0.5], Renpy.displayable_spec(pr, 'Solid("#c00", xysize=(200, .5))', 0)
  assert_equal [:solid, "#c00", nil, 30], Renpy.displayable_spec(pr, 'Solid("#c00", ysize=30)', 0)
  assert_equal [:composite, 48, 32, [[0, 0, file], [24, 0, [:solid, "#000"]]]], Renpy.image_spec(pr, "pair")
  assert_equal [:transform, file, { "zoom" => 0.5, "rotate" => 45.0 }, ["gl_depth"]], Renpy.image_spec(pr, "small")
  assert_equal [:scale, file, 10, 20], Renpy.image_spec(pr, "sc")
  assert_equal [:flip, file, true, false], Renpy.image_spec(pr, "fl")
  assert_equal [:movie, "x.webm", nil, { "loop" => true, "size" => nil, "mask" => nil, "channel" => nil }], Renpy.image_spec(pr, "mov")
  assert_nil Renpy.image_unsupported(Renpy.image_spec(pr, "mov"))
  assert_equal "image reference loop", Renpy.image_unsupported(Renpy.image_spec(pr, "loop"))
  assert_equal "Movie", Renpy.image_unsupported(Renpy.image_spec(pr, "bad"))
  assert_nil Renpy.image_unsupported(Renpy.image_spec(pr, "pair"))
  assert_nil Renpy.image_spec(pr, "missing")
  assert_nil Renpy.resolve_image(pr, "bg black")
  assert_equal "game/a.png", Renpy.resolve_image(pr, "f")
  assert_equal "composite 48x32 of game/a.png, solid #000", Renpy.describe_image(Renpy.image_spec(pr, "pair"))
end

# ---- Screen elements ------------------------------------------------------

def element_items(src, store)
  sc = Renpy::Script.parse(src)
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: store, screens: sc.screens,
          timers: [], keys: [], transforms: sc.transforms, scroll: {} }
  scope = Renpy::ScreenScope.new({}, store, store)
  items = Renpy.screen_layout(sc.screens["s"], scope, ctx, 1280, 720)
  [items, ctx]
end

assert "A viewport clips and scrolls its children; vpgrid lays a grid" do
  src = "screen s():\n    viewport:\n        xysize (100, 40)\n        yinitial 1.0\n        vbox:\n" \
        "            text \"a\"\n            text \"b\"\n    vpgrid:\n        cols 2\n        ypos 100\n        draggable True\n" \
        "        text \"c\"\n        text \"d\"\n        text \"e\"\n"
  items, ctx = element_items(src, {})
  assert_equal [:viewport, 0, 0, 100, 40], [items[0].kind, items[0].x, items[0].y, items[0].w, items[0].h]
  assert_false items[0].extra[:draggable]
  assert_true items[3].extra[:draggable]
  assert_equal 16, items[0].extra[:off]
  assert_equal [0, 0, 10, 12], items[1].clip
  assert_equal [0, 12, 10, 28], items[2].clip
  assert_equal [[10, 100], [0, 128]], [[items[5].x, items[5].y], [items[6].x, items[6].y]]
  assert_equal({ "viewport:2" => 16, "vpgrid:8" => 0 }, ctx[:scroll])
end

assert "Bars read static and variable values; adjusting one is a SetVariable" do
  src = "screen s():\n    bar value StaticValue(0.25, 1.0)\n    vbar value VariableValue(\"v\", 10, step=2)\n" \
        "    bar value AnimatedValue(5, 20)\n"
  items, ctx = element_items(src, { "v" => 4 })
  assert_equal [0.25, 1.0, nil], [items[0].extra[:value], items[0].extra[:range], items[0].extra[:var]]
  assert_equal [:bar, 16, 200], [items[1].kind, items[1].w, items[1].h]
  assert_equal [4, 10, "v", 2], [items[1].extra[:value], items[1].extra[:range], items[1].extra[:var], items[1].extra[:step]]
  assert_equal %q(SetVariable('v', 6)), Renpy.screen_bar_action(items[1].extra, 2)
  assert_equal %q(SetVariable('v', 10)), Renpy.screen_bar_action(items[1].extra, 99)
  assert_equal 5, items[2].extra[:value]
end

assert "AnimatedValue bars move from old_value to value over delay, kept across re-layouts" do
  src = "screen s():\n    bar value AnimatedValue(hp, 100, 0.5, old)\n    for k in (1, 2):\n" \
        "        bar value AnimatedValue(k * 10, 20, delay=1.0)\n"
  store = { "hp" => 80, "old" => 20 }
  sc = Renpy::Script.parse(src)
  anims = {}
  lay = lambda do
    ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: store, screens: sc.screens,
            timers: [], keys: [], transforms: sc.transforms, scroll: {}, anims: anims, notes: [] }
    [Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, store, store), ctx, 1280, 720), ctx]
  end
  items, ctx = lay.call
  assert_equal [20, 10, 20], items.map { |it| it.extra[:value] }
  assert_equal ["bar AnimatedValue 20 -> 80 over 0.5s"], ctx[:notes]
  st = items[0].extra[:anim]
  st[:t] = 0.25
  assert_equal 50.0, Renpy.screen_anim_value(st)
  items, ctx = lay.call
  assert_equal [50.0, []], [items[0].extra[:value], ctx[:notes]]
  st[:t] = 0.5
  assert_equal 80, lay.call[0][0].extra[:value]
  # A new value starts it over from the new old_value.
  store["old"] = 80
  store["hp"] = 40
  assert_equal 80, lay.call[0][0].extra[:value]
  assert_equal 3, anims.size
end

assert "FieldValue bars set a named object's field" do
  src = "screen s():\n    bar value FieldValue(persistent, \"zoom\", 10, step=1)\n    bar value FieldValue(f(), \"x\", 1)\n"
  items, ctx = element_items(src, { "persistent.zoom" => 3 })
  assert_equal ["persistent.zoom", 3, 10, 1], [items[0].extra[:var], items[0].extra[:value], items[0].extra[:range], items[0].extra[:step]]
  assert_equal %q(SetVariable('persistent.zoom', 4)), Renpy.screen_bar_action(items[0].extra, 1)
  assert_nil items[1].extra[:var]
  assert_true ctx[:notes].any? { |n| n.include?("needs a named object and a field string") }
end

assert "input shows its value; without one it returns its default" do
  src = "screen s():\n    input value VariableInputValue(\"who\") length 3\n    input default \"a1b2\" allow \"ab\"\n"
  items, ctx = element_items(src, { "who" => "Alexander" })
  assert_equal [[:text, "Ale", nil], [:button, "ab", "Return('ab')"]], items.map { |it| [it.kind, it.text, it.action] }
  assert_true ctx[:notes].include?("input: shows \"Ale\"; typing edits it")
  assert_equal ["input:2", [:store, "who"], [nil, "{}", 3, nil, false, 0, nil]],
               [items[0].extra[:input], items[0].extra[:var], items[0].extra[:entry]]
end

assert "button blocks, on events and at transforms" do
  src = "transform half:\n    alpha 0.5\n    xalign 1.0\ntransform fade:\n    alpha 0.0\n    linear 0.5 alpha 1.0\n" \
        "screen s():\n    on \"show\" action Return(1)\n    button:\n        action Return(2)\n        text \"Box\"\n" \
        "    text \"x\" at half\n    text \"y\" at fade\n    text \"z\" at right\n"
  items, ctx = element_items(src, {})
  assert_equal [:button, "Box", "Return(2)", true], [items[0].kind, items[0].text, items[0].action, items[0].extra[:container]]
  assert_equal [:text, "Box"], [items[1].kind, items[1].text]
  assert_equal [0, 1270, 128], [items[2].x, items[2].tf.x, items[2].tf.player.sprite[2]]
  assert_equal 0, items[3].tf.player.sprite[2]
  assert_equal 128, items[3].tf.player.advance(0.25).sprite[2]
  assert_equal [1270, 692], [items[4].x, items[4].y]
  assert_nil items[4].tf
  assert_equal 1, ctx[:ons].size
end

assert "at takes Transform objects, lists and names inside expressions on a screen" do
  src = "transform big(k=1.0):\n    zoom k\ntransform dim:\n    alpha 0.5\nscreen s():\n" \
        "    text \"a\" at Transform(zoom=2.0, xpos=10, ypos=20)\n    text \"b\" at [big(3.0), dim]\n" \
        "    text \"c\" at (dim if flag else None)\n    text \"d\" at Transform(xalign=1.0), dim\n" \
        "    text \"e\" at nowhere\n    text \"f\":\n        at transform:\n            rotate 90\n            rotate_pad False\n"
  items, ctx = element_items(src, { "flag" => true })
  g = items[0].tf
  assert_equal [10, 20, 20, 56], [g.x, g.y, g.w, g.h]
  assert_equal [3.0, 128], [items[1].tf.player.zoom_x, items[1].tf.parent.player.sprite[2]]
  assert_equal 128, items[2].tf.player.sprite[2]
  assert_equal 1270, items[3].tf.x
  assert_nil items[4].tf
  assert_true ctx[:notes].include?("at nowhere: unknown transform; not applied")
  assert_equal [28, 10], [items[5].tf.w, items[5].tf.h]
  assert_nil element_items(src, { "flag" => false })[0][2].tf
end

assert "A transformed item takes room in its container and moves with it" do
  src = "transform grow:\n    zoom 2.0\nscreen s():\n    vbox:\n        xpos 100\n        text \"a\"\n" \
        "        text \"b\" at grow\n        text \"c\"\n    viewport:\n        xysize (100, 40)\n        yinitial 1.0\n" \
        "        text \"long\" at grow\n"
  items = element_items(src, {})[0]
  assert_equal [100, 28], [items[1].tf.x, items[1].tf.y]
  assert_equal [100, 84], [items[2].x, items[2].y]
  assert_equal [16, -16, [0, 0, 100, 40]], [items[3].extra[:off], items[4].tf.y, items[4].tf.clip]
end

assert "A point of the screen reads as one of a transformed displayable" do
  src = "screen s():\n    text \"ab\" at Transform(zoom=2.0, xpos=10, ypos=20)\n" \
        "    text \"cd\" at Transform(crop=(5, 4, 10, 10), xpos=100, ypos=100)\n" \
        "    text \"ef\" at Transform(rotate=90, rotate_pad=False)\n    text \"gh\" at Transform(xzoom=-1.0)\n"
  a, b, c, d = element_items(src, {})[0]
  assert_equal [5, 10], a.tf.into(20, 40, true).map { |v| v.round }
  assert_equal [6, 6], b.tf.into(101, 102, true).map { |v| v.round }
  assert_nil b.tf.into(99, 102, true)
  # A quarter turn clockwise puts the picture's left end at the top.
  assert_equal [3, 28], c.tf.into(0, 3, true).map { |v| v.round }
  assert_equal [18, 5], d.tf.into(2, 5, true).map { |v| v.round }
end

assert "A whole screen takes a transform, and the players outlive a layout" do
  src = "transform slide:\n    xoffset 0\n    linear 1.0 xoffset 60\nscreen s():\n    at slide\n    text \"a\" xpos 5\n"
  sc = Renpy::Script.parse(src)
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: {}, screens: sc.screens,
          timers: [], keys: [], transforms: sc.transforms, scroll: {} }
  lay = -> { Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720) }
  g = lay.call[0].tf
  assert_equal [0, 0, 1280, 720], [g.x, g.y, g.w, g.h]
  g.player.advance(0.5)
  g.settle
  assert_equal 30, g.x
  assert_equal [30, 5], [lay.call[0].tf.x, lay.call[0].x]
end

assert "A screen's 3D transforms stand under a camera that keeps its own place" do
  src = "screen s():\n    text \"ab\" at Transform(yrotate=90), Transform(perspective=(100, 600, 3000), xpos=5, rotate=9), " \
        "Transform(xpos=40)\n"
  tilt = element_items(src, {})[0][0].tf
  cam = tilt.parent
  assert_equal [false, true, false], [tilt, cam, cam.parent].map { |g| g.camera? }
  assert_equal [0, 40], [cam.x, cam.parent.x]
  # `rotate` turns a camera's view, not its box.
  assert_equal [20, 28], [cam.w, cam.h]
  # Edge on: both ends of the picture are over its middle, 10 px apart in depth.
  st = Renpy::Stage
  m = tilt.stand([100, 600, 3000], {})[0]
  a = st.point(st.plane(m, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]), 0, 14).map { |v| v.round(3) }
  assert_equal [10.0, 14.0, 1.0], a
  assert_equal 10.0, m[11].abs.round(3)
end

assert "contains blocks and displayable steps take the place of a screen's child" do
  src = "transform two:\n    contains:\n        \"#f00\"\n        xysize (30, 20)\n        xpos 7\n    contains:\n" \
        "        \"cat\"\n        zoom 0.5\ntransform later:\n    \"cat\"\n    pause 1.0\n    \"dog\"\n" \
        "screen s():\n    text \"old\" at two\n    text \"old\" at later\n"
  sc = Renpy::Script.parse(src)
  ctx = { measure: SCREEN_CTX[:measure], image: ->(n) { { "cat" => [10, 12], "dog" => [40, 50],  }[n] },
          store: {}, screens: sc.screens, timers: [], keys: [], transforms: sc.transforms, scroll: {} }
  lay = -> { Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720) }
  a, b, c = lay.call
  assert_equal [:cdd, "cat", "cat"], [a.kind, b.text, c.text]
  assert_equal [7, 30, 20], [a.tf.x, a.tf.w, a.tf.h]
  assert_equal [5, 6], [b.tf.w, b.tf.h]
  assert_equal [1280, 720], [a.tf.parent.w, a.tf.parent.h]
  assert_equal [10, 12], [c.tf.w, c.tf.h]
  c.tf.player.advance(1.1)
  c = lay.call[2]
  assert_equal ["dog", 40, 50], [c.text, c.tf.w, c.tf.h]
end

assert "screen text wraps to its room through ctx[:wrap]" do
  sc = Renpy::Script.parse("screen s():\n    frame:\n        xsize 124\n        text \"aaaa bbbb cccc\"\n")
  ctx = { measure: ->(s, _size) { [s.split("\n").map(&:size).max * 10, 28 * s.split("\n").size] },
          image: SCREEN_CTX[:image], store: {}, screens: sc.screens, timers: [], keys: [],
          wrap: ->(s, _size, w) { s.split(" ").each_slice(w / 50).map { |r| r.join(" ") }.join("\n") } }
  items = Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720)
  assert_equal ["aaaa bbbb\ncccc", 90, 56], [items[1].text, items[1].w, items[1].h]
end

assert "screen add shows colours, and a Solid takes the size its line gives" do
  sc = Renpy::Script.parse("screen s():\n    add \"#234\"\n    add \"#0a0\" xysize (100, 50) xpos 400\n    add Solid(\"#a00\") xsize 0.5\n")
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: {}, screens: sc.screens, timers: [], keys: [] }
  items = Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720)
  assert_equal [[:cdd, 0, 1280, 720], [:cdd, 400, 100, 50], [:cdd, 0, 640, 720]], items.map { |it| [it.kind, it.x, it.w, it.h] }
end

assert "screen text is measured in its own face" do
  sc = Renpy::Script.parse("screen s():\n    text \"plain\"\n    text \"fat\" bold True\n    textbutton \"b\" text_italic True action Return()\n")
  asked = []
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: {}, screens: sc.screens, timers: [], keys: [],
          face: ->(props, pre, scope, blk) { asked.push(Renpy.screen_weight(props, pre, scope)); blk.call } }
  Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720)
  assert_equal [[true, false], [false, true]], asked
end

assert "Renpy::Action unwraps, asks and runs button actions" do
  store = { "mood" => "calm", "on" => true, "bag" => ["key"], "d" => { "k" => 1 }, "persistent.seen" => false }
  locals = { "tab" => 2 }
  scope = Renpy::ScreenScope.new(locals, store, store)
  runs = ->(src) { Renpy::Action.runnable(src, scope) }
  assert_equal 'Jump("a")', runs.call('If(on, Jump("a"), Jump("b"))')
  assert_nil runs.call('If(not on, Jump("a"))')
  assert_nil runs.call("None")
  assert_equal "NullAction()", runs.call("SelectedIf(on)")
  assert_equal '[SetVariable("mood", "sad"), Return()]', runs.call('[SelectedIf(SetVariable("mood", "sad")), None, Return()]')
  assert_nil runs.call("[SensitiveIf(not on), Return()]")
  assert_nil runs.call('AddToSet(bag, "key")')

  sel = ->(src) { Renpy::Action.selected?(src, scope, store, locals) { |p| p == "Mine()" } }
  yes = ['SetVariable("mood", "calm")', '[Return(), ToggleVariable("on")]', "[SelectedIf(on), Return()]", 'SetScreenVariable("tab", 2)',
         'InvertSelected(SetVariable("mood", "sad"))', 'SetDict(d, "k", 1)', 'ToggleSetMembership(bag, "key")', "Mine()",
         'ToggleField(persistent, "seen", true_value=False)']
  no = ['SetVariable("mood", "sad")', '[SelectedIf(False), SetVariable("mood", "calm")]', 'SetVariable("nope", 1)',
        'SetField(persistent, "seen", True)', 'SetDict(d, "z", 1)', "Return()"]
  assert_equal [], yes.reject { |s| sel.call(s) }
  assert_equal [], no.select { |s| sel.call(s) }

  run = lambda do |src|
    name, args = Renpy.screen_actions(src)[0]
    Renpy::Action.run(name, args, scope, store, locals)
  end
  assert_equal "mood", run.call('SetVariable("mood", "glad")')
  assert_equal "persistent.seen", run.call('ToggleField(persistent, "seen")')
  assert_nil run.call('SetDict(d, "z", 3)')
  run.call('ToggleSetMembership(bag, "key")')
  run.call('AddToSet(bag, "map")')
  run.call('SetLocalVariable("tab", 5)')
  run.call('ToggleVariable("mood", "glad", "low")')
  assert_equal ["low", true, 3, ["map"], 5], [store["mood"], store["persistent.seen"], store["d"]["z"], store["bag"], locals["tab"]]
end

FakePixel = Struct.new(:red, :green, :blue)
# A 1x2 picture whose pixels say where they are.
class FakeShot
  def width
    1
  end

  def height
    2
  end

  def get_pixel(x, y)
    FakePixel.new(x + 1, y + 1, 200)
  end
end

assert "slot names, their picture and File pages" do
  assert_equal ["auto-1", "03", 3, "12"], ["auto-1", "3", 3, "12"].map { |n| Renpy::Saves.key(n) }
  assert_equal "2-3", Renpy::Saves.key("2-3")
  assert_nil Renpy::Saves.key("../x")
  bytes = Renpy::Saves.bmp(FakeShot.new).bytes
  assert_equal [66, 77, 62, 0], bytes[0, 4]
  assert_equal [200, 2, 1, 0, 200, 1, 1, 0], bytes[54..]
  store = {}
  Renpy::PyRef.store = store
  assert_equal "1", Renpy::Expr.value("FilePageName()", store)
  assert_equal "8", Renpy::Expr.value("FileSlotName(8, 6)", store)
  Renpy::Python.run([[0, "n = FilePageNext()"], [0, "n()"], [0, "p = FilePageNext(max=2)"]], store)
  assert_equal "2", store["persistent._file_page"]
  assert_equal false, Renpy::Expr.value("p.get_sensitive()", store)
  assert_equal "14", Renpy::Expr.value("FileSlotName(8, 6)", store)
end

assert "renpy.input" do
  assert_equal "Bo", Renpy::Expr.value('renpy.input("Name?", default="Bob", length=2)', {})
  assert_equal "", Renpy::Expr.value('renpy.input("Name?")', {})
  assert_equal "ab", Renpy::Expr.value('renpy.input("N", "a{b}c", exclude="c{}")', {})
end

assert "TextEntry edits with backspace and enter inside length, allow and exclude" do
  e = Renpy::TextEntry.new("Bob", nil, "{}", 2)
  assert_equal "Bo", e.text
  assert_false e.feed("x")
  assert_true e.feed("\b\bJ{\x01o")
  assert_equal "Jo", e.text
  assert_false e.done?
  assert_true e.feed("\nzz")
  assert_true e.done?
  assert_equal "Jo", e.text
  e = Renpy::TextEntry.new("", "0123456789", "", nil)
  assert_false e.feed("\b")
  e.feed("1a2")
  assert_equal "12", e.text
  # Whole UTF-8 characters, also where String#size counts bytes.
  e = Renpy::TextEntry.new("", nil, "", 2)
  e.feed("\u3042\u3044\u3046")
  assert_equal "\u3042\u3044", e.text
  e.feed("\b")
  assert_equal "\u3042", e.text
end

assert "TextEntry word jumps skip spaces and cross rows in masked UTF-8 text" do
  e = Renpy::TextEntry.new("éa  b\n猫\u3000d", nil, "", nil, "*", true)
  [8, 6, 4, 0].each do |pos|
    assert_true e.key(:word_left)
    assert_equal pos, e.caret
  end
  assert_false e.key(:word_left)
  [4, 6, 8, 9].each do |pos|
    assert_true e.key(:word_right)
    assert_equal pos, e.caret
  end
  assert_false e.key(:word_right)
  e.caret = 1
  e.key(:word_right)
  e.feed("X")
  assert_equal "éa  Xb\n猫\u3000d", e.text
end

assert "TextEntry caret, mask, multiline and pixel width" do
  e = Renpy::TextEntry.new("h\u00e9llo", nil, "", nil)
  assert_equal 5, e.caret
  assert_true e.key(:left)
  e.key(:left)
  e.feed("X\b\bZ")
  assert_equal ["h\u00e9Zlo", 3], [e.text, e.caret]
  assert_true e.key(:delete)
  assert_equal "h\u00e9Zo", e.text
  assert_true e.key(:home)
  assert_false e.key(:left)
  e.key(:end)
  assert_false e.key(:right)
  assert_false e.key(:up)
  # Enter ends a single-line entry even with Shift.
  e.feed("\n", true)
  assert_true e.done?
  e = Renpy::TextEntry.new("ab\ncd", nil, "", nil, "*", true)
  assert_equal ["ab\ncd", "**\n**", true], [e.text, e.shown, e.multiline?]
  assert_true e.key(:up)
  assert_equal [2, "**"], [e.caret, e.shown_before]
  e.feed("\n", true)
  assert_equal ["ab\n\ncd", false], [e.text, e.done?]
  e.key(:down)
  assert_equal 4, e.caret
  e.feed("\r")
  assert_true e.done?
  assert_equal "ab", Renpy::TextEntry.new("a\nb", nil, "", nil).text
  e = Renpy::TextEntry.new("abcdef", nil, "", nil)
  e.fit!(lambda { |s| s.size <= 4 })
  assert_equal ["abcd", 4], [e.text, e.caret]
  e.key(:home)
  assert_false e.feed("z")
  e.caret = 99
  assert_equal 4, e.caret
end

assert "input values: field, dict, default focus, returnable and mask" do
  cls = Renpy::PyClass.new("C", [], {}, nil)
  obj = Renpy::PyInstance.new(cls)
  obj.attrs["name"] = "Zed"
  store = { "o" => obj, "d" => { "k" => "dv" } }
  src = "screen s():\n    input value FieldInputValue(o, \"name\") mask \"*\"\n" \
        "    input value DictInputValue(d, \"k\", default=False, returnable=True)\n" \
        "    input value Bogus(1)\n"
  items, ctx = element_items(src, store)
  assert_equal [[:text, "***", nil], [:button, "dv", "Return('dv')"], [:text, "", nil]],
               items.map { |it| [it.kind, it.text, it.action] }
  assert_equal [[:field, obj, "name"], "Zed", true], [items[0].extra[:var], items[0].extra[:raw], items[0].extra[:focus]]
  assert_equal [:dict, store["d"], "k"], items[1].extra[:var]
  assert_false items[1].extra[:focus]
  assert_true ctx[:notes].include?("input value Bogus(1): not supported; shows its default")
  assert_true ctx[:notes].include?("input: #{Renpy::TextEntry::KEYS_NOTE}")
end

assert "Renpy::Script reads style statements into a table with inheritance" do
  sc = Renpy::Script.parse("style frame:\n    padding gui.pad.padding\n    xalign 0.5\n" \
                           "style choice_button is button\nstyle choice_button:\n    xsize 300\n" \
                           "style frame:\n    variant \"small\"\n    xalign 0.0\n" \
                           "screen s():\n    style_prefix \"choice\"\n    vbox:\n        textbutton \"a\"\n", "s.rpy")
  assert_equal %w[frame choice_button], sc.styles.keys
  assert_equal({ "padding" => "gui.pad.padding", "xalign" => "0.5" }, sc.styles["frame"].props)
  assert_equal "button", sc.styles["choice_button"].parent
  assert_equal 1, sc.unknowns.size
  button = sc.screens["s"].root.children[0].children[0]
  assert_equal "choice", button.prefix
  assert_equal "choice_button", Renpy.node_style_name(button)
  assert_equal "frame", Renpy.style_parent("say_frame", sc.styles)
  assert_equal({ "xsize" => "300" }, Renpy.style_props("choice_button", sc.styles, {}, {}))
end

assert "Renpy style values: Borders padding, Frame backgrounds, colours" do
  store = { "gui.pad" => Renpy::Expr.value("Borders(1, 2, 3, 4)", {}) }
  assert_equal [1, 2, 3, 4], Renpy.screen_padding({ "padding" => "gui.pad.padding" }, store, 0)
  assert_equal [5, 2, 5, 4], Renpy.screen_padding({ "padding" => "gui.pad.padding", "xpadding" => "5" }, store, 0)
  assert_equal [:frame, "gui/idle_bg.png", [1, 2, 3, 4]],
               Renpy.style_background('Frame("gui/[prefix_]bg.png", gui.pad, tile=False)', store, "idle_")
  assert_equal [:solid, "#123"], Renpy.style_background('"#123"', store, "idle_")
  assert_equal [:solid, "#1238", 6, 7], Renpy.style_background('Solid("#1238", xysize=(6, 7))', store, "idle_")
  assert_equal [6, 10], Renpy.solid_box([:solid, "#1238", 6, 0.5], 40, 20)
  assert_equal [255, 0, 0, 136], Renpy.style_rgba("#f008")
  assert_equal "x", Renpy::Expr.value('_("x")', {})
end

# ---- NVL menus, voice and audio clauses ---------------------------------------

assert "Renpy::Script reads menu arguments, nvl transitions and voice" do
  src = "label s:\n    menu (nvl=True):\n        \"a\":\n            pass\n    menu m(screen = \"c\"):\n" \
        "        \"b\":\n            pass\n    nvl show dissolve\n    nvl clear\n    voice \"v.ogg\"\n    voice sustain\n"
  sc = Renpy::Script.parse(src)
  menus = sc.stmts.select { |s| s.kind == :menu }
  assert_equal ["nvl=True", "screen=\"c\""], menus.map(&:who)
  assert_equal :menu, sc.stmts[sc.labels["m"] + 1].kind
  nvl = sc.stmts.select { |s| s.kind == :nvl }
  assert_equal [["show", "dissolve"], ["clear", nil]], nvl.map { |s| [s.text, s.who] }
  assert_equal ["\"v.ogg\"", "sustain"], sc.stmts.select { |s| s.kind == :voice }.map(&:text)
end

assert "Renpy audio clauses and calls" do
  assert_equal ['["a b.ogg", "c"]', "loop"], Renpy.lead_expr('["a b.ogg", "c"] loop')
  assert_equal ["'x y'", ""], Renpy.lead_expr("'x y'")
  assert_equal [{ "fadein" => 1.5, "volume" => 0.5, "loop" => true }, ["x"]],
               Renpy.audio_opts(%w[fadein 1.5 volume 0.5 loop x])
  assert_equal ["music", "play", '"a.ogg", fadein=1'], Renpy.audio_call('renpy.music.play("a.ogg", fadein=1)')
  assert_nil Renpy.audio_call("renpy.pause(1)")
end

assert "Renpy music.register_channel is an accepted headless no-op" do
  # KS game/definitions.rpy audio init: init python runs with no scene hook,
  # so the call must be accepted through the Python subset itself, not skip
  # the whole audio init. The KS form and an all-positional form both run.
  st = {}
  Renpy::Python.run([[0, 'renpy.music.register_channel("ambient", "sfx", True, tight=True)']], st)
  Renpy::Python.run([[0, 'renpy.music.register_channel("menu", "music", False)']], st)
  # The textual/hook layer the sibling renpy.music.play/stop/queue calls use
  # parses the same line as [module, function, arguments].
  assert_equal ["music", "register_channel", '"ambient", "sfx", True, tight=True'],
               Renpy.audio_call('renpy.music.register_channel("ambient", "sfx", True, tight=True)')
  # The accepted-function set whitelists the dotted name.
  assert_true Renpy::PyLib.call?("renpy.music.register_channel")
  # The Expr/PyLib dispatch answers nil (an accepted no-op), not UnsupportedCall.
  assert_nil Renpy::Expr.call("renpy.music.register_channel", ["ambient", "sfx", true], {}, [["tight", true]])
  assert_nil Renpy::Expr.call("renpy.music.register_channel", ["menu", "music", false], {}, [])
  # Keyword name/mixer/loop are read as well; extra register_channel kwargs
  # (file_prefix, buffer_queue, ...) are tolerated by the same path.
  assert_nil Renpy::Expr.call("renpy.music.register_channel", [], {},
                             [["name", "sfx_chan"], ["mixer", "sfx"], ["loop", true], ["tight", true],
                              ["file_prefix", "a_"], ["buffer_queue", true]])
end

assert "Renpy voice names, mutes, audio lengths and saved music" do
  store = { "config.voice_filename_format" => "voice/{filename}.ogg", "persistent._voice_mute" => ["lucy"] }
  assert_equal "voice/a1.ogg", Renpy.voice_file(store, "a1")
  assert_equal "a1", Renpy.voice_file({}, "a1")
  assert_true Renpy.voice_muted?(store, "lucy")
  assert_false Renpy.voice_muted?(store, "eve")
  assert_false Renpy.voice_muted?(store, nil)
  assert_equal "lucy", Renpy.character_of('Character("L", voice_tag="lucy")')[:voice_tag]
  le = lambda { |v, n| (0...n).map { |k| ((v >> (8 * k)) & 0xff).chr }.join }
  wav = "RIFF" + le.call(36 + 1600, 4) + "WAVEfmt " + le.call(16, 4) + le.call(1, 2) + le.call(1, 2) +
        le.call(16_000, 4) + le.call(32_000, 4) + le.call(2, 2) + le.call(16, 2) + "data" + le.call(1600, 4)
  assert_equal 0.05, Renpy.wav_seconds(wav)
  page = lambda { |granule, body| "OggS" + 0.chr + 0.chr + le.call(granule, 4) + le.call(0, 4) + ("\0" * 12) + 1.chr + body.size.chr + body }
  vorbis = page.call(0, "\x01vorbis" + le.call(0, 4) + 1.chr + le.call(22_050, 4) + ("\0" * 14)) + page.call(44_100, "x" * 30)
  assert_equal 2.0, Renpy.ogg_seconds(vorbis)
  opus = page.call(0, "OpusHead" + 1.chr + 1.chr + le.call(312, 2) + le.call(48_000, 4) + ("\0" * 3)) + page.call(48_312, "x" * 30)
  assert_equal 1.0, Renpy.ogg_seconds(opus)
  assert_nil Renpy.ogg_seconds(page.call(0, "x" * 40))
  m = { "files" => ["a.ogg", "b.ogg"], "track" => 1, "loop" => false, "queue" => ["c.ogg"], "queue_loop" => true,
        "vol" => 80, "rel" => 0.8, "pos" => 12_500 }
  lines = Renpy.save_music_lines(m)
  assert_equal ["music=1:0:1:80:0.8:12500", "mfile=a.ogg", "mfile=b.ogg", "mqueue=c.ogg"], lines
  assert_equal m, Renpy.music_from_save(["1:0:1:80:0.8:12500"], ["a.ogg", "b.ogg"], ["c.ogg"])
  # A slot from before pos was kept starts the track over.
  assert_equal 0, Renpy.music_from_save(["1:0:1:80:0.8"], ["a.ogg"], nil)["pos"]
  assert_nil Renpy.music_from_save(nil, nil, nil)
  assert_nil Renpy.music_from_save(["x"], ["a.ogg"], nil)
end

assert "Renpy compose with wipes and moves, nested multiple, AlphaDissolve" do
  cmp = Renpy.transition_spec("ComposeTransition(slideleft, after=moveinright)")
  assert_equal "crop", cmp[:kind]
  assert_equal "right", cmp[:move][:enter]
  mv = Renpy.transition_spec("ComposeTransition(ease, before=moveoutleft)")
  assert_equal ["move", "ease", "left"], [mv[:kind], mv[:warp], mv[:leave]]
  multi = Renpy.transition_spec('MultipleTransition([False, dissolve, "a", MultipleTransition([False, fade, "x", pixellate, True]), True])')
  assert_equal %w[dissolve fade pixellate], multi[:phases].map { |ph| ph[0][:kind] }
  assert_equal ['"a"', '"x"', "True"], multi[:phases].map { |ph| ph[1] }
  assert_false multi.key?(:approx)
  ad = Renpy.transition_spec('AlphaDissolve("ctl.png", delay=1.0, reverse=True)')
  assert_equal ["alphadissolve", 60, '"ctl.png"', true], [ad[:kind], ad[:frames], ad[:control], ad[:reverse]]
end

assert "Renpy styles for labels, bars, sliders, scrollbars and size groups" do
  sc = Renpy::Script.parse("style label_text:\n    size 30\nstyle slider:\n    ysize 20\nstyle vscrollbar:\n    xsize 9\n" \
                           "screen s():\n    vbox:\n        label \"Hi\" xpadding 4\n" \
                           "        bar value VariableValue(\"v\", 10)\n        vscrollbar value StaticValue(0, 1)\n" \
                           "        viewport:\n            ysize 40\n            scrollbars \"vertical\"\n            null\n" \
                           "        textbutton \"ab\" action Return(1) size_group \"g\"\n" \
                           "        textbutton \"abcd\" action Return(2) size_group \"g\"\n")
  ctx = { measure: SCREEN_CTX[:measure], image: SCREEN_CTX[:image], store: {}, screens: sc.screens, timers: [],
          keys: [], styles: sc.styles }
  items = Renpy.screen_layout(sc.screens["s"], Renpy::ScreenScope.new({}, {}, {}), ctx, 1280, 720)
  assert_equal [:text, 4, "30"], [items[0].kind, items[0].x, items[0].props["size"]]
  assert_equal [:bar, 20, "20"], [items[1].kind, items[1].h, items[1].props["ysize"]]
  assert_equal [true, 9], [items[2].extra[:vertical], items[2].w]
  assert_equal "9", items[3].props["vscrollbar_xsize"]
  assert_equal [items[4].w, items[4].w], [items[4].w, items[5].w]
  assert_equal %w[label_text slider vscrollbar], ctx[:styles_used].keys.sort
end

assert "Renpy Image backgrounds, outlines, fonts and overlay screens" do
  assert_equal [:file, "a.png", [0.5, 1.0]], Renpy.style_background('Image("a.png", xalign=0.5, yalign=1.0)', {}, "idle_")
  assert_equal [:file, "a.png", [0, 0]], Renpy.style_background('Image("a.png")', {}, "idle_")
  assert_equal [0, 0, 0, 255], Renpy.style_outline([[2, "#000", 0, 0]])
  assert_false Renpy.style_outline([])
  assert_nil Renpy.style_outline(nil)
  sc = Renpy::Script.parse("init python:\n    config.overlay_screens.append(\"quick_menu\")\nlabel start:\n    return\n")
  assert_equal ["quick_menu"], Renpy.overlay_screens(sc.stmts)
  assert_true RenpyVN::PlayScene.runs?("QuickSave()")
  assert_true RenpyVN::PlayScene.runs?("Preference(\"auto-forward\", \"toggle\")")
  assert_true RenpyVN::PlayScene.runs?("ShowMenu('history')")
  assert_true RenpyVN::PlayScene.runs?("ShowMenu('preferences')")
  assert_false RenpyVN::PlayScene.runs?("ShowMenu('about')")
end

assert "Renpy preferences: values, Preference actions and bars" do
  store = { "preferences.text_cps" => 30, "config.default_afm_time" => 10 }
  assert_equal 30, Renpy.pref_text_cps(store)
  assert_equal 10, Renpy.pref_afm_time(store)
  store["persistent._preferences.text_cps"] = 0
  assert_equal 0, Renpy.pref_text_cps(store)
  assert_equal 1.0, Renpy.pref_volume(store, "sfx")
  store["persistent._preferences.volumes"] = { "sfx" => 0.5 }
  assert_equal 0.5, Renpy.pref_volume(store, Renpy.mixer_of("sound"))
  assert_equal "voice", Renpy.mixer_of("voice")
  assert_true Renpy.unrolled?("persistent._preferences.volumes")
  assert_false Renpy.unrolled?("persistent.runs")
  assert_equal ["skip_unseen", true], Renpy.preference_target(store, "skip", "toggle")
  assert_equal ["skip_after_choices", true], Renpy.preference_target(store, "after choices", "skip")
  assert_equal ["fullscreen", false], Renpy.preference_target(store, "display", "window")
  assert_equal ["volume:music", 0.3], Renpy.preference_target(store, "music volume", 0.3)
  assert_nil Renpy.preference_target(store, "display", "any")
  assert_equal ["desktop_rollback_side", "left"], Renpy.preference_target(store, "rollback side", "left")
  assert_nil Renpy.preference_target(store, "rollback side", "toggle")
  assert_equal ["transitions", 0], Renpy.preference_target(store, "transitions", "toggle")
  assert_equal ["skip_unseen", false], Renpy.preference_target(store, "skip", "seen messages")
  assert_equal ["afm_after_click", true], Renpy.preference_target(store, "auto-forward after click", "enable")
  assert_equal ["text_cps", 40], Renpy.preference_target(store, "text speed", 40)
  assert_equal ["emphasize_audio", true], Renpy.preference_target(store, "emphasize audio", "enable")
  assert_equal ["self_voicing", "clipboard"], Renpy.preference_target(store, "clipboard voicing", "toggle")
  assert_equal ["show_empty_window", false], Renpy.preference_target(store, "show empty window", "toggle")
  assert_equal ["gl_tearing", true], Renpy.preference_target(store, "gl tearing", true)
  assert_equal ["gl_framerate", nil], Renpy.preference_target(store, "gl framerate", nil)
  assert_equal ["font_size", 1.5], Renpy.preference_target(store, "font size", 3)
  assert_nil Renpy.preference_target(store, "display", 2.0)
  assert_true Renpy.pref_name?("mixer voice mute")
  assert_true Renpy.pref_name?("gl powersave")
  assert_false Renpy.pref_name?("accessibility menu")
  assert_equal 1.0, Renpy.emphasize_gain(store)
  store["persistent._preferences.emphasize_audio"] = true
  assert_equal 0.8, Renpy.emphasize_gain(store)
  assert_equal [0.5, 1.0, 0.0], [Renpy.pref_bar("font size", store)[:value], Renpy.pref_bar("font size", store)[:range],
                                 Renpy.pref_bar("self voicing volume drop", store)[:offset]]
  assert_equal ["mute:music", true], Renpy.preference_target(store, "music mute", "toggle")
  assert_equal ["mute:all", true], Renpy.preference_target(store, "all mute", "enable")
  assert_equal ["volume:main", 0.5], Renpy.preference_target(store, "main volume", 0.5)
  store["persistent._preferences.mute"] = { "music" => true }
  assert_equal 0.0, Renpy.mixer_gain(store, "music")
  assert_true Renpy.preference_selected?(store, "music mute", "toggle")
  assert_false Renpy.preference_selected?(store, "all mute", "enable")
  store["persistent._preferences.volumes"] = { "sfx" => 0.5, "main" => 0.5 }
  assert_equal 0.25, Renpy.mixer_gain(store, "sfx")
  assert_true Renpy.preference_selected?(store, "transitions", "all")
  assert_true Renpy.transitions_on?(store)
  store["persistent._preferences.transitions"] = 0
  assert_false Renpy.transitions_on?(store)
  assert_true Renpy.preference_selected?(store, "rollback side", "disable")
  assert_true Renpy.unrolled?("persistent._voice_mute")
  store["persistent._voice_mute"] = ["e"]
  assert_true Renpy.voice_action_selected?(store, "ToggleVoiceMute", ['"e"'])
  assert_false Renpy.voice_action_selected?(store, "ToggleVoiceMute", ['"e"', "True"])
  assert_true Renpy.voice_action_selected?(store, "SetVoiceMute", ['"e"', "True"])
  assert_true Renpy.voice_action_selected?(store, "SetVoiceMute", ['"s"', "False"])
  assert_equal [:play, "v.ogg", "e"], Renpy.voice_action(store, ".", "PlayCharacterVoice", ['"e"', '"v.ogg"'], store)
  assert_true RenpyVN::PrefsMenu.runs?('ToggleVoiceMute("e")')
  assert_true Renpy.preference_selected?(store, "display", "window")
  assert_false Renpy.preference_selected?(store, "skip", "toggle")
  bar = Renpy.pref_bar("text speed", store)
  assert_equal [200, 200, true], [bar[:value], bar[:range], bar[:max_is_zero]]
  bar[:pref] = "text speed"
  assert_equal "Preference('text speed', 0)", Renpy.screen_bar_action(bar, 10)
  assert_equal "Preference('text speed', 190)", Renpy.screen_bar_action(bar, -10)
  assert_equal 6, Renpy.auto_forward_frames("", 1)
  assert_true RenpyVN::PrefsMenu.runs?('[Preference("skip", "toggle"), Return()]')
  assert_false RenpyVN::PrefsMenu.runs?('ShowMenu("save")')
  sc = RenpyVN::PrefsMenu.builtin_screen
  assert_equal [], Renpy.screen_problems(sc, {})
end

# ---- Image attributes, layered and ATL images -------------------------------

assert "Renpy::Script reads say attributes, temporary attributes and with" do
  sc = Renpy::Script.parse("label start:\n    e happy \"a\"\n    e happy @ sad -x \"b\" with dissolve\n" \
                           "    \"c\" with fade\n    play music \"m.ogg\"\n    e \"d\"\n")
  says = sc.stmts.select { |s| s.kind == :say }
  assert_equal %w[a b c d], says.map(&:text)
  assert_equal [["happy"], [], nil], says[0].attrs
  assert_equal [["happy"], ["sad", "-x"], "dissolve"], says[1].attrs
  assert_equal [nil, [[], [], "fade"]], [says[2].who, says[2].attrs]
  assert_nil says[3].attrs
  assert_equal :play, sc.stmts[4].kind
end

assert "Renpy::Script qualifies local labels and accepts init offset" do
  sc = Renpy::Script.parse("init offset = 2\ninit 5 python:\n    x = 1\nlabel a:\n    jump .l\n" \
                           "label .l:\n    call .l\n    return\n")
  assert_equal %w[python_line python_line label jump label call return], sc.stmts.map { |s| s.kind.to_s }
  assert_equal %w[a a.l], sc.labels.keys
  assert_equal "a.l", sc.stmts[3].text
  assert_equal "a.l", sc.stmts[5].text
  assert_equal [], sc.unknowns
end

assert "Renpy::ATL binds transform parameters and reads displayables and crop" do
  sc = Renpy::Script.parse("transform t(x=0.5, d=1.0):\n    xalign x\n    linear d alpha 0.0\n" \
                           "image blink:\n    \"a.png\"\n    pause 0.5\n    \"b.png\"\n    crop (0, 0, 10, 10)\n    pause 0.5\n    repeat\n")
  assert_equal [:params, "x=0.5, d=1.0"], sc.transforms["t"][0]
  assert_equal [[:set, [["xpos", 0.2], ["xanchor", 0.2]]], [:interp, "linear", 2.0, [["alpha", 0.0]], "linear d alpha 0.0"]],
               Renpy::ATL.bind(sc.transforms["t"], [0.2], { "d" => 2.0 }, "t")
  assert_equal [[:set, [["xpos", 0.5], ["xanchor", 0.5]]], [:interp, "linear", 1.0, [["alpha", 0.0]], "linear d alpha 0.0"]],
               Renpy::ATL.bind(sc.transforms["t"], [], {}, "t")
  assert_equal :image, sc.stmts[1].kind
  assert_equal({}, sc.images)
  pl = Renpy::ATL.new(sc.transforms["image blink"], "blink", 1280, 720, 20, 20).advance(0.0)
  assert_equal "a.png", pl.take_child
  assert_nil pl.take_child
  pl.advance(0.6)
  assert_equal "b.png", pl.take_child
  assert_equal [0, 0, 10, 10], pl.sprite[5]
  assert_equal ["blink", "t"], [Renpy.transform_call("blink")[0], Renpy.transform_call("t(x=0.3)")[0]]
end

assert "Renpy.choose_image and resolve_attributes swap a shown image's attributes" do
  names = ["eileen happy", "eileen sad", "eileen happy casual", "eileen sad casual", "lucy"]
  pr = ImageProject.new({}, "/nonexistent", {}, {})
  assert_equal "eileen sad", Renpy.choose_image(names, "eileen", ["sad"], ["happy"])
  # An image named exactly as asked wins over keeping the shown attributes.
  assert_equal "eileen sad", Renpy.resolve_attributes(pr, names, "eileen", ["sad"], "eileen happy casual")
  assert_equal "eileen sad casual", Renpy.resolve_attributes(pr, names, "eileen", ["casual"], "eileen sad")
  assert_equal "eileen happy", Renpy.resolve_attributes(pr, names, "eileen", ["-casual"], "eileen happy casual")
  assert_equal "eileen happy", Renpy.resolve_attributes(pr, names, "eileen", [], "eileen happy")
  assert_nil Renpy.resolve_attributes(pr, names, "eileen", ["angry"], "eileen happy")
end

assert "Renpy.resolve_attributes reports an ambiguous match instead of picking one" do
  names = ["lucy happy coat", "lucy happy hat", "lucy sad"]
  pr = ImageProject.new({}, "/nonexistent", {}, {})
  amb = []
  assert_nil Renpy.resolve_attributes(pr, names, "lucy", ["happy"], "lucy sad hat coat", amb)
  assert_equal ["lucy happy coat", "lucy happy hat"], amb
  assert_nil Renpy.choose_image(names, "lucy", ["happy"], %w[hat coat])
  assert_equal "lucy happy hat", Renpy.resolve_attributes(pr, names, "lucy", ["happy"], "lucy sad hat")
  assert_equal "Showing 'lucy happy' is ambiguous, possible images include: lucy happy coat, lucy happy hat",
               Renpy.ambiguous_message("lucy happy", amb)
end

assert "Renpy::ATL places a rotated child by its rotate box, plus offsets" do
  sc = Renpy::Script.parse("transform r:\n    rotate 90 xalign 0.0 yalign 0.0 xoffset 7\n" \
                           "transform s:\n    rotate 90 xalign 1.0 yalign 1.0\n")
  pl = Renpy::ATL.new(sc.transforms["r"], "r", 1280, 720, 30, 40).advance(0.0)
  # The 50px box (the 30x40 diagonal) at the top-left, then 7px right.
  assert_equal [32.0, 25.0, 1.0, 90.0, 1.0], pl.placement
  assert_equal [17, 5], pl.sprite[0, 2]
  assert_equal 90.0, pl.sprite[4]
  pl = Renpy::ATL.new(sc.transforms["s"], "s", 1280, 720, 30, 40).advance(0.0)
  assert_equal [1240, 675], pl.sprite[0, 2]
  assert_equal 50.0, Renpy.rotate_box(30, 40)
end

assert "Renpy::ATL: rotate_pad False, transform_anchor and a rotate over a rotated image" do
  sc = Renpy::Script.parse("transform tight:\n    rotate 90 rotate_pad False xalign 0.0 yalign 0.0\n" \
                           "transform spin:\n    xalign 0.5 yalign 1.0\n" \
                           "    rotate 30 rotate_pad False transform_anchor True\n" \
                           "transform more:\n    rotate 30\n", "t.rpy")
  assert_equal [], sc.unknowns
  assert_equal [:set, [["rotate_pad", false]]], Renpy::ATL.parse_line("rotate_pad False")
  assert_nil Renpy::ATL.parse_line("linear 1.0 rotate_pad False")
  # 30x40 turned 90 is a 40x30 box at the top-left.
  pl = Renpy::ATL.new(sc.transforms["tight"], "t", 1280, 720, 30, 40).advance(0.0)
  assert_equal [20, 15], pl.placement[0, 2].map(&:round)
  # A 24x32 image Transform(rotate=45) is a 40x40 child; spin turns it to
  # 75 degrees, its foot (0, 20) from the centre turned 30 degrees onto
  # the position.
  pl = Renpy::ATL.new(sc.transforms["spin"], "s", 1280, 720, 24, 32).advance(0.0)
  pl.base_rotate(45, true)
  cx, cy, _, deg = pl.placement
  assert_equal [650.0, 702.68, 75.0], [cx.round(2), cy.round(2), deg]
  assert_equal [638, 687], pl.sprite[0, 2]
  # Padded: the 40x40 child's box is 40 * sqrt(2) wide, placed at left.
  pl = Renpy::ATL.new(sc.transforms["more"], "m", 1280, 720, 24, 32, "left").advance(0.0)
  pl.base_rotate(45, true)
  assert_equal [28.28, 691.72, 75.0], pl.placement.values_at(0, 1, 3).map { |v| v.round(2) }
  assert_equal [40.0, 30.0], Renpy.rotate_extent(30, 40, 90, false).map(&:round).map(&:to_f)
  assert_equal [:transform, [:file, "game/a.png"], { "rotate" => 90.0, "rotate_pad" => false }, []],
               Renpy.displayable_spec(nil, 'Transform("a.png", rotate=90, rotate_pad=False)', 0)
end

assert "Renpy::Script reads a scene statement's ATL block" do
  sc = Renpy::Script.parse("label s:\n    scene bg a at t:\n        zoom 2.0\n    scene\n    scene bg b\n", "c.rpy")
  assert_equal [[:label, nil], [:scene, "c.rpy:2"], [:scene, nil], [:scene, nil]], sc.stmts.map { |s| [s.kind, s.who] }
  assert_equal ["bg a at t", nil, "bg b"], sc.stmts[1..].map(&:text)
  assert_equal [[:set, [["zoom", 2.0]]]], sc.transforms["c.rpy:2"]
end

assert "Renpy::Stage turns and projects as Ren'Py does" do
  st = Renpy::Stage
  near = lambda { |a, b| a.each_with_index.all? { |v, i| (v - b[i]).abs < 0.001 } }
  col = lambda { |m, x, y, z| (0...4).map { |r| m[r * 4] * x + m[r * 4 + 1] * y + m[r * 4 + 2] * z + m[r * 4 + 3] } }
  assert_true near.call(col.call(st.rotate(90, 0, 0), 0, 1, 0), [0, 0, 1, 1])
  assert_true near.call(col.call(st.rotate(0, 90, 0), 0, 0, 1), [1, 0, 0, 1])
  assert_true near.call(col.call(st.rotate(0, 0, 90), 1, 0, 0), [0, 1, 0, 1])
  lens = st.lens(true, 1280, {})
  assert_true (lens[1] - 834.06).abs < 0.01
  assert_equal [100.0, 500, 100_000.0], st.lens(500, 1280, {})
  assert_nil st.lens(false, 1280, {})
  # Halfway to the camera everything is twice as far from the middle.
  x, y, _, w = col.call(st.projection(1280, 720, [1, 800, 9000]), 740, 360, 400)
  assert_true near.call([x / w, y / w], [840, 360])
  h = st.plane(st.projection(1280, 720, [1, 800, 9000]), [1.0, 0.0, 100.0, 0.0, 1.0, 50.0])
  assert_true near.call(st.upright(h, 64, 64)[0, 3], [1, 1, 0])
  tilted = st.plane(st.mul(st.projection(1280, 720, [1, 800, 9000]), st.rotate(0, 45, 0)), [1.0, 0.0, 0.0, 0.0, 1.0, 0.0])
  assert_nil st.upright(tilted, 64, 64)
  px, py, pw = st.point(tilted, 20, 30)
  u, v, q = st.point(st.inverse(tilted), px / pw, py / pw)
  assert_true near.call([u / q, v / q, q * pw], [20, 30, 1])
  # Straight ahead needs no turning; a point to the right turns to the right.
  assert_true near.call(st.looking([0, 0, 100], [0, 0, 0]), st::IDENTITY)
  assert_true near.call(col.call(st.looking([0, 0, 0], [50, 0, -50]), 50, 0, -50), [0, 0, -Math.sqrt(5000), 1])
  assert_true near.call(col.call(st.facing([0, 0, 0], [30, 40, 50]), 0, 0, Math.sqrt(5000)), [30, 40, 50, 1])
end

assert "Renpy::ATL places in 3D and interpolates it" do
  ins, bad = Renpy::ATL.parse([[1, 4, "matrixtransform RotateMatrix(0, 0, 0) * OffsetMatrix(0, 0, 0) orientation (350, 0, 0) zzoom True"],
                               [2, 4, "linear 2.0 zpos -200 yrotate 90 orientation (10, 0, 0) matrixtransform RotateMatrix(0, 40, 0) * OffsetMatrix(0, -300, 0)"]])
  assert_equal [], bad
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 100, 50)
  assert_false pl.staged?
  pl.advance(1.0)
  assert_true pl.staged?
  space = pl.instance_variable_get(:@space)
  assert_equal [["RotateMatrix", [0.0, 20.0, 0.0]], ["OffsetMatrix", [0.0, -150.0, 0.0]]], space["matrixtransform"]
  assert_equal [360.0, 0.0, 0.0], space["orientation"]
  assert_equal(-100.0, pl.instance_variable_get(:@state)["zpos"])
  # The camera moves the layer the other way; names wait for the store.
  held = Renpy::ATL.parse_line("perspective True xpos 30 zpos far", ["far"])
  assert_equal ["perspective", [:mexpr, "True"]], held[1][0]
  cam = Renpy::ATL.new(Renpy::ATL.bind([[:params, "far"], held], [50], {}, "t"), "c", 1280, 720, 1280, 720, "topleft").advance(0.0)
  m = cam.view(1280.0, 720.0, cam.lens({}))
  assert_equal [-30.0, 0.0, -50.0], [m[3], m[7], m[11]]
end

assert "Renpy::Stage tells which pictures hide others and culls the side turned away" do
  st = Renpy::Stage
  view = st.projection(1280, 720, [100, 834, 100_000])
  solid = lambda do |m, x, y, w, h|
    q = [1.0, 0.0, x.to_f, 0.0, 1.0, y.to_f]
    all = st.mul(view, m)
    st.solid(st.plane(all, q), st.heights(all, q), w, h, 0.12)
  end
  back = solid.call(st.offset(0, 0, -300), 300, 100, 600, 500)
  front = solid.call(st.offset(0, 0, 100), 400, 100, 300, 500)
  flat = solid.call(st::IDENTITY, 500, 100, 300, 500)
  aside = solid.call(st.offset(0, 0, 200), 1000, 100, 50, 50)
  assert_equal [true, false, false, false], [[front, back], [back, front], [front, aside], [flat, flat]].map { |b, a| st.hides?(b, a) }
  # Two that cross hide a part of each other.
  across = solid.call(st.mul(st.offset(650, 0, 0), st.rotate(0, 40, 0)), -100, 100, 200, 500)
  assert_equal [true, true], [st.hides?(across, flat), st.hides?(flat, across)]
  span = front.merge(span: [-50.0, 50.0])
  assert_equal [true, true, false], [st.hides?(span, flat), st.hides?(flat, span), st.hides?(back, span)]
  # A floor whose middle is nearer than what stands on its far end, with an
  # edge behind the camera.
  floor = solid.call(st.mul(st.offset(0, 600, 0), st.rotate(90, 0, 0)), 0, -900, 1280, 1800)
  far = solid.call(st.offset(0, 0, -500), 500, 100, 200, 499)
  assert_true (floor[:box][3] - 2360).abs < 5
  assert_equal [false, true], [st.hides?(floor, far), st.hides?(far, floor)]
  at = lambda { |m| st.plane(st.mul(view, m), [1.0, 0.0, -50.0, 0.0, 1.0, -50.0]) }
  turned = at.call(st.mul(st.offset(640, 360, 0), st.rotate(0, 150, 0)))
  shown = at.call(st.mul(st.offset(640, 360, 0), st.rotate(0, 30, 0)))
  assert_equal [false, true, false], ["ccw", "cw", nil].map { |f| st.culled?(f, shown) }
  assert_equal [true, false, false], ["ccw", "cw", nil].map { |f| st.culled?(f, turned) }
  assert_equal [true, nil, "cw", :bad, :bad], [["gl_depth", true], ["gl_depth", false], ["gl_cull_face", "cw"], ["gl_cull_face", "left"], ["gl_depth", 2]].map { |n, v| st.value(n, v) }
  pl = Renpy::ATL.new([Renpy::ATL.parse_line("gl_depth True gl_cull_face \"ccw\"")], "c", 1280, 720, 1280, 720).advance(0.0)
  assert_equal [true, "ccw"], [pl.space("gl_depth"), pl.space("gl_cull_face")]
end

assert "Renpy SplineMatrix eases a matrix along its knots" do
  st = Renpy::Stage
  near = lambda { |x, y| (x - y).abs < 0.0001 }
  assert_true near.call(st.spline(0.25, [0.0, 1.0]), 0.25)
  assert_true near.call(st.spline(0.5, [0.0, 1.0, 0.0]), 0.5)
  assert_true near.call(st.spline(0.5, [0.0, 0.0, 1.0, 1.0]), 0.5)
  # Three knots and more: the curve goes through the middle ones.
  assert_true near.call(st.spline(0.5, [0.0, 0.1, 0.8, 0.9, 1.0]), 0.8)
  assert_equal [0.0, 1.0], [0.0, 1.0].map { |k| st.spline(k, [0.0, 0.1, 0.8, 0.9, 1.0]) }
  ins, bad = Renpy::ATL.parse([[1, 4, "matrixcolor BrightnessMatrix(0.0) matrixtransform OffsetMatrix(0, 0, 0)"],
                               [2, 4, "linear 2.0 matrixcolor SplineMatrix(BrightnessMatrix(1.0), [0.0, 1.0, 0.0]) " \
                                      "matrixtransform SplineMatrix(OffsetMatrix(100, 0, 0), (0.0, 2.0, 1.0))"]])
  assert_equal [], bad
  pl = Renpy::ATL.new(ins, "e", 1280, 720, 100, 50).advance(1.0)
  assert_true near.call(pl.matrix[3], 0.5)
  assert_equal [["OffsetMatrix", [125.0, 0.0, 0.0]]], pl.space("matrixtransform")
  pl.advance(1.0)
  assert_true near.call(pl.matrix[3], 0.0)
  assert_equal [["OffsetMatrix", [100.0, 0.0, 0.0]]], pl.space("matrixtransform")
  # Set at once it is the matrix itself.
  pl = Renpy::ATL.new([Renpy::ATL.parse_line("matrixcolor SplineMatrix(BrightnessMatrix(0.5), [0.0, 1.0, 0.0])")], "e", 1280, 720, 9, 9)
  assert_true near.call(pl.advance(0.0).matrix[3], 0.5)
end

assert "Renpy::JsonText reads what a glTF file holds" do
  v = Renpy::JsonText.parse(" { \"a\" : [1, -2.5, 1e3, true, null], \"b\\n\\u0041\": {}, \"c\": [] } ")
  assert_equal [1, -2.5, 1000.0, true, nil], v["a"]
  assert_equal [{}, []], [v["b\nA"], v["c"]]
  ["{", "[1 2]", "[tru]", "{} x", "[01e]", "\"a", ("[" * 200)].each { |t| assert_raise(Renpy::ExprError) { Renpy::JsonText.parse(t) } }
end

assert "Renpy::Gltf places a scene's meshes" do
  doc = lambda do |more|
    "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}]," \
      "\"nodes\":[{\"translation\":[10,0,0],\"rotation\":[0,0,0.70710678,0.70710678],\"children\":[1]},{\"mesh\":0,\"scale\":[2,2,2]}]," \
      "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1,\"material\":0}]}]," \
      "\"materials\":[{\"doubleSided\":true,\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,0,0,1]}}]," \
      "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\",\"min\":[0,0,0],\"max\":[1,1,0]}," \
      "{\"bufferView\":0,\"byteOffset\":36,\"componentType\":5121,\"count\":3,\"type\":\"SCALAR\"}]," \
      "\"bufferViews\":[{\"buffer\":0,\"byteLength\":40}],\"buffers\":[{\"byteLength\":40#{more}}]}"
  end
  bin = [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0].pack("e*") + [0, 1, 2, 0].pack("C*")
  json = doc.call("")
  json += " " * (-json.size % 4)
  glb = "glTF" + [2, 12 + 8 + json.size + 8 + 40].pack("V*") + [json.size].pack("V") + "JSON" + json + [40].pack("V") + "BIN\0" + bin
  g = Renpy::Gltf.new(glb) { |_uri| raise "nothing beside it" }
  assert_equal 1, g.meshes.size
  q = g.meshes[0]
  assert_equal [true, [1.0, 0.0, 0.0, 1.0], nil, nil, 0], [q[:both], q[:color], q[:image], q[:uv], q[:form]]
  assert_equal [[0, 0, 5126, 3, 3], [36, 0, 5121, 1, 3]], [q[:position][1..], q[:index][1..]]
  # Twice the size, turned a quarter and moved.
  assert_equal [10.0, 2.0, 0.0, 1.0], Renpy::Model.moved(q[:matrix], [1, 0, 0]).map { |v| v.round(3) }
  assert_equal [[8.0, 0.0, 0.0], [10.0, 2.0, 0.0]], g.box.map { |p| p.map { |v| v.round(3) } }
  asked = nil
  assert_equal 1, Renpy::Gltf.new(doc.call(",\"uri\":\"a%20b.bin\"")) { |uri| asked = uri; bin }.meshes.size
  assert_equal "a b.bin", asked
  assert_equal 1, Renpy::Gltf.new(doc.call(",\"uri\":\"data:application/octet-stream;base64,#{[bin].pack('m0')}\"")).meshes.size
  assert_raise(Renpy::ExprError) { Renpy::Gltf.new(json) }
  assert_raise(Renpy::ExprError) { Renpy::Gltf.new(json.sub("\"scene\":0", "\"extensionsRequired\":[\"KHR_draco_mesh_compression\"]")) }
end

assert "Renpy::Gltf reads a material as a shader's uniforms" do
  mat = "{\"alphaCutoff\":0.25,\"emissiveFactor\":[0,0.5,0],\"emissiveTexture\":{\"index\":1}," \
        "\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,0.5,0,0.5],\"roughnessFactor\":0.5,\"baseColorTexture\":{\"index\":0}}," \
        "\"extensions\":{\"KHR_materials_specular\":{\"specularFactor\":0.5}}}"
  doc = "{\"asset\":{\"version\":\"2.0\"},\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0}]," \
        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"material\":0},{\"attributes\":{\"POSITION\":0}}]}]," \
        "\"materials\":[#{mat}],\"textures\":[{\"source\":3},{\"source\":2}]," \
        "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\",\"min\":[0,0,0],\"max\":[1,1,0]}]," \
        "\"bufferViews\":[{\"buffer\":0,\"byteLength\":36}],\"buffers\":[{\"byteLength\":36,\"uri\":\"b.bin\"}]}"
  a, b = Renpy::Gltf.new(doc) { |_uri| "\0" * 36 }.meshes
  look = a[:look]
  assert_equal [[1.0, 0.5, 0.0, 0.5], [0.0, 0.5, 0.0, 1.0], [0.25], [250.0]],
               %w[u_color_diffuse u_color_emissive u_material_gltf_alphacutoff u_material_shininess].map { |n| look[n] }
  assert_equal [[1.0, 1.0, 1.0, 1.0], [0.5]], [look["u_color_specular"], look["u_material_specularfactor"]]
  assert_equal({ "u_tex_diffuse" => 3, "u_tex_base_color" => 3, "u_tex_emissive" => 2 }, a[:images])
  assert_equal [[1.0] * 4, nil, {}], [b[:look]["u_color_diffuse"], b[:look]["u_color_specular"], b[:images]]
end

assert "a model's place in GL's clip space" do
  lens = [100.0, 800.0, 10_000.0]
  # 200 beside and 100 below the corner of a 400 x 200 picture at (50, 60),
  # as far as the unscaled plane, then halfway to the eye.
  [[0.0, 1.0], [400.0, 0.5]].each do |z, w|
    at = [250.0 * w, 160.0 * w, z, w]
    m = Renpy::Model.clip(400, 200, 50, 60, lens)
    c = [0, 4, 8, 12].map { |r| (0...4).inject(0.0) { |sum, i| sum + m[r + i] * at[i] } }
    assert_equal [0.0, 0.0], [c[0] / c[3], c[1] / c[3]].map { |v| v.round(6) }
    scale, add = Renpy::Model.depth_line(lens)
    assert_equal (z / w).round(3), ((c[2] / c[3] + 1.0) / 2.0 * scale + add).round(3)
  end
  # The nearest and the farthest seen are the ends of GL's depth.
  a, b = Renpy::Model.depths(lens)
  assert_equal [-1.0, 1.0], [a - b / 0.125, a - b / 12.5].map { |v| v.round(6) }
end

assert "a model's shader: the parts asked for, and what nothing gives" do
  Renpy::Shader.register("t.model", { "variables" => "uniform vec4 u_gone; uniform vec4 u_color_diffuse; uniform mat4 u_model__inverse_transpose;" \
                                                     "attribute vec3 a_normal; varying vec3 v_normal;",
                                      "vertex_200" => "v_normal = (u_model__inverse_transpose * vec4(a_normal, 1.0)).xyz;",
                                      "fragment_200" => "gl_FragColor = u_color_diffuse * u_gone * v_normal.x;" })
  sh = Renpy::Shader.effect(Renpy::Model.program(["t.model"]), { "u_color_diffuse" => [1.0, 1.0, 1.0, 1.0] })
  assert_false sh[1].include?("tex0")
  moved = Renpy::Shader.transposed(Renpy::Stage.mul(Renpy::Stage.offset(5, 6, 7), Renpy::Stage.scale(2, 4, 8)))
  mats = %w[u_transform u_projectionview u_projection u_view].map { |n| [n, Renpy::Shader::IDENTITY] }.to_h
  text = Renpy::Shader.standard(sh, { "tex0" => [4, 4] }, mats.merge({ "u_model" => moved }), [30, 20])
  assert_true text.include?("u_viewport 0 0 30 20\n")
  line = text.split("\n").find { |l| l.start_with?("u_model_LOCAL_inverse_transpose ") }.split(" ")[1..].map(&:to_f)
  assert_equal [0.5, 0.25, 0.125], [line[0], line[5], line[10]]
  assert_equal ["u_gone"], Renpy::Model.missing(sh, text, [])
  assert_false Renpy::Model.moving?(["t.model"], { "u_x" => [1.0] })
  inner = Renpy::ATL.new([[:set, [["u_a", [1.0]], ["u_b", [2.0]]]]], "e", 1280, 720, 0, 0)
  outer = Renpy::ATL.new([[:set, [["shader", ["t.model"]], ["u_a", [5.0]], ["u_c", [3.0]]]]], "e", 1280, 720, 0, 0)
  assert_equal [["t.model"], { "u_a" => [1.0], "u_b" => [2.0], "u_c" => [3.0] }],
               Renpy::Nest.new([inner, outer].each { |pl| pl.advance(0) }).shading
end

assert "GLTFModel and Mesh2 as Python makes them" do
  v = Renpy::Expr.value("GLTFModel(\"m.glb\", shader=\"renpy.texture\", zoom=2)", {})
  assert_equal ["GLTFModel", "m.glb", 2.0], [v.data[:type], v.data[:file], v.data[:zoom]]
  assert_true Renpy::Model.plain?(v.data[:shaders])
  assert_raise(Renpy::ExprError) { Renpy::Model.call("GLTFModel", ["m.glb"], {}) }
  assert_raise(Renpy::ExprError) { Renpy::Model.call("GLTFModel", ["m.glb", "a"], { "color" => 1 }) }
  assert_raise(Renpy::ExprError) { Renpy::Model.call("GLTFModel", ["m.glb", "a"], { "u_x" => nil }) }
  assert_equal({ "u_x" => [1.0, 2.0] }, Renpy::Model.call("GLTFModel", ["m.glb", "a"], { "u_x" => [1, 2] }).data[:uniforms])
  m = Renpy::Expr.value("renpy.gl2.gl2mesh2.Mesh2.texture_grid_mesh(3, 4, 0, 0, 100, 50, 0.0, 0.0, 1.0, 0.5)", {})
  assert_equal [[3, 4], [0, 0, 100, 50], [0.0, 0.0, 1.0, 0.5]], [m.data[:grid], m.data[:at], m.data[:tex]]
  st = {}
  Renpy::Python.run([[0, "from renpy.gl2.gl2mesh2 import Mesh2"], [0, "q = Mesh2.rectangle(0, 0, 10, 20)"]], st)
  assert_equal [0, 0, 10, 20], st["q"].data[:at]
  r = Renpy::PyLib.new_render(100, 50)
  Renpy::PyLib.setattr(r, "mesh", m)
  assert_equal m.data, r.data[:mesh]
  # A surface's normal turns with it, whatever its scale.
  c = Renpy::Model.cofactors(Renpy::Stage.mul(Renpy::Stage.rotate(0, 90, 0), Renpy::Stage.scale(1, 5, 1)))
  assert_equal [5.0, 0.0, 0.0], [c[2], c[5], c[8]].map { |x| x.round(3) }
end

assert "Renpy::Script reads show layer and camera statements" do
  sc = Renpy::Script.parse("label s:\n    show layer master at t\n    camera:\n        xoffset 5\n" \
                           "    camera at t\n    show layer master\n", "c.rpy")
  assert_equal %i[label show_layer camera camera show_layer], sc.stmts.map(&:kind)
  assert_equal ["master at t", "master", "master at t", "master"], sc.stmts[1..].map(&:text)
  assert_equal "c.rpy:3", sc.stmts[2].who
  assert_equal [[:set, [["xoffset", 5]]]], sc.transforms["c.rpy:3"]
  assert_equal [], sc.unknowns
end

assert "Renpy layeredimage places and scales layers by their properties" do
  sc = Renpy::Script.parse("layeredimage hero:\n    always \"base.png\" pos (10, 0.5) zoom 0.5\n" \
                           "    group face yoffset 4:\n        attribute calm default xoffset -2\n" \
                           "        attribute angry \"angry.png\" blur 2\n", "li.rpy")
  assert_equal [["li.rpy", 5, "layeredimage hero: blur 2 not applied"]], sc.unknowns
  pr = ImageProject.new({ "hero_face_calm" => "calm.png" }, "/nonexistent", {}, sc.layered)
  base, calm = Renpy.image_spec(pr, "hero")[1]
  assert_equal [:place, [:transform, [:file, "game/base.png"], { "zoom" => 0.5 }, []], { "xpos" => 10, "ypos" => 0.5, "zoom" => 0.5 }], base
  assert_equal [:place, [:file, "game/calm.png"], { "yoffset" => 4, "xoffset" => -2 }], calm
  assert_nil Renpy.image_unsupported(Renpy.image_spec(pr, "hero"))
  assert_equal [:file, "game/angry.png"], Renpy.image_spec(pr, "hero angry")[1][1][1]
end

assert "Renpy layeredimage: groups, defaults, conditions and the drawn layers" do
  sc = Renpy::Script.parse("layeredimage hero:\n    always:\n        \"base.png\"\n    group face:\n" \
                           "        attribute calm default:\n            \"calm.png\"\n        attribute angry \"angry.png\"\n" \
                           "    attribute hat if_not [\"angry\"]\n    attribute glow when angry and not hat:\n" \
                           "        \"glow.png\"\n    if mood > 1:\n        \"tear.png\"\n    else:\n        null\n" \
                           "    xalign 0.5\n", "li.rpy")
  li = sc.layered["hero"]
  assert_equal %w[always attribute attribute attribute attribute if], li.map { |l| l["kind"] }
  assert_equal [["li.rpy", 15, "layeredimage hero: xalign 0.5 not read"]], sc.unknowns
  pr = ImageProject.new({}, "/nonexistent", {}, sc.layered)
  f = lambda { |n| [:file, "game/#{n}"] }
  assert_equal [:layers, [f.call("base.png"), f.call("calm.png"), [:choose, [["mood > 1", f.call("tear.png")], [nil, [:layers, []]]]]]],
               Renpy.image_spec(pr, "hero")
  assert_equal [f.call("base.png"), f.call("angry.png"), f.call("glow.png")], Renpy.image_spec(pr, "hero angry glow")[1][0, 3]
  # glow's `when` and hat's if_not both fail: only the face is drawn.
  assert_equal [f.call("base.png"), f.call("angry.png")], Renpy.image_spec(pr, "hero angry glow hat")[1][0, 2]
  assert_equal :choose, Renpy.image_spec(pr, "hero angry glow hat")[1][2][0]
  hat = Renpy.image_spec(pr, "hero calm hat")
  assert_equal [:unsupported, "no image \"hero_hat\""], hat[1][2]
  assert_equal [:unsupported, "layeredimage hero: unknown attribute sad"], Renpy.image_spec(pr, "hero sad")
  assert_equal "hero angry hat", Renpy.resolve_attributes(pr, [], "hero", ["angry"], "hero calm hat")
  assert_nil Renpy.resolve_attributes(pr, [], "hero", ["calm", "angry"], nil)
  assert_true Renpy.when_holds?("(a or b) and not c", ["b"])
  assert_false Renpy.when_holds?("(a or b) and not c", %w[a c])
end

assert('Ren\'Py caret blink and font preferences') do
  store = {}
  # Shown a whole 1.0 s period, then off and on each 0.5 s (30 frames).
  assert_equal [true, true, false, true, false], [0, 59, 60, 90, 120].map { |t| RenpyVN.caret_shown?(store, t) }
  store["config.input_caret_blink"] = false
  assert_true RenpyVN.caret_shown?(store, 60)
  store["config.input_caret_blink"] = 0.5
  assert_equal [true, false, true], [29, 30, 45].map { |t| RenpyVN.caret_shown?(store, t) }
  assert_equal [1.0, 28], [Renpy.font_scale(store), Renpy.scaled_row(store, 28)]
  store["persistent._preferences.font_size"] = 1.5
  store["preferences.font_line_spacing"] = 0.5
  assert_equal [1.5, 21], [Renpy.font_scale(store), Renpy.scaled_row(store, 28)]
end

assert "Renpy::Script drops a byte order mark, test scripts, pass and say ids" do
  sc = Renpy::Script.parse("\xEF\xBB\xBFlabel start:\n    pass\n    e \"Hi.\" id start_1a2b\n" \
                           "testsuite all:\n    testcase one:\n        advance\n" \
                           "image pair = Composite((20, 10),\n    (0, 0), \"a.png\")\n")
  assert_equal [:label, :say, :unknown, :image], sc.stmts.map(&:kind)
  assert_equal ["e", "Hi."], [sc.stmts[1].who, sc.stmts[1].text]
  assert_equal "testsuite all: test script, not run", sc.stmts[2].text
  assert_equal "Composite((20, 10),\n    (0, 0), \"a.png\")", sc.images["pair"]
  pr = ImageProject.new({}, "/nonexistent", {}, {})
  assert_equal [:solid, "#000"], Renpy.image_spec(pr, "black")
end

assert "Renpy creator-defined statements: a script block runs in line, others are skipped" do
  defs = "python early:\n    renpy.register_statement(\"note\", parse=p, execute=x, block=\"script\")\n" \
         "    renpy.register_statement('show note',\n        parse=p)\n" \
         "    renpy.register_statement(\"raw\", parse=p, block=True)\n"
  cds = Renpy.cds_scan(defs, {})
  assert_equal({ "note" => "script", "show note" => nil, "raw" => "True" }, cds)
  sc = Renpy::Script.parse("label start:\n    note big:\n        \"inside\"\n    show note one two\n" \
                           "    raw:\n        anything here\n    notes \"x\"\n", "t.rpy", cds)
  assert_equal [:label, :custom, :say, :custom, :custom, :say], sc.stmts.map(&:kind)
  assert_equal ["note", "big:"], [sc.stmts[1].who, sc.stmts[1].text]
  assert_equal ["show note", "one two"], [sc.stmts[3].who, sc.stmts[3].text]
  assert_equal "notes", sc.stmts[5].who
  assert_nil Renpy::Expr.value("renpy.register_statement('note', block='script')", {})
end

assert "Renpy statement lexer consumes tokens and leaves unmatched input intact" do
  store = { "l" => Renpy::Lexer.for_statement(1, "at 42: some text", nil, nil) }
  assert_nil Renpy::Expr.value("l.keyword('after')", store)
  assert_equal "at", Renpy::Expr.value("l.require(l.word)", store)
  assert_equal "42", Renpy::Expr.value("l.integer()", store)
  assert_equal ":", Renpy::Expr.value("l.require(':')", store)
  assert_false Renpy::Expr.value("l.eol()", store)
  assert_equal "some text", Renpy::Expr.value("l.rest()", store)
  assert_true Renpy::Expr.value("l.eol()", store)
end

assert "Renpy::Script reads a say's arguments and comments inside brackets" do
  sc = Renpy::Script.parse(<<RPY)
label a:
    e "one (1)" (bounce=True, kind=("x", 2))
    e happy "two" (interact=False) with dissolve
    "three" (a=1)
$ v = f(1, # it's one, a=
    # b=2,
    c=3)
RPY
  says = sc.stmts.select { |s| s.kind == :say }
  assert_equal ["one (1)", "two", "three"], says.map(&:text)
  assert_equal [[], [], nil, 'bounce=True, kind=("x", 2)'], says[0].attrs
  assert_equal [["happy"], [], "dissolve", "interact=False"], says[1].attrs
  assert_nil says[2].who
  assert_equal "f(1,\n    c=3)", sc.stmts.last.who.to_s
end

assert "Renpy statement lexer reads blocks, expressions and arguments" do
  block = [[2, 4, "one:"], [3, 8, "'in one'"], [4, 4, "two"]]
  l = Renpy::Lexer.for_statement(1, "a.b[1] + f('x:y') 7.5 (3, k=4): end", block, nil)
  store = { "l" => l, "x" => 5 }
  assert_equal "a.b[1] + f('x:y')", Renpy::Expr.value("l.simple_expression()", store)
  assert_equal "7.5", Renpy::Expr.value("l.float()", store)
  assert_equal [[3], { "k" => 4 }], Renpy::Expr.value("l.arguments().evaluate()", store)
  assert_equal ":", Renpy::Expr.value("l.match(':')", store)
  assert_true Renpy::Expr.value("l.has_block()", store)
  store["b"] = Renpy::Expr.value("l.subblock_lexer()", store)
  assert_equal "", Renpy::Expr.value("b.rest()", store)
  assert_true Renpy::Expr.value("b.advance()", store)
  assert_equal "one:", Renpy::Expr.value("b.rest()", store)
  assert_equal "'in one'\n", Renpy::Expr.value("b.python_block()", store)
  assert_true Renpy::Expr.value("b.advance()", store)
  assert_equal "two", Renpy::Expr.value("b.name()", store)
  assert_false Renpy::Expr.value("b.advance()", store)
end

assert "Renpy::Compiled keeps creator-defined statements with their lines" do
  code = rpyc_node("PyCode", "source" => "renpy.register_statement('raw', parse=p, block=True)\nrenpy.register_statement('run', block='script')")
  nodes = [rpyc_node("EarlyPython", "code" => code, "hide" => false),
           rpyc_node("UserStatement", "line" => "raw big:", "block" => [["t.rpy", 2, "one:", [["t.rpy", 3, "two", []]]]], "linenumber" => 1),
           rpyc_node("UserStatement", "line" => "run", "code_block" => [rpyc_node("Say", "who" => nil, "what" => "in")], "linenumber" => 4)]
  sc = Renpy::Compiled.new(nodes)
  raw, run, say = sc.stmts.last(3)
  assert_equal [:custom, "raw", "big:"], [raw.kind, raw.who, raw.text]
  assert_equal ["one:", "two"], raw.block.map { |l| l[2] }
  assert_true raw.block[0][1] < raw.block[1][1]
  assert_equal [:custom, "run", nil], [run.kind, run.who, run.block]
  assert_equal [:say, "in"], [say.kind, say.text]
end

assert "Renpy::ATL plays parallel bodies side by side and ends with the last" do
  sc = Renpy::Script.parse("transform both:\n    parallel:\n        xpos 0 xanchor 0\n        linear 1.0 xpos 100\n" \
                           "    parallel:\n        alpha 1.0\n        linear 0.5 alpha 0.0\n        repeat 2\n    ypos 50 yanchor 0\n")
  assert_equal [], sc.unknowns
  ins = sc.transforms["both"]
  assert_equal :parallel, ins[0][0]
  assert_equal 2, ins[0][1].size
  assert_equal [:repeat, 2, 0], ins[0][1][1][2]
  pl = Renpy::ATL.new(ins, "p", 1280, 720, 10, 10).advance(0.0)
  pl.advance(0.25)
  assert_equal [25, 128], [pl.sprite[0], pl.sprite[2]]
  pl.advance(0.5)
  assert_equal [75, 128], [pl.sprite[0], pl.sprite[2]]
  assert_false pl.done?
  pl.advance(0.5)
  assert_true pl.done?
  assert_equal [100, 50, 0], pl.sprite[0, 3]
end

assert "Renpy::ATL sizes, tiles, pans and cuts as Ren'Py does" do
  play = lambda do |text, t = 0.0|
    ins, bad = Renpy::ATL.parse(text.split("\n").each_with_index.map { |l, i| [i + 1, 4, l] })
    assert_equal [], bad
    pl = Renpy::ATL.new(ins, "e", 1280, 720, 200, 100, "topleft").advance(0.0)
    t > 0 ? pl.advance(t) : pl
  end
  scale = lambda do |text|
    pl = play.call(text)
    [pl.zoom_x, pl.zoom_y]
  end
  assert_equal [2.0, 0.5], scale.call("xysize (400, 50)")
  assert_equal [3.2, 1.0], scale.call("xsize 0.5")
  assert_equal [2.0, 2.0], scale.call('xysize (400, 300) fit "contain"')
  assert_equal [3.0, 3.0], scale.call('xysize (400, 300) fit "cover"')
  assert_equal [1.0, 1.0], scale.call('xysize (400, 300) fit "scale-down"')
  assert_equal [1.0, 1.0], scale.call('xysize (100, 50) fit "scale-up"')
  assert_equal [6.4, 6.4], scale.call('fit "contain"')
  assert_equal [2.0, 2.0], scale.call("size (None, 200) xsize 400")
  assert_equal [0.5, 0.5], scale.call("maxsize (100, 100)")
  assert_equal [1.0, 1.0], scale.call("xysize (400, 50)\nxysize None")
  # The anchor is a point of the resized picture.
  assert_equal [440, 335], play.call("align (0.5, 0.5) xysize (400, 50)").sprite[0, 2]
  # A cut picture is placed by the size of the cut.
  pl = play.call("align (1.0, 1.0) corner1 (0.25, 10) corner2 (150, 0.5)")
  assert_equal [[50, 10, 100, 40], [1180, 680]], [pl.sprite[5], pl.sprite[0, 2]]
  assert_equal [2, 10, 51, 50], play.call("crop (1.6, 10, 50.7, 50) crop_relative False").sprite[5]
  assert_equal 0, play.call("crop (0, 0, 0, 100)").sprite[2]
  assert_equal [400, 200, [[0, 0], [200, 0], [0, 100], [200, 100]]], play.call("xtile 2 ytile 2").layout
  assert_equal [200, 100, [[-50, 0], [150, 0]]], play.call("linear 2.0 xpan 180", 1.0).layout
  assert_nil play.call("xpan 90\nxpan None").layout
  assert_equal [0, 307, 511], %w[0.0 0.2 1.0].map { |v| play.call("additive #{v}").blend_type }
  assert_equal [10, 511, 384], ['blend "min"', "gl_blend_func (GL_FUNC_ADD, GL_ONE, GL_ONE, GL_FUNC_ADD, GL_ZERO, GL_ONE)",
                              'blend "normal" additive 0.5'].map { |v| play.call(v).blend_type }
  assert_equal [nil, true, false], ["zoom 2.0", "nearest True", "nearest False"].map { |v| play.call(v).nearest }
  assert_equal [false, true], [play.call("show_cancels_hide False").cancels_hide?, play.call("zoom 1.0").cancels_hide?]
  # Four frames a second: 0.3 s in is the frame of 0.25, 0.4 s that of 0.5.
  assert_equal 25.0, play.call("fps 4\nlinear 1.0 xoffset 100", 0.3).placement[0] - 100
  assert_equal 50.0, play.call("fps 4\nlinear 1.0 xoffset 100", 0.4).placement[0] - 100
  assert_equal [640, 320], play.call("xycenter (740, 370)").sprite[0, 2]
end

assert "Renpy::ATL#resize tiles the child at its new size" do
  pl = Renpy::ATL.new(Renpy::ATL.parse([[1, 4, "xtile 2"]])[0], "e", 1280, 720, 100, 50).advance(0.0)
  pl.resize(60, 40)
  assert_equal [120, 40, [[0, 0], [60, 0]]], pl.layout
end

assert "Renpy::ATL reads a warper's properties from a block" do
  lines = [[1, 4, "linear 1.0 zoom 2.0:"], [2, 8, "xpos 100 ypos 50"], [3, 8, "pass"], [4, 8, "alpha 0.5"], [5, 4, "ease 0.5:"], [6, 8, "xpos 0"],
           [7, 4, "repeat"]]
  flat = [[1, 4, "linear 1.0 zoom 2.0 xpos 100 ypos 50 alpha 0.5"], [5, 4, "ease 0.5 xpos 0"], [7, 4, "repeat"]]
  assert_equal Renpy::ATL.parse(flat), Renpy::ATL.parse(lines)
  assert_equal [], Renpy::ATL.parse(lines)[1]
  assert_equal [[1, "linear 1.0 bogus 3"]], Renpy::ATL.parse([[1, 4, "linear 1.0:"], [2, 8, "bogus 3"]])[1]
end

assert "Renpy::Nest gives the stage the inner culling and all of the zoom" do
  nest = Renpy::Nest.new(["zoom 2.0", 'gl_cull_face "cw" zoom 0.5', 'gl_cull_face "ccw"'].map do |t|
    Renpy::ATL.new(Renpy::ATL.parse([[1, 4, t]])[0], "e", 1280, 720, 200, 100)
  end).advance(0.0)
  assert_equal ["cw", nil, 1.0], [nest.space("gl_cull_face"), nest.space("gl_depth"), nest.zoom]
end

assert "Renpy::Nest combines additive shares and takes the inner blend and nearest" do
  nest = lambda do |*texts|
    Renpy::Nest.new(texts.map do |t|
      Renpy::ATL.new(Renpy::ATL.parse([[1, 4, t]])[0], "e", 1280, 720, 200, 100)
    end).advance(0.0)
  end
  assert_equal 0, nest.call("zoom 2.0", "zoom 0.5").blend_type
  assert_equal 256 + 191, nest.call("additive 0.5", "additive 0.5").blend_type
  assert_equal 10, nest.call('blend "min"', 'blend "max" additive 1.0').blend_type
  assert_equal [nil, false, true], [nest.call("zoom 2.0", "zoom 0.5").nearest, nest.call("nearest False", "nearest True").nearest,
                                    nest.call("zoom 2.0", "nearest True").nearest]
end

assert "Renpy::Nest puts one transform around another" do
  nest = lambda do |*texts|
    Renpy::Nest.new(texts.map do |t|
      ins, bad = Renpy::ATL.parse(t.split("\n").each_with_index.map { |l, i| [i + 1, 4, l] })
      assert_equal [], bad
      Renpy::ATL.new(ins, "e", 1280, 720, 200, 100, "topleft")
    end).advance(0.0)
  end
  # Where the last pass puts the corners of its picture on the layer.
  spans = lambda do |n|
    ps = n.passes(200, 100)
    l = ps.last
    m = Renpy::Stage.plane(l[:m], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0])
    pts = [[0, 0], [l[:w], l[:h]]].map { |u, v| Renpy::Stage.point(m, u, v)[0, 2].map { |c| c.round(3) } }
    [ps.size, pts.flatten]
  end
  # Zooms multiply, offsets add; the outer position wins, the inner anchor stays.
  n = nest.call("align (0.5, 1.0) zoom 2.0 xoffset 5 alpha 0.5", "xpos 600 zoom 0.5 xoffset 10 alpha 0.5")
  assert_equal [1, [515.0, 620.0, 715.0, 720.0]], spans.call(n)
  assert_equal 0.25, n.alpha
  # An outer cut is one of the zoomed box: here the picture's right half.
  n = nest.call("zoom 2.0", "crop (200, 0, 200, 200) pos (50, 60)")
  assert_equal [1, [50.0, 60.0, 250.0, 260.0]], spans.call(n)
  assert_equal [100, 0, 100, 100], n.passes(200, 100).last[:cut]
  # Cut twice: the second counts from the first.
  assert_equal [15, 10, 20, 30], nest.call("crop (10, 10, 50, 50)", "crop (5, 0, 20, 30)").passes(200, 100).last[:cut]
  # A cut of a turned box, and tiling a zoomed one, take a picture between.
  n = nest.call("rotate 90 rotate_pad False", "crop (0, 0, 100, 50)")
  assert_equal [2, [0.0, 0.0, 100.0, 50.0]], spans.call(n)
  assert_equal [100, 200], [n.passes(200, 100)[0][:bw], n.passes(200, 100)[0][:bh]]
  n = nest.call("zoom 0.5", "xtile 2")
  assert_equal [2, [0.0, 0.0, 200.0, 50.0]], spans.call(n)
  assert_equal [200, 50, [[0, 0], [100, 0]]], n.passes(200, 100).last[:fx][3]
  # Turns add up; a stretch over a turn is for the stage.
  m = nest.call("rotate 30", "rotate 60").passes(200, 100).last[:m]
  assert_equal [0.0, 1.0], [m[0].round(6), m[4].round(6)]
  # An outer move starts where the inner one put the image.
  n = nest.call("pos (100, 0)", "linear 1.0 xpos 300")
  n.advance(0.5)
  assert_equal [1, [200.0, 0.0, 400.0, 100.0]], spans.call(n)
  # Each hears the events; the image hides once the slowest handler ends.
  ins = Renpy::ATL.parse([[1, 4, "on hide:"], [2, 8, "linear 1.0 alpha 0.0"]])[0]
  n = Renpy::Nest.new([ins, [[:set, [["zoom", 2.0]]]]].map { |b| Renpy::ATL.new(b, "e", 1280, 720, 200, 100) }).advance(0.0)
  assert_equal [true, 1.0], [n.event("hide"), n.alpha]
  assert_equal [true, 0.5], [n.advance(0.5).hiding?, n.alpha]
  assert_equal false, n.advance(0.6).hiding?
end

assert "Renpy::Nest draws a contains child through the transforms around it" do
  pl = lambda do |text, w = 200, h = 100, from = "topleft"|
    Renpy::ATL.new(Renpy::ATL.parse(text.split("\n").each_with_index.map { |l, i| [i + 1, l[/\A */].size, l.strip] })[0], "e", 1280, 720, w, h, from)
  end
  at = lambda do |kid|
    last = kid.passes(200, 100).last
    [[0, 0], [last[:w], last[:h]]].flat_map { |x, y| Renpy::Stage.point(Renpy::Stage.plane(last[:m], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]), x, y)[0, 2] }.map { |v| v.round(3) }
  end
  # The child stands in a box as big as the screen, which its parent moves.
  outer = Renpy::Nest.new([pl.call("contains:\n  \"a\"").take(Renpy::ATL.kept_place("default", 1280, 720)), pl.call("zoom 0.5 alpha 0.5 additive 0.5")]).advance(0.0)
  kid = Renpy::Nest.new([pl.call("pos (100, 60) alpha 0.5")], outer).advance(0.0)
  assert_equal [370.0, 390.0, 470.0, 440.0], at.call(kid)
  assert_equal [0.25, 0.5], [kid.alpha, kid.additive]
  # A cut is a part of that box, also by a transform further out.
  cut = Renpy::Nest.new([pl.call("contains:\n  \"a\""), pl.call("crop (0.0, 0.0, 0.125, 0.5)")]).advance(0.0)
  assert_equal [100.0, 60.0, 160.0, 160.0], at.call(Renpy::Nest.new([pl.call("pos (100, 60)")], cut).advance(0.0))
  # xysize is also the size the box has, and here what it is drawn at.
  sized = Renpy::Nest.new([pl.call("contains:\n  \"a\""), pl.call("zoom 0.5"), pl.call("xysize (300, 200)")]).advance(0.0)
  assert_equal [300, 200], sized.room
  small = Renpy::ATL.new([[:set, [["xpos", 0.5]]]], "e", *sized.room, 200, 100, "topleft")
  assert_equal [150.0, 0.0, 350.0, 100.0], at.call(Renpy::Nest.new([small], sized).advance(0.0))
  # Boxes in boxes.
  twice = Renpy::Nest.new([pl.call("zoom 0.5")], Renpy::Nest.new([pl.call("zoom 0.5 xpos 100")]).advance(0.0))
  assert_equal [100.0, 0.0, 150.0, 25.0], at.call(Renpy::Nest.new([pl.call("pass")], twice.advance(0.0)).advance(0.0))
end

assert "Renpy::Stage.slice tells what is left without a lens" do
  got = [[0.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 0.0, 100.0], [0.0, 0.5, -10.0], [0.01, 0.0, 1.5]].map { |z| Renpy::Stage.slice(z, 200, 100) }
  assert_equal [:whole, :whole, :none, :part, :none], got
end

assert "Renpy::ATL hands its state to the transform after it" do
  mk = ->(pairs) { Renpy::ATL.new([[:set, pairs]], "e", 1280, 720, 200, 100) }
  first = mk.call([["zoom", 0.5], ["xpos", 100], ["yanchor", 10]]).advance(0.0)
  kept = first.kept(first.placed(200, 100).merge("xanchor" => [:both, 4.0, 0.5]))
  # As a save slot writes it and reads it back.
  kept = Renpy::Expr.value(Renpy::Expr.dump(kept), {})
  nxt = mk.call([["ypos", 30]]).take(kept).advance(0.0)
  assert_equal 0.5, nxt.zoom
  at = Renpy::Nest.around(nil, nxt, 200, 100)
  assert_equal [100, 30, [:both, 4.0, 0.5], [:px, 10.0]], [at["xpos"], at["ypos"], at["xanchor"], at["yanchor"]]
  # A place alone brings nothing else, and is asked for last.
  moved = mk.call([["xpos", 7]]).take(kept, true).advance(0.0)
  assert_equal [1.0, 7], [moved.zoom, Renpy::Nest.around(nil, moved, 200, 100)["xpos"]]
end

assert "Renpy::ATL runs a property through its knots" do
  play = lambda do |text, t|
    ins, bad = Renpy::ATL.parse([[1, 4, text]])
    assert_equal [], bad
    pd = Renpy::ATL.new(ins, "e", 1000, 1000, 0, 0, "topleft").advance(0.0).advance(t).placed(0, 0)
    [pd["xpos"], pd["ypos"]].map(&:to_f)
  end
  assert_equal [100.0, 0.0], play.call("linear 1.0 xpos 200", 0.5)
  assert_equal [150.0, 50.0], play.call("linear 1.0 pos (200, 0) knot (200, 100)", 0.5)
  assert_equal [175.0, 0.0], play.call("linear 1.0 xpos 200 knot 200 knot 200 alpha 1.0", 0.5)
  assert_equal [200.0, 0.0], play.call("linear 1.0 xpos 200 knot 10 knot 90 knot 50", 1.0)
  # Three knots: halfway is the middle one.
  assert_equal [90.0, 0.0], play.call("linear 1.0 xpos 200 knot 10 knot 90 knot 50", 0.5)
  assert_nil Renpy::ATL.parse_line("linear 1.0 knot 3")
end

assert "Renpy::ATL interpolates crop from the whole image" do
  sc = Renpy::Script.parse("transform c:\n    linear 1.0 crop (10, 20, 30, 40)\n")
  pl = Renpy::ATL.new(sc.transforms["c"], "c", 1280, 720, 100, 60).advance(0.0)
  assert_equal [5, 10, 65, 50], pl.advance(0.5).sprite[5]
  assert_equal [10, 20, 30, 40], pl.advance(0.5).sprite[5]
end

assert "Renpy::ATL choice picks by weight under a seeded RNG" do
  sc = Renpy::Script.parse("transform pick:\n    choice:\n        xpos 1\n    choice 3.0:\n        xpos 2\n" \
                           "    choice 0:\n        xpos 3\n    pause 0.1\n    repeat\n")
  ins = sc.transforms["pick"]
  assert_equal [1.0, 3.0, 0.0], ins[0][1].map { |w, _| w }
  run = lambda do
    Renpy::ATL.seed(7)
    pl = Renpy::ATL.new(ins, "c", 1280, 720, 0, 0).advance(0.0)
    (0...40).map { pl.advance(0.1).sprite[0] }
  end
  a = run.call
  assert_equal a, run.call
  Renpy::ATL.seed(nil)
  assert_false a.include?(3)
  assert_true a.count(2) > a.count(1)
end

assert "Renpy::ATL on: show, replace, hide held until its handler ends, event and default" do
  sc = Renpy::Script.parse("transform fade:\n    on show, replace:\n        alpha 0.0\n        linear 1.0 alpha 1.0\n" \
                           "    on hide:\n        linear 0.5 alpha 0.0\n" \
                           "transform ev:\n    on start:\n        event go\n    on go:\n        xpos 5\n    on default:\n        ypos 7\n")
  ins = sc.transforms["fade"]
  assert_equal %w[hide replace show], ins[0][1].keys.sort
  pl = Renpy::ATL.new(ins, "f", 1280, 720, 0, 0).advance(0.0)
  assert_equal 0, pl.sprite[2]
  pl.advance(0.5)
  assert_equal 128, pl.sprite[2]
  pl.advance(0.5)
  assert_equal 255, pl.sprite[2]
  assert_false pl.done?
  assert_true pl.event("hide")
  pl.advance(0.25)
  assert_true pl.hiding?
  assert_equal 128, pl.sprite[2]
  pl.advance(0.25)
  assert_false pl.hiding?
  # replace plays the same block; an event with no handler leaves it be.
  rp = Renpy::ATL.new(ins, "f", 1280, 720, 0, 0, "default", "replace").advance(0.0)
  assert_equal 0, rp.sprite[2]
  assert_false Renpy::ATL.new(ins, "f", 1280, 720, 0, 0).advance(0.0).event("idle")
  # A plain transform has no hide handler: the image goes at once.
  assert_false Renpy::ATL.new([[:set, [["alpha", 0.5]]]], "n", 1280, 720, 0, 0).advance(0.0).event("hide")
  e = Renpy::ATL.new(Renpy::ATL.bind(sc.transforms["ev"], [], {}, "ev"), "e", 1280, 720, 0, 0, "default", "start").advance(0.0)
  assert_equal [5, 7], e.sprite[0, 2]
  assert_equal "hover", Renpy::ATL.handler_for({ "hover" => [] }, "selected_hover")
end

assert "Renpy::ATL reads block, on show, subpixel, xcenter, pass and parameter expressions" do
  sc = Renpy::Script.parse("transform blink(c=1.0):\n    alpha .5\n    block:\n        linear .2 alpha 1.0\n" \
                           "        pause (c - .4)\n        subpixel True\n        repeat\n" \
                           "transform appear:\n    on show:\n        xcenter .25\n        pass\n    on hide:\n        alpha 0\n")
  assert_equal [[:params, "c=1.0"], [:set, [["alpha", 0.5]]],
                [:interp, "linear", 0.2, [["alpha", 1.0]], "linear .2 alpha 1.0"],
                [:pause, [:expr, "c - .4"]], [:pass], [:repeat, nil, 1]], sc.transforms["blink"]
  assert_equal [[:on, { "show" => [[:set, [["xpos", 0.25], ["xanchor", 0.5]]], [:pass]],
                        "hide" => [[:set, [["alpha", 0]]]] }]], sc.transforms["appear"]
  assert_equal [], sc.unknowns
  bound = Renpy::ATL.bind(sc.transforms["blink"], [], { "c" => 1.4 }, "blink")
  assert_true((bound[2][1] - 1.0).abs < 1e-9)
  # The repeat goes back to the block's start, not the transform's: alpha
  # 0.5 is set once, and the loop fades from where the last pass left it.
  pl = Renpy::ATL.new(bound, "b", 1280, 720, 10, 10).advance(0.0)
  pl.advance(0.1)
  assert_equal 191, pl.sprite[2]
  pl.advance(1.1)
  assert_false pl.done?
  assert_equal 255, pl.sprite[2]
  pl.advance(0.1)
  assert_equal 255, pl.sprite[2]
end

assert "Renpy::ATL.expand moves repeat targets past an inlined transform" do
  ts = { "twice" => [[:pause, 1.0], [:repeat, 2, 0]] }
  assert_equal [[:pass], [:pause, 1.0], [:repeat, 2, 1], [:pause, 0.5], [:repeat, nil, 3]],
               Renpy::ATL.expand([[:pass], [:inherit, "twice"], [:pause, 0.5], [:repeat, nil, 2]], ts)
end

assert "Renpy screens: has side keeps its positions, pass is empty, bare ShowMenu is save" do
  items, = element_items("screen s():\n    frame:\n        pass\n        has side \"c r\"\n" \
                         "        text \"mid\"\n        text \"right\"\n", {})
  assert_equal ["mid", "right"], items.select { |it| it.kind == :text }.map(&:text)
  assert_equal "save", Renpy.show_menu_screen([])
  assert_equal "history", Renpy.show_menu_screen(["\"history\""])
end

assert "Renpy::Python: build.* and choice_for_skipping do nothing; gui.variant runs on a match" do
  st = {}
  Renpy::Python.run([[0, "build.classify('**.bak', None)"], [0, "renpy.choice_for_skipping()"],
                     [0, "ran = []"], [0, "@gui.variant"], [0, "def small():"], [4, "ran.append('small')"],
                     [0, "@gui.variant"], [0, "def pc():"], [4, "ran.append('pc')"]], st)
  assert_equal ["pc"], st["ran"]
end

assert "Renpy imagemap: ground, auto images, hotspots as image buttons and a hotbar" do
  items, = element_items("screen s():\n    imagemap:\n        ypos 5\n        auto \"m %s\"\n        idle \"plain\"\n" \
                         "        hotspot (1, 2, 3, 4) action Return(1) alt \"One\"\n" \
                         "        hotbar (0, 10, 5, 20) value StaticValue(1, 2)\n", {})
  assert_equal [[:image, 0, 5, "m ground"], [:imagebutton, 1, 7, "One"], [:bar, 0, 15, nil]],
               items.map { |it| [it.kind, it.x, it.y, it.text] }
  map = items[1].extra[:map]
  assert_equal ["plain", "m hover", "m selected_idle", "m insensitive"],
               [map["idle"], map["hover"], map["selected_idle"], map["insensitive"]]
  assert_equal ["Return(1)", [1, 2, 3, 4]], [items[1].action, items[1].extra[:crop]]
  assert_equal [true, 1, 2], [items[2].extra[:vertical], items[2].extra[:value], items[2].extra[:range]]
end

assert "Renpy::PyLib re: Python syntax, groups, sub with templates and functions" do
  st = {}
  Renpy::Python.run([[0, "import re"],
                     [0, "rx = re.compile(r'(?P<w>[a-z]+)(\\d)?')"],
                     [0, "m = rx.match('ab1 cd')"],
                     [0, "g = [m.group(), m.group('w'), m.group(2), m.groups(), m.start('w'), m.end(), m.span(2)]"],
                     [0, "s = re.sub(r'(\\w)-(\\w)', r'\\2\\g<1>', 'a-b c-d')"],
                     [0, "f = rx.sub(lambda m: m.group('w').upper(), 'ab1 cd')"],
                     [0, "fa = [re.findall(r'\\d', 'a1b2'), re.findall(r'(\\w)(\\d)', 'a1b2'), re.split(r'[,;]', 'a,b;c', 1)]"],
                     [0, "an = [re.search('b$', 'ab\\n') is not None, re.search('^b', 'a\\nb'), re.search('^b', 'a\\nb', re.M).group()]"],
                     [0, "fm = [re.fullmatch('a+', 'aab'), re.match('b', 'ab'), re.search('B', 'ab', re.I).start(), re.escape('a.b')]"]], st)
  assert_equal ["ab1", "ab", "1", %w[ab 1], 0, 3, [2, 3]], st["g"]
  assert_equal "ba dc", st["s"]
  assert_equal "AB CD", st["f"]
  assert_equal [%w[1 2], [%w[a 1], %w[b 2]], ["a", "b;c"]], st["fa"]
  assert_equal [true, nil, "b"], st["an"]
  assert_equal [nil, nil, 1, "a\\.b"], st["fm"]
end

assert "Imported date constructors keep their class methods through aliases" do
  st = {}
  Renpy::Python.run([[0, "from datetime import date, datetime as dt, timedelta"],
                     [0, "today = date.today"], [0, "d = today()"], [0, "tomorrow = d + timedelta(days=1)"],
                     [0, "days = (tomorrow - d).days"], [0, "weekday = tomorrow.weekday() == (d.weekday() + 1) % 7"],
                     [0, "years = dt.now().year > 2000 and dt.today().year > 2000"],
                     [0, "fixed = date(2024, 2, 29).isoformat()"]], st)
  assert_equal [1, true, true, "2024-02-29"], [st["days"], st["weekday"], st["years"], st["fixed"]]
end

assert "Renpy::PyLib datetime and os.path" do
  st = {}
  Renpy::Python.run([[0, "import datetime, os.path"],
                     [0, "d = datetime.date(2024, 2, 28) + datetime.timedelta(days=2)"],
                     [0, "dt = datetime.datetime(2023, 12, 31, 23, 59, 30) + datetime.timedelta(seconds=45)"],
                     [0, "out = [str(d), d.weekday(), d.strftime('%A %B %d %y %j'), (d - datetime.date(2024, 1, 1)).days]"],
                     [0, "out2 = [str(dt), dt.year, dt.strftime('%H:%M:%S %p'), d < datetime.date(2024, 3, 2), d == datetime.date(2024, 3, 1)]"],
                     [0, "td = datetime.timedelta(hours=1, minutes=30) * 2"],
                     [0, "out3 = [td.seconds, td.total_seconds(), str(td), datetime.date.today().year > 2000]"],
                     [0, "p = [os.path.join('a', 'b/', 'c'), os.path.join('a', '/b'), os.path.split('a/b.c'), os.path.splitext('.rc'), 'HOME' in os.environ]"]], st)
  assert_equal ["2024-03-01", 4, "Friday March 01 24 061", 60], st["out"]
  assert_equal ["2024-01-01 00:00:15", 2024, "00:00:15 AM", true, true], st["out2"]
  assert_equal [10_800, 10_800.0, "3:00:00", true], st["out3"]
  assert_equal ["a/b/c", "/b", ["a", "b.c"], [".rc", ""], false], st["p"]
end

assert("Renpy dynamic callback returns a layered image and redraw delay") do
  st = {}
  Renpy::Python.run([[0, "import math"], [0, "def layers(st, at):"],
                     [4, "a = 1.0 - math.cos(st * math.pi / 2.0)"],
                     [4, "return Composite((64, 32), (2, 3), Transform('icon.png', alpha=a)), 0.0"]], st)
  ok, pair = Renpy::PyLib.screen_call(st["layers"], [1.0, 1.0], st, "layers")
  assert_true ok
  shown, delay = pair
  assert_equal 0.0, delay
  # The callback returns the displayable; what it draws is its Render.
  render = Renpy::PyLib.render(shown, 640, 480, 1.0, st)
  assert_equal 64, render.data[:w]
  child, x, y = render.data[:blits][0]
  assert_equal [2, 3, "icon.png", 255], [x, y, child.data[:image], child.data[:alpha]]
end

assert("Ren'Py platform booleans and renpy.version for the options screen") do
  st = {}
  Renpy::Python.run([[0, "def menu_info():"],
                     [4, "return (renpy.android, renpy.ios, renpy.emscripten, renpy.linux, renpy.windows, renpy.macintosh, renpy.version(True))"]], st)
  ok, pair = Renpy::PyLib.screen_call(st["menu_info"], [], st, "menu_info")
  assert_true ok
  assert_equal [false, false, false, true, false, false, [8, 3, 7]], pair
end

assert("Ren'Py setattr(store, name, value) writes a dynamic store variable") do
  st = {}
  Renpy::Python.run([[0, "def sa():"],
                     [4, "setattr(store, 'music_demo', 'demo.ogg')"],
                     [4, "return music_demo"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["sa"], [], st, "sa")
  assert_true ok
  assert_equal "demo.ogg", ret
end

assert("Ren'Py frozenset() and the gettext identity _() value") do
  st = {}
  Renpy::Python.run([[0, "def fb():"],
                     [4, "fs = frozenset(['a', 'b', 'a'])"],
                     [4, "tr = list(map(_, ['x', 'y']))"],
                     [4, "return (sorted(fs), tr, _('z'))"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["fb"], [], st, "fb")
  assert_true ok
  fs, tr, z = ret
  assert_equal ["a", "b"], fs
  assert_equal ["x", "y"], tr
  assert_equal "z", z
end

assert("Ren'Py partial() binds leading callable arguments") do
  st = {}
  Renpy::Python.run([[0, "def base(a, b, c):"],
                     [4, "return a + b + c"],
                     [0, "def run():"],
                     [4, "p = partial(base, 2, 3)"],
                     [4, "q = partial(base, 1, 2, 3)"],
                     [4, "a = p(10)"],
                     [4, "b = q()"],
                     [4, "return [a, b]"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["run"], [], st, "run")
  assert_true ok
  assert_equal [15, 6], ret
end

assert("Ren'Py partial() stores an unresolved callable lazily instead of skipping") do
  st = {}
  Renpy::Python.run([[0, "def mk():"],
                     [4, "p = partial(SomeUnresolvedCallable, 'x')"],
                     [4, "return p"]], st)
  ok, p = Renpy::PyLib.screen_call(st["mk"], [], st, "mk")
  assert_true ok
  assert_true p.is_a?(Renpy::PyPartial)
  assert_true p.fn.is_a?(Renpy::PyUnresolved)
  assert_equal "SomeUnresolvedCallable", p.fn.name
  assert_equal ["x"], p.args

  # Stored in a known transition's list argument (the KS shape, with a
  # synthetic name): the whole MultipleTransition definition binds to a
  # transition ref rather than skipping on the unresolved callable.
  Renpy::Python.run([[0, "def mk_trans():"],
                     [4, "return MultipleTransition([False, partial(SomeUnresolvedCallable, 'x'), True])"]], st)
  ok, tr = Renpy::PyLib.screen_call(st["mk_trans"], [], st, "mk_trans")
  assert_true ok
  assert_equal :transition, tr.kind
end

assert("Ren'Py an unresolved partial only raises when it is actually invoked") do
  st = {}
  Renpy::Python.run([[0, "def mk():"],
                     [4, "return partial(SomeUnresolvedCallable, 'x')"]], st)
  ok, p = Renpy::PyLib.screen_call(st["mk"], [], st, "mk")
  assert_true ok
  assert_true p.is_a?(Renpy::PyPartial)

  # Invoking the stored callable raises the original NameError (the marker
  # logs [RENPY] with that message first) rather than silently succeeding;
  # definition/binding time above never raises. Headless statement/transition
  # boundaries rescue this narrowly, log and degrade (skip/dissolve).
  raised = nil
  begin
    Renpy::Python.call_value(p, [], [], st)
  rescue Renpy::ExprError => e
    raised = e
  end
  assert_true !raised.nil?
  assert_equal "name 'SomeUnresolvedCallable' is not defined", raised.message
end

assert("Ren'Py achievement module: has reports no unlocks and sync is a no-op") do
  st = {}
  Renpy::Python.run([[0, "def ach():"],
                     [4, "achievement.sync()"],
                     [4, "return achievement.has('ksre.unlock')"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["ach"], [], st, "ach")
  assert_true ok
  assert_equal false, ret
end

assert("Ren'Py list_saved_games returns an empty save list headless") do
  st = {}
  Renpy::Python.run([[0, "def saves():"],
                     [4, "slots = renpy.list_saved_games()"],
                     [4, "return len(slots)"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["saves"], [], st, "saves")
  assert_true ok
  assert_equal 0, ret
end

assert("Ren'Py MouseDisplayable is an accepted empty cursor displayable") do
  st = {}
  Renpy::Python.run([[0, "def mk_mouse():"],
                     [4, "return MouseDisplayable('gui/icons/cursor.png', 8, 8)"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["mk_mouse"], [], st, "mk_mouse")
  assert_true ok
  assert_equal :render, ret.kind
  assert_equal [], ret.data[:blits]
end

assert("Ren'Py Null() is an accepted empty displayable") do
  st = {}
  Renpy::Python.run([[0, "def mk_null():"],
                     [4, "return Null()"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["mk_null"], [], st, "mk_null")
  assert_true ok
  assert_equal :render, ret.kind
  assert_equal 0, ret.data[:w]
  assert_equal [], ret.data[:blits]
end

assert("Ren'Py Tile() mask displayable is an accepted empty render") do
  st = {}
  Renpy::Python.run([[0, "def mk_tile():"],
                     [4, "return ImageDissolve(Tile('gui/trans/wipeh.png'), 0.5, 0)"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["mk_tile"], [], st, "mk_tile")
  assert_true ok
  assert_equal :transition, ret.kind
end

assert("Ren'Py renpy.curry lazily binds in two partial stages") do
  st = {}
  Renpy::Python.run([[0, "def add(a, b):"],
                     [4, "return a + b"],
                     [0, "def mk_curry():"],
                     [4, "c = renpy.curry(add)"],
                     [4, "p = c(2)"],
                     [4, "return p(3)"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["mk_curry"], [], st, "mk_curry")
  assert_true ok
  assert_equal 5, ret
end

assert("Ren'Py unknown direct calls in captured transition arguments defer to placeholders") do
  st = {}
  # The KS residual shape with synthetic names: direct unknown calls inside a
  # known MultipleTransition list must not abort argument evaluation. The
  # outer call binds a :transition ref whose source keeps each deferred call
  # as stable, repr-round-trippable text (headless transition.rb degrades it).
  Renpy::Python.run([[0, "def mk_trans():"],
                     [4, "return MultipleTransition([False, WipeMove(0.5), True, Wait(0), True])"]], st)
  ok, tr = Renpy::PyLib.screen_call(st["mk_trans"], [], st, "mk_trans")
  assert_true ok
  assert_equal :transition, tr.kind
  assert_equal "MultipleTransition([False, WipeMove(0.5), True, Wait(0), True])", tr.src
  assert_true tr.src.include?("WipeMove(0.5)")
  assert_true tr.src.include?("Wait(0)")

  # A game-specific mask/displayable call as a positional ImageDissolve arg is
  # the same image-manipulator/mask pattern and also binds instead of skipping.
  Renpy::Python.run([[0, "def mk_img():"],
                     [4, "return ImageDissolve(WipeMask('gui/trans/wipe.png'), 0.5, 0)"]], st)
  ok2, img = Renpy::PyLib.screen_call(st["mk_img"], [], st, "mk_img")
  assert_true ok2
  assert_equal :transition, img.kind
  assert_equal "ImageDissolve(WipeMask('gui/trans/wipe.png'), 0.5, 0)", img.src
end

assert("Ren'Py unknown direct calls stay strict outside transition argument capture") do
  # CONTROL (no broad suppression): the same unknown direct call in ordinary
  # evaluation with no outer transition/displayable capture (defer context
  # off) still raises the unsupported-call error rather than becoming a
  # placeholder. Mirrors the unresolved-partial raised-error assertion above.
  raised = nil
  begin
    Renpy::Expr.evaluate(Renpy::Expr.new("WipeMove(0.5)").parse, {})
  rescue Renpy::ExprError => e
    raised = e
  end
  assert_true !raised.nil?
  assert_true raised.is_a?(Renpy::UnsupportedCall)
  assert_equal "call to WipeMove() not supported", raised.message

  # The public expression boundary logs and skips it to nil (the pre-existing
  # init/define skip), never returning a deferred transition value.
  assert_nil Renpy::Expr.value("WipeMove(0.5)", {})
end

# Captures $stderr for one block, always restoring it before assertions unwind.
def capture_stderr
  old = $stderr
  io = StringIO.new
  $stderr = io
  begin
    yield
  ensure
    $stderr = old
  end
  io.string
end

assert("Ren'Py unknown direct screen-class/displayable calls are recovered skips, not fatal") do
  # KS residual (synthetic unknown names only; no KS whitelist/class): a DIRECT
  # bare constructor call inside a screen-language block/dict. The runtime
  # already recovers it at the screen/statement boundary -- it does not abort
  # layout and is not force-rendered as a placeholder -- so these lock the
  # actual behavior before any placeholder threading is considered.

  # `add UnknownWidget("x")`: displayable_of resolves no class and the image-name
  # Expr.value boundary logs + yields nil, so the unknown child is an empty box
  # while the following text still lays out.
  err1 = capture_stderr do
    src = "screen s():\n    add UnknownWidget(\"x\")\n    text \"after\"\n"
    items, _ctx = element_items(src, {})
    assert_equal [[:text, "after"]], items.map { |it| [it.kind, it.text] }
  end
  assert_true err1.include?("[RENPY] expr:"), err1
  assert_true err1.include?("call to UnknownWidget() not supported"), err1

  # The exact KS dict/block residual: a python-block dict ending in `}` is the
  # "[RENPY-PY] skipped: ...} (call to LanguageInformation() not supported)"
  # recovered statement; the screen keeps laying out its text.
  err2 = capture_stderr do
    src = "screen s():\n    python:\n" \
          "        d = {\"de\": LanguageInformation(\"Deutsch\",\"de\",\"Anna\",True)}\n" \
          "    text \"after\"\n"
    items, _ctx = element_items(src, {})
    assert_equal [[:text, "after"]], items.map { |it| [it.kind, it.text] }
  end
  assert_true err2.include?("[RENPY-PY] skipped:"), err2
  assert_true err2.include?("(call to LanguageInformation() not supported)"), err2
  assert_true err2.include?("LanguageInformation(\"Deutsch\",\"de\",\"Anna\",True)"), err2
end

assert("Ren'Py screen unknown-call hardening stays strict outside capture; method calls not deferred") do
  # CONTROL (2): the same unknown direct screen-class call in ordinary
  # evaluation with no screen/displayable/transition defer context still raises
  # the unsupported-call error at Expr.evaluate -- Expr.call's final raise is
  # untouched and there is no broad suppression. The public Expr.value boundary
  # skips it to nil, and an ordinary non-captured function call returns nil at
  # the return/Expr.value boundary (screen_call ok with a nil value), never a
  # deferred PyUnresolved/render placeholder.
  raised = nil
  begin
    Renpy::Expr.evaluate(Renpy::Expr.new("UnknownWidget(\"x\")").parse, {})
  rescue Renpy::UnsupportedCall => e
    raised = e
  end
  assert_true !raised.nil?
  assert_equal "call to UnknownWidget() not supported", raised.message
  assert_nil Renpy::Expr.value("UnknownWidget(\"x\")", {})

  st = {}
  Renpy::Python.run([[0, "def f():"], [4, "return UnknownWidget(\"x\")"]], st)
  ok, ret = Renpy::PyLib.screen_call(st["f"], [], st, "f")
  assert_true ok
  assert_nil ret

  # (3) Method/value dispatch is NOT deferred: even with the defer context
  # inherited (defer: true), recv.foo() raises instead of becoming a placeholder.
  # The narrow direct-call rescue covers UnsupportedCall only; an AttributeError
  # from method dispatch propagates rather than being broadly rescued.
  rst = { "r" => Renpy::PyNative.new(:render, { w: 0, h: 0, blits: [], fill: nil, image: nil }) }
  mraised = nil
  begin
    Renpy::Expr.evaluate(Renpy::Expr.new("r.bogus_method(1)").parse, rst, defer: true)
  rescue Renpy::ExprError => e
    mraised = e
  end
  assert_true !mraised.nil?
  assert_true mraised.message.include?("AttributeError"), mraised.message
  assert_true mraised.message.include?("bogus_method"), mraised.message
end

assert "Renpy::PyLib Action, BarValue and Displayable subclasses" do
  st = {}
  Renpy::Python.run([[0, "class Pick(Action):"], [4, "def __init__(self, v):"], [8, "self.v = v"],
                     [4, "def __call__(self):"], [8, "return self.v"],
                     [4, "def get_selected(self):"], [8, "return self.v == 2"],
                     [0, "class Off(Action):"], [4, "def __call__(self):"], [8, "return None"],
                     [4, "def get_sensitive(self):"], [8, "return False"],
                     [0, "class Meter(BarValue):"], [4, "def get_adjustment(self):"],
                     [8, "return ui.adjustment(range=10, value=7)"],
                     [0, "class Box(renpy.Displayable):"], [4, "def __init__(self):"], [8, "renpy.Displayable.__init__(self)"],
                     [8, "self.fill = Solid('#ff0000', xsize=3, ysize=4)"],
                     [4, "def render(self, w, h, st, at):"], [8, "r = renpy.Render(w, h)"],
                     [8, "r.blit(renpy.render(self.fill, w, h, st, at), (5, 6))"], [8, "return r"],
                     [4, "def event(self, ev, x, y, st):"], [8, "if ev.type == pygame.MOUSEBUTTONDOWN:"], [12, "return x"],
                     [8, "raise renpy.IgnoreEvent()"],
                     [0, "box = Box()"]], st)
  assert_equal [:return, 3], Renpy::PyLib.run_action("Pick", ["3"], st)
  assert_equal [:done], Renpy::PyLib.run_action("Off", [], st)
  assert_nil Renpy::PyLib.run_action("Return", ["1"], st)
  assert_true Renpy::PyLib.action_live?("Pick(1)", st)
  assert_false Renpy::PyLib.action_live?("Off()", st)
  assert_true Renpy::PyLib.action_selected?("Pick(2)", st)
  spec = {}
  assert_true Renpy::PyLib.bar_value(spec, "Meter()", st)
  assert_equal [7, 10], [spec[:value], spec[:range]]
  box = Renpy::PyLib.displayable_of("box", st)
  r = Renpy::PyLib.render(box, 20, 10, 0.0, st)
  blit = r.data[:blits][0]
  assert_equal [20, 10, 5, 6, 3, "#ff0000"], [r.data[:w], r.data[:h], blit[1], blit[2], blit[0].data[:w], blit[0].data[:fill]]
  ev = Renpy::PyNative.new(:event, { "type" => 1025 })
  assert_equal [true, 9], Renpy::PyLib.screen_call(Renpy::Python.getattr(box, "event"), [ev, 9, 0, 0.0], st, "event")
  ev = Renpy::PyNative.new(:event, { "type" => 1024 })
  assert_equal [true, :ignore], Renpy::PyLib.screen_call(Renpy::Python.getattr(box, "event"), [ev, 9, 0, 0.0], st, "event")
end

assert("Renpy set mutations and saves preserve set semantics") do
  e = Renpy::Expr
  st = { "s" => e.value("set()", {}) }
  assert_nil e.value("s.add(1)", st)
  e.value("s.update([1, 2], [3])", st)
  e.value("s.discard(4)", st)
  e.value("s.remove(2)", st)
  assert_true e.value("s == {3, 1}", st)
  assert_false e.value("s == [1, 3]", st)
  st["t"] = e.load(e.dump(e.value("s.copy()", st)), st)
  e.value("t.discard(1)", st)
  assert_equal 3, e.value("t.pop()", st)
  assert_true e.value("isinstance(t, set) and len(s) == 2", st)
end

assert("Ren'Py config collection/path seeds are real list/dict/string values") do
  e = Renpy::Expr
  st = {
    "config.statement_callbacks" => [],
    "config.searchpath" => [],
    "config.keymap" => {},
    "config.savedir" => "saves"
  }
  e.value("config.statement_callbacks.append(1)", st)
  e.value("config.searchpath.append('game')", st)
  assert_equal 1, e.value("len(config.statement_callbacks)", st)
  assert_equal 1, e.value("len(config.searchpath)", st)
  assert_equal "saves", e.value("config.savedir", st)
  assert_equal({}, e.value("config.keymap", st))
end

# ---- Transitions beyond dissolve, fade and the plain wipes ------------------

assert "Renpy.transition_spec reads Ren'Py's remaining built-in transitions" do
  names = %w[zoomin zoomout zoominout blinds squares swing vpunch hpunch pixellate irisin irisout]
  names.each { |n| assert_false Renpy.transition_spec(n).nil?, n }
  assert_nil Renpy.transition_spec("WipeMove(1.0)")
  sw = Renpy.transition_spec('Swing(1.0, vertical=True, reverse=True, background="#fff")')
  assert_equal ["swing", 60, true, true, '"#fff"'], [sw[:kind], sw[:frames], sw[:vertical], sw[:reverse], sw[:background]]
  c = Renpy.transition_spec('CropMove(1.0, "custom", startcrop=(0.25, 0.0, 0.5, 1.0), startpos=(0.0, 0.5), ' \
                            'endcrop=(0.0, 0.0, 1.0, 1.0), endpos=(0.0, 0.0), topnew=False)')
  assert_equal ["crop", "custom", false], [c[:kind], c[:mode], c[:topnew]]
  # topnew=False: the old screen is the cropped one on top.
  assert_equal [[0, 25, 25, 0, 50, 100], nil], Renpy.crop_at(c, 0.0, 100, 50).each_with_index.map { |q, i|
    i == 0 ? [q[0], q[1], q[2], q[3], q[4], q[5] * 2] : q
  }
  cmp = Renpy.transition_spec("ComposeTransition(wiperight, before=pixellate, after=dissolve)")
  assert_equal ["compose", 60, "crop", "pixellate", "dissolve"],
               [cmp[:kind], cmp[:frames], cmp[:trans][:kind], cmp[:before][:kind], cmp[:after][:kind]]
  assert_equal "easein", Renpy.transition_spec("Dissolve(1.0, time_warp=_warper.easein)")[:warp]
end

assert "Renpy::ATL warpers match Ren'Py's curves" do
  %w[linear ease easein easeout ease_quad easein_bounce ease_back].each do |n|
    assert_true Renpy::ATL::WARPERS.include?(n), n
    assert_float 0.0, Renpy::ATL.warp(n, 0.0).round(6)
    assert_float 1.0, Renpy::ATL.warp(n, 1.0).round(6)
  end
  # atl.rpy: easein(x) = cos((1 - x) * pi / 2), easeout(x) = 1 - cos(x * pi / 2).
  assert_float Math.cos(0.75 * Math::PI / 2), Renpy::ATL.warp("easein", 0.25)
  assert_float 1.0 - Math.cos(0.25 * Math::PI / 2), Renpy::ATL.warp("easeout", 0.25)
end

# ---- Displayables made in Python -------------------------------------------

def widget_store(src)
  st = {}
  lines = src.split("\n").map { |l| [l.size - l.lstrip.size, l.strip] }.reject { |l| l[1].empty? }
  Renpy::Python.run(lines, st)
  st
end

def blits_of(render)
  render.data[:blits].map { |child, x, y| [child.data[:w], child.data[:h], x, y] }
end

assert "renpy.Displayable: super().__init__, render, blit, place and visit" do
  st = widget_store(<<~PY)
    class Pair(renpy.Displayable):
        def __init__(self, child, **kwargs):
            super(Pair, self).__init__(**kwargs)
            self.child = renpy.displayable(child)
        def render(self, width, height, st, at):
            c = renpy.render(self.child, width, height, st, at)
            cw, ch = c.get_size()
            r = renpy.Render(cw * 2, ch)
            r.blit(c, (0, 0))
            r.subpixel_blit(c, (cw + 0.5, 0))
            r.place(Solid("#f00", xsize=10, ysize=4), x=3, y=2)
            return r
        def visit(self):
            return [self.child]
    p = Pair(Solid("#0f0", xsize=30, ysize=20), xpos=0.5, yanchor=1.0)
  PY
  r = Renpy::PyLib.render(st["p"], 640, 480, 0.0, st)
  assert_equal [60, 20], [r.data[:w], r.data[:h]]
  assert_equal [[30, 20, 0, 0], [30, 20, 30.5, 0], [10, 4, 3, 2]], blits_of(r)
  assert_equal [0.5, nil, nil, 1.0, nil, nil], Renpy::PyLib.placement(st["p"])
  assert_equal [320, 460.0], [Renpy::PyLib.place_at([0.5, 480, 0, 1.0, nil, nil], 60, 20, 640, 480)[0].to_i,
                              Renpy::PyLib.place_at([0.5, 480, 0, 1.0, nil, nil], 60, 20, 640, 480)[1]]
end

assert "renpy.Render: fill, canvas, zoom, subsurface and clipping" do
  st = widget_store(<<~PY)
    class Dots(renpy.Displayable):
        def render(self, width, height, st, at):
            r = renpy.Render(100, 50)
            r.fill("#00f")
            c = r.canvas()
            c.circle((255, 0, 0), (10, 10), 5)
            c.line("#fff", (0, 0), (99, 49), 2)
            half = r.subsurface((50, 0, 50, 50))
            r.zoom(2.0, 1.0)
            out = renpy.Render(width, height)
            out.xclipping = True
            out.blit(half, (4, 6))
            return out
    d = Dots()
  PY
  r = Renpy::PyLib.render(st["d"], 320, 240, 0.0, st)
  assert_equal true, r.data[:clip]
  half = r.data[:blits][0][0]
  assert_equal [50, 50, true, -50], [half.data[:w], half.data[:h], half.data[:clip], half.data[:blits][0][1]]
  whole = half.data[:blits][0][0]
  assert_equal ["#00f", [2.0, 1.0]], [whole.data[:fill], whole.data[:zoom]]
  ops = whole.data[:blits][0][0].data[:canvas]
  assert_equal [["circle", "#ff0000"], ["line", "#fff"]], ops.map { |op, a, _w| [op, a[0]] }
end

assert "renpy.redraw and renpy.timeout ask for their own time" do
  st = widget_store(<<~PY)
    class Clock(renpy.Displayable):
        def render(self, width, height, st, at):
            renpy.redraw(self, 0.25)
            renpy.timeout(2.0)
            return renpy.Render(1, 1)
    c = Clock()
  PY
  Renpy::PyLib.take_redraws
  Renpy::PyLib.take_timeout
  Renpy::PyLib.safe_render(st["c"], 10, 10, 0.0, st)
  assert_equal [0.25, 2.0], [Renpy::PyLib.take_redraw, Renpy::PyLib.take_timeout]
  assert_nil Renpy::PyLib.take_redraw
end

assert "A displayable's event: a value ends the interaction, IgnoreEvent stops it, an error is logged" do
  st = widget_store(<<~PY)
    import pygame
    class Pad(renpy.Displayable):
        def render(self, width, height, st, at):
            return renpy.Render(10, 10)
        def event(self, ev, x, y, st):
            if ev.type == pygame.KEYDOWN and ev.key == pygame.K_LEFT:
                return "left"
            if ev.type == pygame.KEYDOWN and ev.key == pygame.K_a:
                raise renpy.IgnoreEvent()
            if renpy.map_event(ev, "dismiss"):
                return self.missing
            return None
    p = Pad()
  PY
  lib = Renpy::PyLib
  down = lambda { |k| { "type" => lib::PYGAME["KEYDOWN"], "key" => lib.key_number(k), "mod" => 0 } }
  assert_equal [:end, "left"], lib.send_event(st["p"], down.call("K_LEFT"), 0, 0, 0.0, st)
  assert_equal [:ignore], lib.send_event(st["p"], down.call("K_a"), 0, 0, 0.0, st)
  assert_equal [:none], lib.send_event(st["p"], down.call("K_RIGHT"), 0, 0, 0.0, st)
  assert_equal [:none], lib.send_event(st["p"], down.call("K_RETURN"), 0, 0, 0.0, st)
end

assert "Displayables made by Ren'Py's constructors lay out as Renders" do
  st = widget_store(<<~PY)
    a = Solid("#f00", xsize=20, ysize=10)
    b = Solid("#0f0", xsize=30, ysize=40)
    h = HBox(a, b, spacing=5)
    v = VBox(a, b)
    f = Fixed(a, Transform(b, xalign=1.0, yalign=1.0))
    t = Transform(a, zoom=2.0, alpha=0.5)
    q = Transform(a, rotate=90, rotate_pad=False)
    k = Tile(a)
    c = Crop((5, 5, 10, 5), a)
    def frames(st, at):
        return a if st < 1 else b, 0.5
    d = DynamicDisplayable(frames)
  PY
  size = lambda { |n, t| r = Renpy::PyLib.render(st[n], 100, 80, t, st); [r.data[:w].round, r.data[:h].round] }
  assert_equal [[55, 40], [30, 50], [100, 80], [40, 20], [100, 80], [10, 5]], %w[h v f t k c].map { |n| size.call(n, 0.0) }
  assert_equal [10, 20], size.call("q", 0.0)
  assert_equal [[20, 10], [30, 40]], [size.call("d", 0.0), size.call("d", 1.5)]
  assert_equal [[20, 10, 0, 0], [30, 40, 70, 40]], blits_of(Renpy::PyLib.render(st["f"], 100, 80, 0.0, st))
  assert_equal 128, Renpy::PyLib.render(st["t"], 100, 80, 0.0, st).data[:alpha]
end

assert "A Transform object shapes its child as ATL does, and stands it in 3D" do
  st = widget_store(<<~PY)
    a = Solid("#f00", xsize=20, ysize=10)
    fit = Transform(a, xysize=(40, 40), fit="contain")
    big = Transform(a, xsize=0.5, ysize=30)
    cut = Transform(a, corner1=(0.5, 0), corner2=(20, 5))
    late = Transform(a, crop=(0.5, 0, 0.5, 1.0), xtile=2)
    pan = Transform(a, xpan=90)
    flip = Transform(a, xzoom=-2.0)
    lie = Transform(a, xrotate=60, additive=0.5)
    dark = Transform(a, blend="min")
    away = Transform(a, yrotate=180, gl_cull_face="ccw")
    seen = Transform(a, yrotate=180, gl_cull_face="cw")
    off = Transform(a, matrixtransform=OffsetMatrix(5, 0, 0))
    cam = Transform(a, perspective=(1, 100, 1000), zpos=-50, xpos=3)
    def slide(t, st, at):
        t.xoffset = int(st * 100)
        return 0
    slow = Transform(a, function=slide, fps=4)
  PY
  lib = Renpy::PyLib
  r = lambda { |n, t = 0.0| lib.render(st[n], 100, 80, t, st).data }
  size = lambda { |n| [r.call(n)[:w].round, r.call(n)[:h].round] }
  assert_equal [[40, 20], [50, 30], [10, 5], [20, 10], [20, 10], [40, 10]], %w[fit big cut late pan flip].map { |n| size.call(n) }
  # A fraction of the image is one of the tiled image.
  assert_equal [-20, 0], r.call("late")[:blits][0][1..]
  assert_equal [[-5, 0], [15, 0]], r.call("pan")[:blits].map { |b| b[1..] }
  assert_equal [-2.0, 1.0], r.call("flip")[:zoom]
  # Leaning back halves the height about the middle, with no camera.
  map = lambda { |n| Renpy::Stage.plane(r.call(n)[:stand][0], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]) }
  m = map.call("lie")
  assert_equal [[20.0, 2.5, 1.0], [20.0, 7.5, 1.0]], [0, 10].map { |y| Renpy::Stage.point(m, 20, y).map { |v| v.round(3) } }
  assert_equal [384, [nil, 0.5], [10, 0.0], nil], [r.call("lie")[:add], *%w[lie dark off].map { |n| lib.blending(st[n]) }]
  assert_equal [true, false], %w[away seen].map { |n| Renpy::Stage.culled?(r.call(n)[:cull], map.call(n)) }
  assert_equal [5.0, 0.0, 1.0], Renpy::Stage.point(map.call("off"), 0, 0)
  # A camera half the distance nearer sees twice the size; its place is its view's.
  x, y, w = Renpy::Stage.point(map.call("cam"), 13, 5)
  assert_equal [10.0, 5.0, 0.5], [(x / w).round(3), (y / w).round(3), w.round(3)]
  assert_equal [0, 0, 0, 0, 0, 0], lib.placement(st["cam"])
  r.call("slow", 0.3)
  assert_equal 25, st["slow"].data[:props]["xoffset"]
  assert_equal :python, Renpy.displayable_spec(nil, 'Transform("a.png", fit="contain")', 0)[0]
end

assert "A Transform object inside others is drawn through all their matrices" do
  st = widget_store(<<~PY)
    a = Solid("#f00", xsize=20, ysize=10)
    lean = Transform(a, zpos=5, xoffset=0)
    box = Fixed(Transform(a, matrixtransform=OffsetMatrix(-30, 0, 7)), xysize=(40, 40))
    big = Transform(box, zoom=2.0)
    left = Transform(box, xzoom=-1.0)
    turn = Transform(box, rotate=90)
    near = Transform(a, nearest=True)
    far = Transform(near, nearest=False)
    flat = Transform(a, zoom=2.0)
  PY
  painter = RenpyVN::Painter
  r = lambda { |n| Renpy::PyLib.render(st[n], 100, 80, 0.0, st) }
  assert_equal [true, true, false, false], %w[big lean near flat].map { |n| painter.stands?(r.call(n)) }
  assert_equal [true, true, true, false], %w[big near far flat].map { |n| painter.space?(r.call(n)) }
  assert_equal [true, false], %w[near far].map { |n| r.call(n).data[:nearest] }
  span = lambda do |n|
    pts = painter.spread(r.call(n), Renpy::Stage::IDENTITY)
    [0, 1].flat_map { |i| pts.map { |q| (q[i] / q[2]).round }.minmax }
  end
  # Nothing is cut at a box: the moved picture is left of its Fixed.
  assert_equal [-30, -10, 0, 10], span.call("box")
  assert_equal [-60, -20, 0, 20], span.call("big")
  assert_equal [110, 130, 0, 10], span.call("left")
  m = Renpy::Stage.mul(Renpy::Stage.rotate(0, 45, 0), Renpy::Stage.offset(-10, 0, 0))
  q = Renpy::Stage.heights(m, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0])
  inv = Renpy::Stage.inverse(Renpy::Stage.plane(m, [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]))
  # Turned by 45 degrees a picture is as far off the plane as from the middle.
  assert_equal [-3.0, 0.0, 0.0], Renpy::Stage.depth_row(q, inv).map { |v| (v * 3).round(6) + 0.0 }
end

assert "image x = MyWidget() and show expression name a displayable" do
  assert_equal ["Gauge(1, 'a b')", "g"], Renpy.show_expression("expression Gauge(1, 'a b') as g at left")
  assert_equal ["pic", nil], Renpy.show_expression("expression pic")
  assert_nil Renpy.show_expression("eileen happy")
  assert_true Renpy::PyLib.displayable?(widget_store("s = Solid('#fff')")["s"])
  assert_equal [253, 3], [Renpy.pattern_level("blinds", 0, 0), Renpy.pattern_level("blinds", 49, 0)]
  assert_equal [0, 255], [Renpy.pattern_level("squares", 0, 0), Renpy.pattern_level("squares", 49, 49)]
end

assert "define.move_transitions, and a time_warp from Python" do
  st = widget_store(<<~PY)
    define.move_transitions("glide", 0.25, _warper.ease, _warper.easein, _warper.easeout)
    def half(t):
        return t / 2.0
    odd = Dissolve(1.0, time_warp=half)
  PY
  got = Renpy.transition_spec(st["glideinleft"].src)
  assert_equal({ kind: "move", frames: 15, warp: "ease", enter: "left", leave: nil, enter_warp: "easein" }, got)
  assert_equal "easeout", Renpy.transition_spec(st["glideouttop"].src)[:leave_warp]
  spec = Renpy::PyLib.transition_value(st["odd"], "odd", {}, st)
  assert_equal ["dissolve", 60], [spec[:kind], spec[:frames]]
  assert_true spec[:warp].start_with?("=_widget(")
end

assert "A transition written in Python is a widget transition with its delay" do
  st = widget_store(<<~PY)
    class Slide(renpy.display.transition.Transition):
        def __init__(self, delay, old_widget=None, new_widget=None, **kwargs):
            super(Slide, self).__init__(delay, **kwargs)
            self.old = old_widget
            self.new = new_widget
        def render(self, width, height, st, at):
            r = renpy.Render(width, height)
            r.blit(renpy.render(self.old, width, height, st, at), (0, 0))
            r.blit(renpy.render(self.new, width, height, st, at), (int(width * (1.0 - st / self.delay)), 0))
            renpy.redraw(self, 0)
            return r
    slide = renpy.curry(Slide)(0.5)
    both = {"master": Dissolve(0.5)}
  PY
  Renpy::PyRef.store = st
  spec = Renpy::PyLib.transition_value(st["slide"], "slide", {}, st)
  assert_equal ["widget", 30], [spec[:kind], spec[:frames]]
  r = Renpy::PyLib.render(spec[:obj], 640, 480, 0.25, st)
  assert_equal [[0, 0], [320, 0]], r.data[:blits].map { |b| b[1, 2] }
  assert_equal "dissolve", Renpy::PyLib.transition_value(st["both"], "both", {}, st)[:kind]
end

assert "an image's own perspective is its camera, and a turned one tilts about its corner" do
  play = ->(src) { Renpy::ATL.new(Renpy::ATL.parse([[1, 4, src]])[0], "t", 1280, 720, 200, 100, "topleft").advance(0.0) }
  pl = play.call("perspective True pos (-60, -40) rotate 90")
  assert_true pl.camera?
  # Its place moves the view and its turn is what it sees: the box stays.
  assert_equal [200.0, 100.0], pl.extent(200, 100)
  assert_equal [0.0, 0.0], [pl.placed(200, 100)["xpos"], pl.placed(200, 100)["ypos"]]
  assert_equal [0.0, 0.0], pl.corner(200, 100)
  flip = play.call("xzoom -1.0 yrotate 40")
  assert_equal [200.0, 0.0], flip.corner(200, 100)
  cut = play.call("crop (50, 60, 100, 40) yrotate 40")
  assert_equal [-50.0, -60.0], cut.corner(100, 40)
  side = play.call("rotate 90 yrotate 40 rotate_pad False")
  assert_equal [100.0, 0.0], side.corner(200, 100).map { |v| v.round(6) }
end

assert "Renpy init priorities order the definitions and blocks" do
  dir = "/tmp/renpy_init_order_#{$$}"
  Dir.mkdir(dir) unless Dir.exist?(dir)
  Dir.mkdir("#{dir}/game") unless Dir.exist?("#{dir}/game")
  File.open("#{dir}/game/script.rpy", "w") do |f|
    f.write("define a = b + 1\ninit offset = -3\ndefine b = 1\ninit offset = 0\ninit 2 python:\n    c = a\n" \
            "init 1:\n    define d = 4\n    $ e = d\ndefine -1 g = 5\ndefine a += 1\nlabel start:\n    return\n")
  end
  proj = Renpy::Project.new(dir)
  File.delete("#{dir}/game/script.rpy")
  Dir.rmdir("#{dir}/game")
  Dir.rmdir(dir)
  got = proj.inits.map { |e| e[0] == :define ? e[1].text : e[1].map { |l| l[1] }.join(";") }
  assert_equal ["b", "g", "a", "a += 1", "d", "e = d", "c = a"], got
end

assert "Renpy::Python several bases, bit and set operators and store names" do
  st = { "n" => 1 }
  was = Renpy::PyRef.store
  Renpy::PyRef.store = st
  Renpy::Python.run([[0, "class A(object):"], [4, "x = 1"], [4, "def who(self): return 'A'"],
                     [0, "class B(A):"], [4, "def who(self): return 'B' + super().who()"],
                     [0, "class C(A):"], [4, "x = 2"], [4, "def who(self): return 'C' + super().who()"],
                     [0, "class D(B, C):"], [4, "pass"],
                     [0, "def add(k):"], [4, "store.n += k"], [4, "return getattr(store, 'n')"]], st)
  assert_equal "BCA", Renpy::Expr.value("D().who()", st)
  assert_equal 2, Renpy::Expr.value("D().x", st)
  assert_equal 4, Renpy::Expr.value("add(3)", st)
  assert_equal 4, st["n"]
  assert_equal [2, 7, 5, -6, 16, 64], Renpy::Expr.value("[6 & 3, 6 | 1, 6 ^ 3, ~5, 1 << 4, 256 >> 2]", st)
  assert_equal [2, 3], Renpy::Expr.value("sorted(({1, 2} | {3}) - {1})", st)
  assert_equal({ "a" => 1, "b" => 2 }, Renpy::Expr.value("{'a': 1} | {'b': 2}", st))
ensure
  Renpy::PyRef.store = was
end

assert "Renpy::StdLib actions run and tell whether they are selected" do
  st = { "n" => 1, "d" => { "k" => 2 } }
  was = Renpy::PyRef.store
  Renpy::PyRef.store = st
  Renpy::Python.run([[0, "def f(a, b=0):"], [4, "store.n = a + b"], [4, "return None"]], st)
  Renpy::PyLib.run_action("Function", %w[f 3 b=4], st)
  assert_equal 7, st["n"]
  Renpy::PyLib.run_action("CycleDict", ["d", '"k"', "[1, 2, 9]"], st)
  assert_equal 9, st["d"]["k"]
  Renpy::PyLib.run_action("IncrementDict", ["d", '"k"', "5"], st)
  assert_equal 14, st["d"]["k"]
  assert_true Renpy::PyLib.action_live?("Function(f, 1)", st)
ensure
  Renpy::PyRef.store = was
end

assert "Renpy.track_spec reads the part of a file to play" do
  spec = Renpy.track_spec("<from 0.5 to 2 loop 1.0 volume .25>a.ogg")
  assert_equal ["a.ogg", 0.5, 2.0, 1.0, 0.25], [spec.file, spec.from, spec.to, spec.loop_from, spec.volume]
  assert_true Renpy.track_spec("a.ogg").plain?
  assert_false spec.plain?
  rest = Renpy.track_spec("<silence 1.5>")
  assert_nil rest.file
  assert_equal 1.5, rest.to
end
