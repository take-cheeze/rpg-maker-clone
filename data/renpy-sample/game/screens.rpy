screen hud():
    frame:
        xalign 1.0
        yalign 0.0
        text "Gold: [gold]"

screen pick_one():
    modal True
    key "K_ESCAPE" action Return(0)
    frame:
        xalign 0.5
        yalign 0.5
        vbox:
            spacing 8
            text "How do you feel?"
            textbutton "Happy" action [SetVariable("mood", "happy"), Return(1)]
            textbutton "Sad" action Return(2)
            if gold > 100:
                textbutton "Rich" action Jump("right")
            null height 8
            textbutton "Nothing"
