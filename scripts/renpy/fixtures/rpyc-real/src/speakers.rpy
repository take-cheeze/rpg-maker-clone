# Say statements whose speaker is an expression (lexer.say_expression).
define xs_cast = [xa_e]

label xs_start:
    store.xa_e "Store."
    xs_cast[0] happy "List."
    xs_cast [0] @ sad "Spaced." with dissolve
    "Lit" sad "String speaker."
    return
