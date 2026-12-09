define xa_e = Character("XA", image="xa")
define xa_flag = False
image xa happy = "images/eileen happy.png"
image xa sad = "images/bg room.png"
init offset = 1

layeredimage xa_li:
    always:
        "images/eileen happy.png"
    group face:
        attribute calm default:
            "images/eileen happy.png"
        attribute angry "images/bg room.png"
    group extra auto
    attribute hat if_not ["angry"]:
        "images/bg room.png"
    if xa_flag:
        "images/bg room.png"
    else:
        "images/eileen happy.png"

image xa blink:
    "images/eileen happy.png"
    pause 0.5
    "images/bg room.png"
    pause 0.5
    repeat

transform xa_t(x=0.5, d=1.0):
    xalign x
    linear d alpha 0.5
    rotate 45
    crop (0, 0, 10, 10)

label xa_start:
    show xa happy
    xa_e sad "Sad."
    xa_e @ happy "Briefly."
    xa_e happy @ sad -happy "Mixed." with dissolve
    "Narr." with fade
    show xa_li angry at xa_t(0.2)
    jump .sub
label .sub:
    call .sub2
    return
label .sub2:
    return
