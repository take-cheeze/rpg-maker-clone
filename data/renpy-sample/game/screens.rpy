# Without a gui a frame, bar or button draws only what its style gives it.
style frame:
    background Solid("#101030c8")
    padding (12, 12)

style bar:
    left_bar Solid("#80a0ff")
    right_bar Solid("#202040c8")

style button:
    xpadding 8

screen hud():
    frame:
        xalign 1.0
        yalign 0.0
        hbox:
            spacing 8
            add "eileen happy"
            text "Gold: [gold]"
            # Read-only, and a slider that takes the pointer over dialogue.
            bar value StaticValue(gold, 100) xsize 80
            bar value AnimatedValue(gold, 100, 0.05, 0) xsize 80
            bar value Preference("music volume") xsize 120

# Holds a generator renpy.show_screen handed it (script.rpy keep_gens).
screen keeper(it):
    text "Kept" xalign 0.0 yalign 0.0

screen pick_one():
    modal True
    key "K_ESCAPE" action Return(0)
    frame:
        xalign 0.5
        yalign 0.5
        vbox:
            spacing 8
            text "How do you feel?"
            bar value AnimatedValue(gold, 100, 0.05, 100) xsize 80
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
        textbutton "Continue" action FileLoad("auto-1")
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
    style_prefix "choice"
    vbox:
        for i in items:
            textbutton i.caption action i.action

style choice_vbox:
    xalign 0.5
    ypos 120
    spacing gui.choice_spacing

style choice_button_text is button_text:
    color "#ffffcc"

screen say(who, what):
    style_prefix "say"
    window:
        id "window"
        if who is not None:
            window:
                id "namebox"
                style "namebox"
                text who id "who"
        text what id "what"

style namebox:
    xpos 16
    ypos 8
    padding (8, 2)
    background Solid("#00000080")

style say_dialogue:
    xpos 24
    ypos 52
    xsize 1150

# The quick menu over the say window; Prefs opens the built-in
# preferences screen, as this game defines no `screen preferences`.
screen quick_menu():
    hbox:
        style_prefix "quick"
        xalign 0.5
        yalign 1.0
        textbutton _("Back") action Rollback()
        textbutton _("Skip") action Skip()
        textbutton _("Auto") action Preference("auto-forward", "toggle")
        textbutton _("Q.Save") action QuickSave()
        textbutton _("Prefs") action ShowMenu("preferences")

init python:
    config.overlay_screens.append("quick_menu")

style quick_button_text:
    size 14
    idle_color "#aaaaaa"
    hover_color "#ffffff"

transform fade_in:
    alpha 0.0
    linear 0.5 alpha 1.0

screen extras():
    on "show" action [SetVariable("extras_seen", True), ShowMenu("preferences")]
    frame:
        xalign 0.0
        yalign 0.0
        xsize 320
        has vbox
        text "A screen line long enough that it has to wrap inside this frame."
        bar value StaticValue(gold, 100)
        viewport:
            xysize (280, 40)
            scrollbars "vertical"
            vbox:
                text "Row one"
                text "Row two"
        input value VariableInputValue("player") length 8
        input value DictInputValue(answers, "pet", default=False) mask "*" copypaste True
        text "Fades in" at fade_in

style window:
    background Solid("#101030c8")
    xalign 0.5
    yalign 1.0
    xsize 1200
    ysize gui.textbox_height

# One pick runs voice actions and preferences; each pair ends where it
# began, so the saved settings stay put from run to run.
screen voice_prefs():
    vbox:
        textbutton "Voice settings" action [ToggleVoiceMute("eileen"), ToggleVoiceMute("eileen"), VoiceReplay(), Preference("music mute", "enable"), Preference("music mute", "disable"), Preference("self voicing", "enable"), Preference("self voicing", "disable"), Preference("high contrast text", "enable"), Preference("high contrast text", "disable"), Preference("show empty window", "hide"), Preference("show empty window", "show"), Return()]

# renpy.input(screen="code_input") types into this screen; the probe has no
# text entry, so it only logs that the screen was picked.
screen code_input(prompt):
    modal True
    frame:
        xalign 0.5
        yalign 0.5
        has vbox
        text prompt
        input length 6

# MainMenu()/Quit() ask through this screen (the probe answers No).
screen confirm(message, yes_action, no_action):
    modal True
    key "game_menu" action no_action
    frame:
        xalign 0.5
        yalign 0.5
        has vbox
        text message
        textbutton "Yes" action yes_action
        textbutton "No" action no_action

# An imagemap: hotspots crop the hover image over the ground, and the
# probe's confirm tap picks the first one.
screen town_map():
    imagemap:
        ground "bg room"
        hover "eileen happy"
        auto "town %s"
        alpha False
        hotspot (40, 40, 100, 100) action Return("park") alt "Park"
        hotspot (200, 40, 100, 100) action Return("shop") alt "Shop"
        hotbar (40, 200, 260, 20) value VariableValue("gold", 20)

screen ticker():
    modal True
    default t = Ticker()
    add t

screen shout_one():
    modal True
    vbox:
        textbutton "Yes" action Shout("yes")
        textbutton "No" action Shout("no")
