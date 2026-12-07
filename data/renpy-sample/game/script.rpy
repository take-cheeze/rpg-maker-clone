define config.name = "Renpy Sample"
define config.screen_width = 1280
define config.screen_height = 720

define e = Character("Eileen")

label start:
    scene bg room with dissolve
    with None
    show eileen happy
    e "Hello, world."
    e "Tagged {b}bold{/b} and {color=#f00}red{/color}, then {w} wait."
    hide eileen
    nvl show
    "First NVL line."
    "Second NVL line."
    nvl clear
    nvl hide
    pause 0.5
    window hide
    window auto
    play sound audio/beep.wav
    stop sound
    menu:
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
