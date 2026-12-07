# VENEER_PLACE: internal flash (0x0) and the QSPI window (0x04000000) are 64 MB apart, past a Thumb-2 bl's reach, so
# each call across goes through an 8-byte linker veneer: one per target symbol (IPA-ICF aliases each get their own)
# and per calling output section. app/wio/exidx_merge.py links twice; between the links plan() reads the first one
# and moves single functions across where that removes more veneer bytes than it adds:
#   down  a libmruby function in internal flash that only QSPI code calls and whose address is never stored, when
#         neither region grows: it is no bigger than the QSPI veneers it saves, so no real code leaves internal flash.
#   up    a QSPI function, when internal flash shrinks by more than a quarter of what QSPI grows (QSPI_WEIGHT).
# The second link puts the moves in the internal pin list (internal_fragment); verify() checks each one landed.
# WIO_VENEER_PLACE=0 leaves the placement alone.
import bisect
import fnmatch
import heapq
import re
import struct
import subprocess

VENEER = 8
QSPI_START = 0x04000000
QSPI_WEIGHT = 0.25
# The output sections code lands in (app/wio/qspi_xip.ld): pins, then QSPI, then the internal catch-all.
OUTPUTS = {".text": "T", ".qspi_text": "Q", ".text_rest": "R"}
LIBMRUBY = re.compile(r"\.ltrans\.o$|libmruby\.a\(")


def _region(group):
    return "Q" if group == "Q" else "I"


class Section:
    __slots__ = ("name", "addr", "size", "file", "group", "stmt", "syms")

    def __init__(self, name, addr, size, file, group, stmt):
        self.name, self.addr, self.size, self.file, self.group, self.stmt = name, addr, size, file, group, stmt
        self.syms = ()


def parse_map(path):
    """The input sections of OUTPUTS, each with the index of the `*(...)` statement of .text that took it (None
    elsewhere), and the number of those statements."""
    out, group, stmt, pending = [], None, -1, None
    for line in open(path, errors="replace").read().split("\n"):
        if line and not line.startswith(" "):
            group = OUTPUTS.get(line.split()[0])
            pending = None
            continue
        if group is None:
            continue
        if line.startswith(" *(") and group == "T":
            stmt += 1
            continue
        m = re.match(r"^ (\.\S+)\s*$", line)
        if m:
            pending = m.group(1)
            continue
        m = re.match(r"^ (\.\S+)?\s+0x([0-9a-f]+)\s+0x([0-9a-f]+)\s+(\S.*)$", line)
        if m and (m.group(1) or pending):
            name = m.group(1) or pending
            if not m.group(4).startswith("linker stubs"):
                out.append(Section(name, int(m.group(2), 16), int(m.group(3), 16), m.group(4).strip(), group,
                                   stmt if group == "T" else None))
        pending = None
    return out, stmt + 1


