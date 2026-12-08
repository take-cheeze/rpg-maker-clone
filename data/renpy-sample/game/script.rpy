define config.name = "Renpy Sample"
define config.screen_width = 1280
define config.screen_height = 720

define e = Character("Eileen", color="#c8ffc8")
define s = Character("Sam", kind=nvl, color="#ffc8c8")

label start:
    scene bg room with dissolve
    with None
    show eileen happy
    e "Hello, world."
    show eileen happy at left
    e "This line is long on purpose, so the dialogue window has to wrap it at the spaces between words instead of clipping it at the right edge, and it keeps going for a while longer to make sure it takes at least two rows at any font size the engine picks."
    e "Tagged {b}bold{/b} and {color=#f00}red{/color}, then {w} wait."
    extend " And more."
    hide eileen
    nvl show
    "First NVL line."
    "Second NVL line."
    nvl clear
    nvl hide
    s "An NVL character line."
    "Sylvie" "A string speaker."
    centered "Centered text."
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
