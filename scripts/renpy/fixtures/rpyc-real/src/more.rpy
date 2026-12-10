define y_list = [1, 2]
define y_list += [3]
define y_map = {}
define y_map["k"] = 1
default ys.level = 1
init -1 python:
    y_early = 2
init python in ys:
    hp = 3
python early:
    y_parse_time = 1
init:
    $ y_in_init = 1
    image y dot = Solid("#fff")

transform y_more:
    choice:
        xalign 0.1
    choice 2.0:
        xalign 0.9
    on show:
        alpha 0.0
        linear 0.2 alpha 1.0
    on hide:
        linear 0.2 alpha 0.0
    contains:
        "images/bg room.png"
    function y_fn
    time 1.0
    event done
    warp _warper.ease 0.5 xpos 100
    linear 1.0 xpos 0.5 ypos 0.5
    ease 2.0 clockwise circles 2 xpos 1.0
    linear 1.0 xpos 0.2 knot 0.8 knot 0.5
    "images/eileen happy.png" with dissolve

label y_start:
    show expression "images/bg room.png" as y_bg behind eileen onlayer master zorder 2
    show eileen happy at left, y_more as y_e
    scene bg room onlayer master
    hide y_e onlayer master
    e happy "Attribute say."
    e "Say with transition." with dissolve
    with Dissolve(0.5)
    window show dissolve
    voice "audio/beep.wav"
    call y_sub from _call_y_sub
    jump .local
label .local:
    python hide:
        y_tmp = 1
    python in ys:
        hp = 4
    $ a = 1; b = 2
    menu y_menu(screen="choice"):
        set y_seen
        "Caption line."
        "One" (x=1):
            pass
        "Two":
            return
    return

label y_sub:
    show screen y_more_screen(1)
    call screen y_more_screen(2)
    return

screen y_more_screen(a, *args, b=1, **kw):
    tag y_tag
    zorder 5
    modal True
    variant "small"
    layer "overlay"
    sensitive False
    predict False
    default y_open = False
    $ y_local = a + 1
    python:
        y_two = 2
        y_three = 3
    fixed:
        xysize (100, 100)
    window:
        background None
    label "Lbl"
    button:
        action NullAction()
        text "In button"
    imagebutton idle "images/bg room.png" action Return(0)
    imagemap:
        ground "images/bg room.png"
        hover "images/bg room.png"
        hotspot (0, 0, 10, 10) action Return(1) alt "Hot"
        hotbar (0, 20, 50, 10) value StaticValue(3, 10)
    bar value 5 range 10
    vbar value 5 range 10
    viewport:
        scrollbars "vertical"
        mousewheel True
        vbox:
            text "In viewport"
    grid 2 1:
        text "g1"
        text "g2"
    side "c r":
        text "c"
        text "r"
    showif y_open:
        text "Shown if"
    timer 1.0 action Return(1)
    input default "x" length 5
    add "images/bg room.png" at y_more zoom 0.5
    text "With id" id "tid" style "default"
    textbutton _("Translated") action Return(3) xalign 0.5 sensitive True
    for i, v in enumerate(y_list):
        text "[i] [v]"
    use y_inner_t:
        text "Transcluded"
    on "show" action NullAction()
    key "K_a" action Return(4)

screen y_inner_t():
    vbox:
        transclude

style y_base is default:
    xalign 0.5
    size 18

style y_derived is y_base:
    clear
    take y_base
    size 20

style y_small variant "small":
    size 10
