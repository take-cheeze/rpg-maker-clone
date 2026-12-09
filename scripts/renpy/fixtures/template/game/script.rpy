define e = Character("Eileen")

label start:
    e "The template's say screen draws this."
    "A narrated line long enough that the template's dialogue width has to wrap it onto a second row of the box."
    menu:
        "Left":
            e "Left it is."
        "Right":
            e "Right it is."
    "The end."
    return
