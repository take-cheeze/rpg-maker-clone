#!/usr/bin/env python3
# Generates the compiled-script fixtures under scripts/renpy/fixtures/rpyc/,
# read by scripts/renpy/testbed_check.rb and the rpyc boot smoke.
#
# The renpy.ast classes are emulated here with the module/class names and the
# pickled state Ren'Py itself writes (renpy/script.py, renpy/cslots.pyx,
# renpy/object.py), so Python's own pickle and zlib produce genuine files:
#   * script.rpyc, archived.rpyc (inside scripts.rpa): "RENPY RPC2" slot
#     table, highest pickle protocol, Ren'Py 8 cslot state (None, {slots}),
#     PyCode's tuple state and renpy.astsupport.PyExpr strings.
#   * legacy.rpyc: Ren'Py 6/7 shape -- a bare zlib'd protocol-2 pickle,
#     dict state, renpy.ast.PyExpr.
#   * shadow.rpyc next to shadow.rpy: the .rpy must win.
# Run:
#   python3 scripts/renpy/gen_rpyc_fixture.py

import copyreg
import os
import pickle
import struct
import sys
import types
import zlib

ROOT = os.path.dirname(os.path.abspath(__file__))
GAME = os.path.join(ROOT, "fixtures", "rpyc", "game")


def module(name):
    m = types.ModuleType(name)
    sys.modules[name] = m
    return m


renpy = module("renpy")
ast = module("renpy.ast")
astsupport = module("renpy.astsupport")
revertable = module("renpy.revertable")
renpy.ast = ast
renpy.astsupport = astsupport
renpy.revertable = revertable

# Toggled per file: True pickles like Ren'Py 8's cslots, False like the
# Ren'Py 6/7 Object.__getstate__ dict.
CSLOTS = [True]


class Node:
    def __init__(self, lineno, **fields):
        self.filename = "game/script.rpy"
        self.linenumber = lineno
        self.col_offset = 0
        self.next = None
        for k, v in fields.items():
            setattr(self, k, v)

    def __reduce_ex__(self, protocol):
        d = dict(self.__dict__)
        if CSLOTS[0]:
            return (copyreg.__newobj__, (type(self),), (None, d))
        if "_name" in d:
            d["name"] = d.pop("_name")
        d.pop("col_offset")
        return (copyreg.__newobj__, (type(self),), d)


for cls in ["Say", "Init", "Label", "Python", "EarlyPython", "Image", "Show",
            "Scene", "Hide", "With", "Call", "Return", "Menu", "Jump", "Pass",
            "While", "If", "UserStatement", "Define", "Default", "Transform", "Screen"]:
    c = type(cls, (Node,), {"__module__": "renpy.ast"})
    setattr(ast, cls, c)


class PyCode:
    def __init__(self, source, line, mode="exec"):
        self.source = source
        self.line = line
        self.mode = mode

    def __reduce_ex__(self, protocol):
        # 0xdeadbeef: a hashcode past 31 bits, which pickles as LONG1.
        state = (1, self.source, ("game/script.rpy", self.line), self.mode, 3, 0xDEADBEEF, 0)
        return (copyreg.__newobj__, (type(self),), state)


PyCode.__module__ = "renpy.ast"
ast.PyCode = PyCode


class PyExpr(str):
    def __new__(cls, s, line=1):
        self = str.__new__(cls, s)
        self.line = line
        return self

    def __getnewargs__(self):
        return (str(self), "game/script.rpy", self.line)

    def __reduce_ex__(self, protocol):
        return (copyreg.__newobj__, (type(self),) + self.__getnewargs__())


PyExpr.__module__ = "renpy.astsupport"
astsupport.PyExpr = PyExpr


class OldPyExpr(PyExpr):
    pass


OldPyExpr.__module__ = "renpy.ast"
OldPyExpr.__name__ = OldPyExpr.__qualname__ = "PyExpr"
ast.PyExpr = OldPyExpr


class RevertableList(list):
    pass


RevertableList.__module__ = "renpy.revertable"
revertable.RevertableList = RevertableList



