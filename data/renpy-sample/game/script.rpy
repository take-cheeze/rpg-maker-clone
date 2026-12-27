define config.name = "Renpy Sample"
define config.screen_width = 1280
define config.screen_height = 720

define e = Character("Eileen", color="#c8ffc8", image="eileen")
define s = Character("Sam", kind=nvl, color="#ffc8c8")
define p = Character("[player]", color="#c8c8ff")
define hero = Character("hero_name", dynamic=True)
define n = Character("Nia", ctc="ctc_arrow", ctc_pause=Text("..."), ctc_position="fixed")
define ne = Character("Nell", ctc=Text(">>"), ctc_position="nestled-close")
image ctc_arrow = Transform("images/eileen happy.png", zoom=0.5)
define max_visits = 3
define slowdissolve = Dissolve(1.0)
define config.voice_filename_format = "audio/{filename}.wav"

image bg black = Solid("#000")
image side eileen = Transform("images/eileen happy.png", zoom=2.0)
image eileen sad = Transform("images/eileen happy.png", alpha=0.6)
image side eileen sad = Transform("images/eileen happy.png", zoom=2.0, alpha=0.6)
image lucy coat hat = Transform("images/eileen happy.png", alpha=0.8)
image lucy happy coat = "images/eileen happy.png"
image lucy happy hat = "images/eileen happy.png"
image tilted = Transform("images/eileen happy.png", rotate=45)

layeredimage sprite:
    always:
        "images/eileen happy.png"
    group mood:
        attribute calm default null
        attribute blush:
            Transform("images/eileen happy.png", crop=(0, 16, 24, 16), alpha=0.5)

image blinker:
    "images/eileen happy.png"
    pause 0.2
    "eileen sad"
    pause 0.2
    repeat

default visits = 0
default gold = 10
default answers = {"pet": "cat"}
default hero_name = "Hero"

transform slide:
    left
    linear 0.05 xalign 1.0

transform layer_zoom:
    zoom 1.1 xalign 0.5 yalign 0.5

transform spin:
    xalign 0.5 yalign 1.0
    rotate 30 rotate_pad False transform_anchor True

transform bob(x=0.5, t=0.05):
    align (x, 1.0)
    linear t yalign 0.9

transform flicker:
    on show, replace:
        alpha 0.0
        parallel:
            linear 0.05 alpha 1.0
        parallel:
            choice:
                xalign 0.2
            choice:
                xalign 0.8
    on hide:
        linear 0.05 alpha 0.0

transform pulse(t=0.05):
    alpha 0.5 align (0.5, 1.0)
    block:
        linear t alpha 1.0
        pause (t * 2)
        repeat 2

python early:
    def sidenote_parse(lexer):
        topic = lexer.require(lexer.word)
        lexer.require(":")
        lexer.expect_eol()
        return topic
    def sidenote_run(topic):
        global sidenote_topic
        sidenote_topic = topic
    renpy.register_statement("sidenote", parse=sidenote_parse, execute=sidenote_run, block="script")

init python:
    def countdown(n):
        while n > 0:
            yield n
            n -= 1
    launch = ", ".join(str(n) for n in countdown(3))
    try:
        int("many")
    except Exception as exc:
        caught = type(exc).__name__ if isinstance(exc, ValueError) else "other"

init python:
    from itertools import islice
    def naturals():
        n = 1
        while True:
            yield n
            n += 1
    def running_total():
        total = 0
        while True:
            got = yield total
            total += got
    firsts = list(islice(naturals(), 3))
    acc = running_total()
    next(acc)
    acc.send(5)
    sent_total = acc.send(7)

init python:
    greeting = "Hello"
    if len(greeting) == 5:
        greeting += ", world"
    def odd_sum(items, bonus=0):
        total = bonus
        for n in items:
            if n % 2 == 0:
                continue
            total += n
        return total
    tally = odd_sum(range(6), bonus=1)
    class Bag(object):
        def __init__(self, owner, *items):
            self.owner = owner
            self.items = list(items)
        def add(self, item):
            try:
                self.items.index(item)
            except ValueError:
                self.items.append(item)
        def summary(self):
            return ", ".join(sorted(n.upper() for n in self.items if n))
    bag = Bag("Eileen", "map")
    bag.add("key")
    bag.add("map")

# A creator-defined displayable and an Action subclass (screens ticker and
# shout_one).
init python:
    class Ticker(renpy.Displayable):
        def __init__(self, **kwargs):
            super(Ticker, self).__init__(**kwargs)
            self.ticks = 0
            self.mark = Solid("#c0c040", xsize=40, ysize=8)
        def render(self, width, height, st, at):
            r = renpy.Render(width, height)
            r.blit(renpy.render(self.mark, width, height, st, at), (self.ticks * 10, 0))
            renpy.timeout(0)
            return r
        def event(self, ev, x, y, st):
            self.ticks += 1
            if self.ticks >= 3:
                return self.ticks
            raise renpy.IgnoreEvent()
    class Shout(Action):
        def __init__(self, word):
            self.word = word
        def __call__(self):
            return self.word.upper()

