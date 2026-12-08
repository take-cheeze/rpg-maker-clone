screen hud():
    frame:
        xalign 1.0
        yalign 0.0
        hbox:
            spacing 8
            add "eileen happy"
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

screen title_buttons(gap=6):
    vbox:
        spacing gap
        textbutton "Start" action Start()
        textbutton "Load" action ShowMenu("load")
        textbutton "Quit" action Quit(confirm=False)

screen main_menu():
    tag menu
    add "bg room"
    frame:
        xalign 0.5
        yalign 0.5
        has vbox
        spacing 12
        text "[config.name]" size 32
        use title_buttons(8)

screen choice(items):
    vbox:
        xalign 0.5
        ypos 120
        spacing 8
        for i in items:
            textbutton i.caption action i.action

screen say(who, what):
    window:
        xalign 0.5
        yalign 1.0
        xsize 1200
        ysize 200
        text what id "what"