class Located:
    """renpy.atl / renpy.sl2.slast nodes: plain-object dict state, the
    (filename, line) in `loc` (ATL) or `location` (SL2)."""

    LOC = "loc"

    def __init__(self, lineno, **fields):
        setattr(self, self.LOC, ("game/script.rpy", lineno))
        for k, v in fields.items():
            setattr(self, k, v)


atl = module("renpy.atl")
renpy.atl = atl
for cls in ["RawBlock", "RawMultipurpose", "RawRepeat"]:
    setattr(atl, cls, type(cls, (Located,), {"__module__": "renpy.atl"}))

sl2 = module("renpy.sl2")
slast = module("renpy.sl2.slast")
renpy.sl2 = sl2
sl2.slast = slast
for cls in ["SLScreen", "SLDisplayable", "SLIf", "SLBlock"]:
    setattr(slast, cls, type(cls, (Located,), {"__module__": "renpy.sl2.slast", "LOC": "location"}))


def global_ref(path):
    # A stand-in for the displayable callable SL2 keeps, pickled by name.
    mod, name = path.rsplit(".", 1)
    parts = mod.split(".")
    for i in range(1, len(parts) + 1):
        if ".".join(parts[:i]) not in sys.modules:
            module(".".join(parts[:i]))
    fn = type(name, (), {"__module__": mod})
    setattr(sys.modules[mod], name, fn)
    return fn


MultiBox = global_ref("renpy.display.layout.MultiBox")
Text = global_ref("renpy.text.text.Text")
TextButton = global_ref("renpy.ui._textbutton")

A = ast


def mp(line, warper=None, duration="0", props=(), exprs=()):
    return atl.RawMultipurpose(line, warper=warper, duration=duration, properties=list(props),
                               expressions=list(exprs), splines=[], revolution=None, circles="0",
                               warp_function=None)


def sl(line, fn, style, pos=(), kw=(), children=()):
    return slast.SLDisplayable(line, displayable=fn, style=style, positional=list(pos), keyword=list(kw),
                               children=list(children))


def say(line, who, what, **kw):
    return A.Say(line, who=who, what=what, with_=None, attributes=None, **kw)


def imspec(name, tag=None, at=(), layer=None, behind=()):
    return (tuple(name.split()), None, tag, list(at), layer, None, list(behind))


def py(line, src):
    return A.Python(line, code=PyCode(src, line), store="store", hide=False)


def init(line, prio, *block):
    return A.Init(line, block=list(block), priority=prio)


def us(line, text):
    return A.UserStatement(line, line=text, parsed=None, block=RevertableList())


def script_stmts():
    E = PyExpr
    return [
        init(1, 0, A.Define(1, varname="e", store="store", operator="=",
                            index=None, code=PyCode(E('Character("Eileen")'), 1))),
        init(2, 500, A.Image(2, imgname=("bg", "room"), code=PyCode(E('"bg.png"'), 2), atl=None)),
        init(3, 0, py(4, "flag = True\nif flag:\n    count = 1")),
        init(6, 0, A.Default(6, varname="seen", store="store", code=PyCode(E("False"), 6))),
        A.Label(8, _name="start", block=[
            A.Scene(9, imspec=imspec("bg room"), layer="master", atl=None),
            A.Show(10, imspec=imspec("eileen happy", at=["left"]), atl=None),
            A.With(11, expr="None", paired="dissolve"),
            A.Show(11, imspec=imspec("eileen happy"), atl=None),
            A.With(11, expr="dissolve", paired=None),
            say(12, "e", "Compiled hello."),
            say(13, None, "Narrated line."),
            py(14, "count += 1"),
            us(15, "nvl clear"),
            us(16, "pause 0.5"),
            us(17, "window hide"),
            us(18, 'play sound "audio/beep.wav"'),
            us(19, "show screen hud"),
            A.Call(20, label="legacy", expression=False, arguments=None, global_label=""),
            A.Pass(20),
            A.Menu(21, items=[
                ("Pick one.", "True", None),
                ("Go left", "True", [say(23, "e", "You went left."), A.Jump(24, target="after", expression=False)]),
                ("Go right", E("flag"), [say(26, "e", "You went right.")]),
            ], set=None, with_=None, has_caption=True, arguments=None, item_arguments=None),
            A.If(27, entries=[
                (E("count > 1"), [say(28, "e", "Big count.")]),
                (E("True"), [say(30, "e", "Small count.")]),
            ]),
            A.While(31, condition=E("count < 3"), block=[py(32, "count += 1")]),
            A.Jump(33, target="after", expression=False, global_label=""),
        ]),
        A.Label(34, _name="after", block=[
            A.Hide(35, imspec=imspec("eileen")),
            A.Show(35, imspec=imspec("eileen happy"),
                   atl=atl.RawBlock(35, statements=[mp(35, "ease", "0.5", [("xalign", E("0.25"))]), mp(35, exprs=[("slide", None)])],
                                    animation=False)),
            say(36, "e", "After the menu."),
            A.Jump(37, target="archived", expression=False, global_label=""),
        ]),
        init(38, 0, A.Transform(38, varname="slide", parameters=None, store="store", atl=atl.RawBlock(38, statements=[
            mp(39, props=[("xalign", E("0.0"))]),
            mp(40, "linear", "0.5", [("xalign", E("1.0"))]),
            atl.RawRepeat(41, repeats=E("2")),
        ], animation=False))),
        init(42, -500, A.Screen(42, screen=slast.SLScreen(
            42, name="hud", parameters=None, keyword=[], children=[
                sl(43, MultiBox, "vbox", kw=[("xalign", E("0.5"))], children=[
                    sl(44, Text, "text", pos=[E('"Compiled HUD"')], kw=[("size", E("20"))]),
                    slast.SLIf(45, entries=[
                        (E("seen"), slast.SLBlock(45, keyword=[], children=[
                            sl(46, TextButton, "button", pos=[E('"Back"')], kw=[("action", E("Return()"))]),
                        ])),
                    ]),
                ]),
            ]))),
    ]