def _symbols(elf):
    """FUNC symbols: address -> names (an address with several is ICF's aliases)."""
    data = open(elf, "rb").read()
    shoff = struct.unpack_from("<I", data, 0x20)[0]
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x2E)
    raw = [struct.unpack_from("<10I", data, shoff + i * shentsize) for i in range(shnum)]
    names = raw[shstrndx][4]
    secs = {data[names + r[0]:data.index(b"\0", names + r[0])].decode(): r for r in raw}
    symtab, strtab = secs[".symtab"], secs[".strtab"][4]
    out = {}
    for i in range(symtab[5] // 16):
        name_off, value, size, info, _, shndx = struct.unpack_from("<IIIBBH", data, symtab[4] + i * 16)
        if info & 0xF == 2 and shndx:
            out.setdefault(value & ~1, set()).add(data[strtab + name_off:data.index(b"\0", strtab + name_off)].decode())
    # Every word the image holds, in code and data: a function whose address is among them may be called through it.
    words = {}
    for r in raw:
        if r[1] == 1 and r[2] & 2 and r[5]:  # PROGBITS, SHF_ALLOC
            body = data[r[4]:r[4] + r[5]]
            for off in range(r[3] & 1, len(body) - 3, 2):
                w = struct.unpack_from("<I", body, off)[0]
                words[w] = words.get(w, 0) + 1
    return out, words


_HDR = re.compile(r"^([0-9a-f]+) <(.*)>:$")
_BR = re.compile(r"^\s+([0-9a-f]+):\s+(?:bl|b[a-z]*\.w)\s+([0-9a-f]+) <([^>+]+)>$")
_MOVT = re.compile(r"^\s+[0-9a-f]+:\s+movt")
_WORD = re.compile(r"^\s+[0-9a-f]+:\s+\.word\s+0x([0-9a-f]+)")


def _branches(elf, objdump):
    """(site, target address, symbol name) of each direct branch out of a function, veneers followed."""
    veneer, raw, pend, movt = {}, [], None, False
    dis = subprocess.run([objdump, "-d", "--no-show-raw-insn", elf], check=True, capture_output=True, text=True).stdout
    for line in dis.split("\n"):
        m = _HDR.match(line)
        if m:
            pend = int(m.group(1), 16) if m.group(2).endswith("_veneer") else None
            if pend is not None:
                veneer[pend] = [None, m.group(2)[2:-len("_veneer")]]
            continue
        if pend is not None:
            m = _WORD.match(line)
            if m:
                veneer[pend][0] = int(m.group(1), 16) & ~1
                pend = None
            continue
        movt = movt or _MOVT.match(line) is not None
        m = _BR.match(line)
        if m:
            raw.append((int(m.group(1), 16), int(m.group(2), 16), m.group(3)))
    out = []
    # A veneer's own literal is its target's address: not a pointer anything else calls through.
    targets = [t | 1 for t, _ in veneer.values()]
    for site, target, name in raw:
        via = target in veneer
        if via:
            target, name = veneer[target]
        out.append((site, target, name, via))
    return out, targets, movt


def _qspi_globs(path):
    """(file glob, [section globs]) of qspi_xip_text.ld's statements."""
    out = []
    for line in open(path):
        m = re.match(r"^(\S+)\((.*)\)\s*$", line.strip())
        if m:
            out.append((m.group(1), m.group(2).split()))
    return out


def _goes_to_qspi(sec, globs):
    f = re.sub(r"\(([^()]*)\)$", r":\1", sec.file)
    return any(fnmatch.fnmatchcase(f, fg) and any(fnmatch.fnmatchcase(sec.name, s) for s in ss) for fg, ss in globs)


class Plan:
    def __init__(self):
        self.up, self.down, self.sections, self.before, self.after = [], [], [], 0, 0


def plan(elf, map_path, objdump, text_fragment):
    every, statements = parse_map(map_path)
    secs = sorted((s for s in every if s.name.startswith(".text") and s.size), key=lambda s: s.addr)
    starts = [s.addr for s in secs]
    counts = {}
    for s in secs:
        counts[s.name] = counts.get(s.name, 0) + 1

    def unit(addr):
        i = bisect.bisect_right(starts, addr) - 1
        return i if i >= 0 and addr < secs[i].addr + max(secs[i].size, 1) else None

    syms, words = _symbols(elf)
    # The words are the only way an address is stored unless the code builds one with movw/movt.
    branches, veneer_words, movt = _branches(elf, objdump)
    for w in veneer_words:
        words[w] -= 1
    veneers = len(veneer_words)
    # A call names its target by one of the target's symbols; through a veneer the name is the veneer's. A direct
    # call to an address with several names may use any, so it counts as its own name (an upper bound on veneers).
    callers = {}  # (unit, name) -> {caller unit: sites}
    calls = {}  # caller unit -> keys
    for site, target, name, via in branches:
        cu, tu = unit(site), unit(target)
        if cu is None or tu is None or cu == tu:
            continue
        if not via and len(syms.get(target, ())) > 1:
            name = ("direct", cu)
        key = (tu, name)
        callers.setdefault(key, {}).setdefault(cu, 0)
        callers[key][cu] += 1
        calls.setdefault(cu, set()).add(key)
    keys_of = {}
    for key in callers:
        keys_of.setdefault(key[0], []).append(key)
    group = [s.group for s in secs]
    orig = list(group)

    def veneer_bytes(key):
        here = _region(group[key[0]])
        out = {"I": 0, "Q": 0}
        for g in {group[c] for c in callers[key]}:
            if _region(g) != here:
                out[_region(g)] += VENEER
        return out

    def local(u):
        t = {"I": 0, "Q": 0}
        t[_region(group[u])] += secs[u].size
        for key in keys_of.get(u, []) + list(calls.get(u, ())):
            for r, n in veneer_bytes(key).items():
                t[r] += n
        return t

    def delta(u):
        b = local(u)
        o = group[u]
        group[u] = "T" if o == "Q" else "Q"
        a = local(u)
        group[u] = o
        return a["I"] - b["I"], a["Q"] - b["Q"]

    globs = _qspi_globs(text_fragment)

    def movable(u):
        s = secs[u]
        if group[u] != orig[u] or counts[s.name] != 1 or not s.name.startswith(".text."):
            return False
        if group[u] == "Q":
            return True
        return (not movt and group[u] == "T" and s.stmt is not None and s.stmt >= 2 and LIBMRUBY.search(s.file)
                and keys_of.get(u) and not words.get(s.addr | 1) and _goes_to_qspi(s, globs)
                and all(group[c] == "Q" for key in keys_of[u] for c in callers[key]))

    def score(u):
        di, dq = delta(u)
        if group[u] == "Q":
            return di + QSPI_WEIGHT * dq if di < 0 and di + QSPI_WEIGHT * dq < 0 else None
        return di + QSPI_WEIGHT * dq if di <= 0 and dq <= 0 and (di or dq) else None

    def total():
        n = 0
        for key in callers:
            here = _region(group[key[0]])
            n += sum(1 for g in {group[c] for c in callers[key]} if _region(g) != here)
        return n

    result = Plan()
    result.before = total()
    heap = []
    for u in range(len(secs)):
        if movable(u):
            v = score(u)
            if v is not None:
                heap.append((v, u))
    heapq.heapify(heap)
    while heap:
        v, u = heapq.heappop(heap)
        if not movable(u):
            continue
        nv = score(u)
        if nv is None:
            continue
        if nv > v:
            heapq.heappush(heap, (nv, u))
            continue
        group[u] = "T" if group[u] == "Q" else "Q"
        near = {key[0] for key in calls.get(u, ())}
        for key in keys_of.get(u, []) + list(calls.get(u, ())):
            near.update(callers[key])
        for n in near:
            if movable(n):
                x = score(n)
                if x is not None:
                    heapq.heappush(heap, (x, n))
    result.after = total()
    result.sections, result.statements, result.veneers = every, statements, veneers
    result.up = [secs[u] for u in range(len(secs)) if orig[u] == "Q" and group[u] != "Q"]
    result.down = [secs[u] for u in range(len(secs)) if orig[u] != "Q" and group[u] == "Q"]
    for s in result.up + result.down:
        s.syms = sorted(syms.get(s.addr & ~1, ()))
    return result


def internal_fragment(fragment, p):
    """qspi_xip_internal.ld with each statement that matches a `down` section spelled out as the sections it took in
    the first link, less those, and the `up` sections pinned after it."""
    lines = [ln for ln in open(fragment).read().split("\n") if ln.strip()]
    # The first two statements of .text are .sketch_boot's and .isr_vector's; the fragment's lines follow.
    if p.statements != len(lines) + 2:
        raise SystemExit("veneer_place: the map has %d statements in .text, %s has %d lines"
                         % (p.statements, fragment, len(lines)))
    down = {s.name for s in p.down}
    took = {}
    for s in p.sections:
        if s.stmt is not None and s.stmt >= 2:  # the first two are .sketch_boot and .isr_vector
            took.setdefault(s.stmt - 2, []).append(s.name)
    out = []
    for i, line in enumerate(lines):
        names = took.get(i, [])
        # A later statement whose globs match a `down` section would take it once the earlier one no longer does.
        m = re.match(r"^\S+\((.*)\)$", line.strip())
        pats = m.group(1).split() if m else []
        if any(fnmatch.fnmatchcase(n, g) for n in down for g in pats):
            kept = [n for n in names if n not in down]
            if kept:
                out.append("*(%s)" % " ".join(kept))
        else:
            out.append(line)
    out += ["*(%s)" % s.name for s in p.up]
    return "\n".join(out) + "\n"


def verify(elf, p):
    """Each moved function landed where the plan put it."""
    syms, _ = _symbols(elf)
    by_name = {}
    for addr, names in syms.items():
        for n in names:
            by_name.setdefault(n, []).append(addr)
    bad = []
    for want_q, moved in ((False, p.up), (True, p.down)):
        for s in moved:
            addrs = [a for n in s.syms for a in by_name.get(n, ())]
            if not addrs or any((a >= QSPI_START) != want_q for a in addrs):
                bad.append(s.name)
    if bad:
        raise SystemExit("veneer_place: %d moved sections did not land as planned: %s" % (len(bad), bad[:5]))