label start:
    scene bg room with dissolve
    with None
    show eileen happy
    e "[greeting]."
    show eileen happy at left with move
    e "This line is long on purpose, so the dialogue window has to wrap it at the spaces between words instead of clipping it at the right edge, and it keeps going for a while longer to make sure it takes at least two rows at any font size the engine picks."
    e "Row 1.\nRow 2.\nRow 3.\nRow 4.\nRow 5.\nRow 6.\nRow 7.\nRow 8.\nRow 9.\nRow 10.\nRow 11.\nRow 12."
    show eileen happy at slide
    e "Tagged {b}bold{/b} and {color=#f00}red{/color}, then {w} wait."
    extend " And more."
    e sad "Attributes swap the sprite."
    e @ happy "Happy for one line."
    "Back to sad." with dissolve
    show sprite blush at bob(0.25)
    show blinker at right
    show sprite blush at flicker
    e "A layered sprite{space=8}and a blinking one.{vspace=12}It flickers."
    hide sprite
    hide blinker
    hide eileen
    show eileen happy at right with moveinright
    hide eileen
    e sad "Off screen, so only the side image is sad."
    show eileen at right
    show layer master at layer_zoom
    e "The whole layer zooms."
    camera:
        xoffset 12
    "The camera slides."
    show layer master
    camera
    show lucy coat hat
    show lucy happy
    show tilted at left
    "An ambiguous show is skipped; a tilted sprite sits in its rotate box."
    show tilted at spin
    "It turns further in a tight box, about its foot."
    hide lucy
    hide tilted
    hide eileen
    nvl show
    "First NVL line."
    "Second NVL line."
    "Third NVL{w} line."
    nvl clear
    nvl hide
    s "An NVL character line."
    "Sylvie" "A string speaker."
    centered "Centered text."
    show screen hud
    call screen pick_one
    e "Screen returned [_return], mood [mood]."
    hide screen hud
    $ player = renpy.input("Your name?", default="Player", length=8)
    $ secret = renpy.input("Password?", default="hunter2", mask="*", copypaste=True, pixel_width=200, with_none=False)
    python:
        import math
        pockets = dict.fromkeys(["coin", "key"], 1)
        print("pockets", sorted(pockets), "root", math.floor(math.sqrt(gold * 10)), "x.rpy".removesuffix(".rpy"))
    python:
        import re, datetime, os.path
        m = re.match(r"(?P<word>\w+)-(\d+)", "cave-42")
        day = datetime.date(2024, 3, 19) + datetime.timedelta(days=1)
        print("pylib", m.group("word"), m.group(2), re.sub(r"\d", "#", "a1b2"), day.strftime("%a %d %b %Y"),
              os.path.splitext("script.rpy")[1], os.path.exists(os.path.join(config.gamedir, "script.rpy")))
    call screen ticker
    e "The ticker returned [_return]."
    call screen shout_one
    e "The action returned [_return]."
    show screen extras
    show layer screens at layer_zoom
    show layer nowhere at layer_zoom
    e "Hello, [player]."
    show layer screens
    hide screen extras
    window show
    pause 0.5
    e "Paced {i}line{/i}{w=0.2} goes on,{p}then a new row{nw}"
    extend " {u}and{/u} {s}ends{/s}."
    $ renpy.pause(0.1)
    python:
        beats = 0
        for i in range(2):
            renpy.pause(0.05)
            beats += 1
        if beats == 2:
            renpy.say(e, "Paused [beats] beats in a python loop.")
    python:
        def beat(k):
            return renpy.pause(k)
        def chant():
            yield "one"
            renpy.say(e, "Said inside a generator.")
            yield "two"
        heard = ", ".join(chant())
        clicked = beat(0.05)
        renpy.say(e, "Heard " + heard + ".")
    python:
        def relay(cast, t):
            for who in cast:
                renpy.say(who, "Said by a speaker held in a local.", with_=t)
        def hail():
            caller = e
            caller("Said by calling a Character.", interact=False)
            renpy.pause(0.05)
        relay([e], Dissolve(0.05))
        hail()
    call drift
    call cast
    call speakers
    call keep_gens
    pause
    window hide
    window auto
    play sound audio/beep.wav
    stop sound
    $ preferences.set_volume("music", 0.8)
    play music ["audio/beep.wav", "audio/beep.wav"] fadein 0.5
    queue music "audio/beep.wav" noloop
    $ preferences.emphasize_audio = True
    voice "beep"
    e "A voiced line."
    voice sustain
    e "The voice carries on."
    $ preferences.emphasize_audio = False
    call screen voice_prefs
    call screen town_map
    e "Map picked [_return]."
    $ preferences.transitions = 0
    scene bg room with dissolve
    $ preferences.transitions = 2
    $ preferences.font_size = 1.5
    e "Bigger text: the font size preference scales this line and its rows."
    $ preferences.font_size = 1.0
    stop music fadeout 1.0
    scene bg black with wipeleft
    scene bg room with pixellate
    scene bg black with MultipleTransition([False, slowdissolve, Solid("#fff"), Pixellate(0.5, 3), True])
    call greet("Eileen")
    $ visits += 1
    while visits < max_visits:
        $ visits += 1
    if visits > max_visits:
        e "Too many visits."
    elif visits == max_visits and gold >= 10:
        e "Visited [visits] times with [gold] gold."
    else:
        e "Too few visits."
    e "Tally [tally]."
    e "Countdown [launch]; caught [caught]."
    e "Endless [firsts], sent total [sent_total]."
    e "{cps=40}Typed out{/cps}, then the rest at once."
    e "[bag.owner]'s bag: [bag.summary()]."
    $ pouch = "{} items, {:.2f} each".format(len(bag.items), gold / 4.0) + " (%s)" % bag.owner[::-1].lower()
    e "Pouch: [pouch]."
    sidenote margin:
        show eileen happy at pulse
        e "A creator-defined statement's block runs in line after its [sidenote_topic] callback." id sample_sidenote_1
    pass
    menu where_to:
        e "Where to?"
        "Secret path" if gold > 100:
            jump left
        "Go left":
            jump left
        "Go right":
            jump right