def legacy_stmts():
    return [
        A.Label(1, _name="legacy", block=[
            say(2, "e", "From a legacy rpyc."),
            A.Python(3, code=PyCode(OldPyExpr("legacy = 1"), 3), store="store", hide=False),
            A.Return(4, expression=None),
        ]),
    ]


def pickled(stmts, protocol):
    data = {"version": 5003000, "key": "unlocked"}
    return pickle.dumps((data, stmts), protocol=protocol)


def rpc2(blob):
    # renpy/script.py write_rpyc_header/write_rpyc_data: the magic, three
    # (slot, start, length) words, then each slot's zlib data appended.
    header = b"RENPY RPC2"
    slots = []
    body = b""
    start = len(header) + 12 * 3
    for slot, data in ((1, zlib.compress(blob, 3)), (2, zlib.compress(blob, 3))):
        slots.append(struct.pack("III", slot, start + len(body), len(data)))
        body += data
    slots.append(struct.pack("III", 0, 0, 0))
    return header + b"".join(slots) + body + b"\0" * 16  # trailing md5


def rpa(members):
    key = 0x4242424242424242
    header_len = 42
    data = bytearray()
    index = {}
    for name, blob in members.items():
        index[name] = [(header_len + len(data), len(blob), b"")]
        data += blob
    packed = zlib.compress(pickle.dumps(index, protocol=4))
    header = ("RPA-3.0 %016x %016x\n" % (header_len + len(data), key)).encode()
    return header + bytes(b ^ (key & 0xFF) for b in data) + packed


def write(name, blob):
    with open(os.path.join(GAME, name), "wb") as f:
        f.write(blob)
    print("wrote", name, len(blob), "bytes")


def main():
    os.makedirs(GAME, exist_ok=True)
    CSLOTS[0] = True
    write("script.rpyc", rpc2(pickled(script_stmts(), pickle.HIGHEST_PROTOCOL)))
    shadow = [A.Label(1, _name="shadow", block=[say(2, None, "from the rpyc")])]
    write("shadow.rpyc", rpc2(pickled(shadow, pickle.HIGHEST_PROTOCOL)))
    archived = [A.Label(1, _name="archived", block=[say(2, "e", "From an archived rpyc."), A.Return(3, expression=None)])]
    write("scripts.rpa", rpa({"archived.rpyc": rpc2(pickled(archived, pickle.HIGHEST_PROTOCOL))}))
    CSLOTS[0] = False
    write("legacy.rpyc", zlib.compress(pickled(legacy_stmts(), 2)))


if __name__ == "__main__":
    main()
