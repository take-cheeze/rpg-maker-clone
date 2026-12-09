define x_name = "Extra"
define xs.flag = True
default x_count = 0
default persistent.x_seen = False
image x bg = "images/bg room.png"
image x anim:
    "images/eileen happy.png"
    pause 0.5
    "images/bg room.png"
    repeat

transform x_bounce(dist=0.1):
    xalign 0.0
    ease 0.5 xalign 1.0
    linear 0.25 yalign 0.5
    pause 0.1
    repeat 2

transform x_par:
    parallel:
        xalign 0.0
        linear 1.0 xalign 1.0
    parallel:
        alpha 0.0
        linear 1.0 alpha 1.0
    block:
        zoom 1.0
        repeat

init python:
    def x_helper(a, b=2):
        return a + b

init 5 python:
    x_late = 1

label x_start:
    show eileen happy:
        xalign 0.25
        linear 0.5 xalign 0.75
    "Extra start."
    $ x_count += 1
    python:
        x_count += 1
        x_count = x_helper(x_count)
    call x_target(1, b=3)
    call expression "x_tar" + "get" pass (2)
    $ x_where = "x_end"
    jump expression x_where

label x_target(a, b=2, *rest, **kw):
    if a > 1:
        "Big a."
    elif a == 1:
        "One a."
    else:
        "Small a."
    while x_count < 5:
        $ x_count += 1
    return

label x_end:
    menu:
        "Choose."
        "Hidden" if x_count > 100:
            "Never."
        "Shown":
            "Picked shown."
    menu x_named:
        "Plain":
            pass
    show screen x_screen
    hide screen x_screen
    return

screen x_screen(title="Extra"):
    vbox:
        xalign 0.5
        spacing 4
        text title size 24
        hbox:
            textbutton "A" action Return(1)
            textbutton "B" action Return(2)
        if x_count > 2:
            text "Many"
        elif x_count == 1:
            text "One"
        else:
            text "Few"
        for i in range(3):
            text "Row [i]"
        use x_inner(2)

screen x_inner(n):
    text "Inner [n]"

translate french strings:
    old "Extra start."
    new "Debut extra."