label left:
    e "You went left."
    return

label right:
    call celebrate
    return

label celebrate:
    e "You went right."
    return

label greet(name, polite=True):
    if polite:
        e "Nice to meet you, [name]."
    return

# renpy.jump out of a python block: its finally runs and the generator it
# left paused is closed; one a returning call dropped closed at its return,
# and one the store holds through a zip lives on.
label drift:
    python:
        trail = []
        def drift_gen(tag):
            try:
                yield 1
                yield 2
            finally:
                trail.append(tag)
        def peek():
            p = drift_gen("peeked")
            return next(p)
        def wander():
            g = drift_gen("closed")
            next(g)
            peek()
            try:
                renpy.jump("drift_done")
            finally:
                trail.append("left")
        drift_pair = zip(drift_gen("zipped"), "ab")
        next(drift_pair)
        wander()
        trail.append("not reached")
    e "Not reached."
    return

label drift_done:
    e "Jumped out of a python block; trail [trail]."
    return

# Characters as values: made in Python, held in a variable, a dynamic name;
# renpy.call comes back past the python statement.
label cast:
    $ guest = Character("Guest", kind=e, who_color="#ffd080", what_prefix="<", what_suffix=">")
    $ who = e
    who "Said by a Character held in a variable."
    guest "Said by a Character made in Python."
    $ hero_name = "Lucy"
    hero "A dynamic name."
    p "Named after the player."
    $ cast_facts = [guest.name, str(hero), who == e, guest == e]
    e "Cast [cast_facts]."
    python:
        renpy.call("aside", "renpy.call")
        cast_facts.append("not reached")
    e "Back from [via]."
    return

# Generators: a temporary closes as its statement ends; one only a shown
# screen or a pending renpy.call argument holds stays open while they do.
label keep_gens:
    python:
        kept = []
        def keep_gen(tag):
            try:
                yield 1
                yield 2
            finally:
                kept.append(tag)
        def opened(tag):
            g = keep_gen(tag)
            next(g)
            return g
        next(keep_gen("temp"))
        kept.append("after temp")
        renpy.show_screen("keeper", it=opened("screen"))
    e "Kept so far: [kept]."
    hide screen keeper
    python:
        renpy.call("keep_callee", opened("call"))
    return

label keep_callee(held):
    e "Holding a call argument; kept [kept]."
    return

label aside(how):
    $ via = how
    e "Called by [how]."
    return

translate french strings:
    old "You went left."
    new "Vous etes alle a gauche."

# Speakers as expressions, [ ] fields with nested brackets, flags and format
# specs, click-to-continue indicators, a confirmed MainMenu and a custom
# renpy.input screen.
label speakers:
    $ crew = [e, n]
    $ kit = {"pet": "cat", "toys": ["ball", "rope"]}
    store.e "Last toy [kit['toys'][-1]], pet [kit['pet']!u], [gold / 3.0:.2f] each, [[kept]."
    crew[1] "Said through a list,{w} with a ctc at the pause."
    crew[0] sad "A list speaker with an attribute."
    ne "Nestled close."
    $ renpy.run(MainMenu(confirm=True))
    $ code = renpy.input("Code?", default="abc", screen="code_input")
    e "Code [code!q]."
    return
