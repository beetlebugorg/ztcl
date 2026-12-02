#!/usr/bin/env python3
# Reports where the bytes of a WebAssembly module are.
#
#   python3 -I tools/wasm-size.py FILE.wasm [--top N] [--match TEXT] [--tsv]
#   python3 -I tools/wasm-size.py FILE.wasm --parts [--same STRIPPED.wasm]
#
# It prints the size of each section, the exports, the largest functions,
# the code bytes for each group of functions, and the largest data
# segments. A group is the first part of the name of a function in the
# name section: for Zig code, that is the source file of the root module
# (`interp` for src/interp.zig) or the first namespace of a library
# (`fmt` for std.fmt). `--match TEXT` lists each function with TEXT in
# its name. `--tsv` prints one line for each function: size, group, name.
#
# `--parts` prints the tables of docs/dev/wasm-size.md for #1261, in
# Markdown: the code and the data of each part (PARTS below), with gzip,
# and the generic functions with the most copies. The data of a part is
# an estimate: the code of each function is decoded, each address of the
# data segment that it uses (an i32.const or the offset of a load or a
# store) is a start, and the bytes from a start to the next one go to
# the parts of the functions that use the start. A slice in the data
# (an address of the segment and a length) is a start too, for the parts
# of the range that holds the slice. A range of 512 bytes or more that is
# mostly printable goes to the row of texts. `--same STRIPPED.wasm`
# first checks that the build with names has the code and the data of
# the stripped build, so the tables hold for the shipped file.
#
# The module needs its name section, so build it with no strip
# (`zig build wasm-host -Dwasm-names=true` for ztcl-host.wasm).
# SPDX-License-Identifier: BSD-2-Clause
import collections
import gzip
import re
import sys

SECTIONS = {0: "custom", 1: "type", 2: "import", 3: "function", 4: "table", 5: "memory", 6: "global",
            7: "export", 8: "start", 9: "element", 10: "code", 11: "data", 12: "data count", 13: "tag"}


class Reader:
    def __init__(self, data, at=0):
        self.data = data
        self.at = at

    def byte(self):
        b = self.data[self.at]
        self.at += 1
        return b

    def u32(self):
        n = 0
        shift = 0
        while True:
            b = self.byte()
            n |= (b & 0x7F) << shift
            if b < 0x80:
                return n
            shift += 7

    def name(self):
        n = self.u32()
        s = self.data[self.at:self.at + n]
        self.at += n
        return s.decode("utf-8", "replace")

    def skip_init(self):
        # A constant expression ends with the byte 0x0b. The operands of
        # the instructions that an initializer can have are LEB numbers
        # or fixed-size floats, so a walk of the opcodes finds the end.
        while True:
            op = self.byte()
            if op == 0x0B:
                return
            if op in (0x41, 0x42, 0x23, 0xD2):
                self.u32()
            elif op == 0x43:
                self.at += 4
            elif op == 0x44:
                self.at += 8
            elif op == 0xD0:
                self.byte()


def group_of(name):
    # `interp.Interp.findVar` -> interp. A generic keeps the name of its
    # type function: `array_list.Aligned(u8,null).append` -> array_list.
    m = re.match(r"[A-Za-z_][A-Za-z0-9_]*", name)
    return m.group(0) if m else "(no name)"


def parse(data):
    if data[:4] != b"\0asm":
        sys.exit("not a WebAssembly module")
    r = Reader(data, 8)
    sections = []
    imports = 0
    exports = []
    bodies = []
    segments = []
    names = {}
    while r.at < len(data):
        sid = r.byte()
        size = r.u32()
        start = r.at
        end = start + size
        label = SECTIONS.get(sid, str(sid))
        if sid == 0:
            label = "custom: " + r.name()
            if label == "custom: name":
                while r.at < end:
                    sub = r.byte()
                    sub_end = r.u32() + r.at
                    if sub == 1:
                        for _ in range(r.u32()):
                            index = r.u32()
                            names[index] = r.name()
                    r.at = sub_end
        elif sid == 2:
            for _ in range(r.u32()):
                r.name()
                r.name()
                kind = r.byte()
                if kind == 0:
                    r.u32()
                    imports += 1
                elif kind == 1:
                    r.byte()
                    flags = r.byte()
                    r.u32()
                    if flags & 1:
                        r.u32()
                elif kind == 2:
                    flags = r.byte()
                    r.u32()
                    if flags & 1:
                        r.u32()
                elif kind == 3:
                    r.byte()
                    r.byte()
        elif sid == 7:
            for _ in range(r.u32()):
                n = r.name()
                kind = r.byte()
                exports.append((n, kind, r.u32()))
        elif sid == 10:
            for _ in range(r.u32()):
                n = r.u32()
                bodies.append((n, r.at))
                r.at += n
        elif sid == 11:
            for _ in range(r.u32()):
                flags = r.u32()
                offset = None
                if flags & 2:
                    r.u32()
                if flags & 1 == 0:
                    at = r.at
                    r.skip_init()
                    init = data[at:r.at]
                    if init[0] == 0x41:
                        offset = Reader(init, 1).u32()
                n = r.u32()
                segments.append((offset, n, data[r.at:r.at + n]))
                r.at += n
        sections.append((label, size))
        r.at = end
    funcs = [(size, names.get(imports + i, "func[%d]" % (imports + i))) for i, (size, _) in enumerate(bodies)]
    return sections, exports, funcs, segments, [at for _, at in bodies]


# The parts of #1261: each group (the first part of a function name) goes
# to one part. A group that is in no list is "other".
PARTS = [
    ("bytecode loop and compiler", ["vm"]),
    ("interpreter core", ["interp", "ns", "value", "parse", "gc", "gccmd", "infoframe", "location", "datastruct", "pagepool", "fsroot", "tcl9"]),
    ("core commands", ["cmds", "more", "extra", "dict", "listcmd", "listsort", "stringcmd", "child", "trace", "coro", "pkg"]),
    ("TclOO", ["oo"]),
    ("expr and math", ["expr", "expr_diag", "mathns", "math9", "bigint"]),
    ("format and scan", ["format", "scan"]),
    ("regexp", ["regex", "regexp"]),
    ("clock", ["clock"]),
    ("Unicode", ["unicode", "ucd"]),
    ("meters", ["meter", "metercmd"]),
    ("files and channels of the wasm build", ["wasmfiles", "wasmbundle"]),
    ("DOM, events, and the entry points", ["wasm", "wasmdom", "event"]),
    ("Web IDL bridge (web::)", ["wasmweb"]),
    ("device groups (ztcl::device and the sensors)", ["device", "audio", "motion", "location", "notify", "launch", "mac", "wincred", "winfolder", "microvm"]),
    ("point procs and noise", ["point", "noise", "simd"]),
    ("module vt (libghostty-vt)", ["vt", "terminal"]),
    ("module json", ["json"]),
    ("module markdown", ["markdown"]),
    ("module tui", ["tui"]),
    ("module crypto", ["crypto"]),
    ("modules: tensor, text, hello", ["tensor", "text", "hello", "modules"]),
    ("Zig std: fmt (float print and parse)", ["fmt"]),
    ("Zig std: tables and heap", ["array_hash_map", "hash_map", "array_list", "multi_array_list", "heap", "mem", "sort", "hash", "base64", "Io", "math", "lib"]),
    ("compiler_rt", ["compiler_rt"]),
]
PART_OF = {g: label for label, groups in PARTS for g in groups}

# The opcodes with one LEB immediate, and the loads and the stores.
ONE_U32 = {0x0C, 0x0D, 0x10, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0xD2}
VALTYPES = {0x40, 0x7F, 0x7E, 0x7D, 0x7C, 0x7B, 0x70, 0x6F}


def data_refs(data, at, size, lo, hi):
    """The addresses in [lo, hi) that the code body at `at` uses."""
    r = Reader(data, at)
    end = at + size
    out = set()
    for _ in range(r.u32()):
        r.u32()
        r.byte()
    while r.at < end:
        op = r.byte()
        if op in (0x02, 0x03, 0x04):
            if data[r.at] in VALTYPES:
                r.at += 1
            else:
                sleb(r)
        elif op in ONE_U32:
            r.u32()
        elif op == 0x0E:
            for _ in range(r.u32() + 1):
                r.u32()
        elif op == 0x11:
            r.u32()
            r.u32()
        elif op == 0x1C:
            r.at += r.u32()
        elif 0x28 <= op <= 0x3E:
            r.u32()
            off = r.u32()
            if lo <= off < hi:
                out.add(off)
        elif op in (0x3F, 0x40, 0xD0):
            r.byte()
        elif op == 0x41:
            v = sleb(r) & 0xFFFFFFFF
            if lo <= v < hi:
                out.add(v)
        elif op == 0x42:
            sleb(r)
        elif op == 0x43:
            r.at += 4
        elif op == 0x44:
            r.at += 8
        elif op == 0xFC:
            sub = r.u32()
            if sub in (8, 12, 14):
                r.u32()
                if sub == 8:
                    r.byte()
                else:
                    r.u32()
            elif sub == 10:
                r.at += 2
            elif sub == 11:
                r.byte()
            elif sub in (9, 13, 15, 16, 17):
                r.u32()
        elif op in (0xFD, 0xFE):
            sys.exit("--parts: the opcode 0x%02x (SIMD or atomics) is not decoded" % op)
    return out


def sleb(r):
    n = shift = 0
    while True:
        b = r.byte()
        n |= (b & 0x7F) << shift
        shift += 7
        if b < 0x80:
            if b & 0x40:
                n -= 1 << shift
            return n


TEXTS = "texts: embedded Tcl scripts, help, and messages of 512 bytes or more"


def is_text(b):
    """True for a range of 512 bytes or more that is mostly printable."""
    if len(b) < 512:
        return False
    printable = sum(1 for x in b if 32 <= x < 127 or x in (9, 10, 13))
    return printable >= 0.9 * len(b)


def gz(b):
    return len(gzip.compress(b, 9)) if b else 0


def parts_report(data, funcs, segments, body_at):
    code = sum(size for size, _ in funcs)
    rows = collections.defaultdict(lambda: [0, 0, []])
    others = collections.Counter()
    for (size, name), at in zip(funcs, body_at):
        g = group_of(name)
        part = PART_OF.get(g)
        if part is None:
            part = "other"
            others[g] += size
        row = rows[part]
        row[0] += size
        row[1] += 1
        row[2].append(data[at:at + size])
    # The data: the starts that the code uses, and the parts that use each.
    seg = max((s for s in segments if s[0] is not None), key=lambda s: s[1])
    lo, hi = seg[0], seg[0] + seg[1]
    users = collections.defaultdict(set)
    for (size, name), at in zip(funcs, body_at):
        part = PART_OF.get(group_of(name), "other")
        for a in data_refs(data, at, size, lo, hi):
            users[a].add(part)
    # A slice in the data (an address of the segment and a length, as a
    # table of names or an embedded file has) is a start too. It
    # goes to the parts of the range that holds the word. Two passes, so a
    # table that a table points to gets a part too.
    for _ in range(2):
        starts = sorted(users)
        add = {}
        j = 0
        for w in range(0, seg[1] - 3, 4):
            v = int.from_bytes(seg[2][w:w + 4], "little")
            if not (lo <= v < hi) or v in users:
                continue
            # Only a slice: the address and a length that ends in the
            # segment. Other words in the range are often numbers.
            size = int.from_bytes(seg[2][w + 4:w + 8], "little")
            if not (0 < size <= hi - v):
                continue
            while j + 1 < len(starts) and starts[j + 1] <= lo + w:
                j += 1
            if starts and starts[j] <= lo + w:
                add.setdefault(v, set()).update(users[starts[j]])
        for v, who in add.items():
            users[v] |= who
    starts = sorted(users)
    dparts = collections.defaultdict(lambda: [0, []])
    texts = []
    first = starts[0] if starts else hi
    if first > lo:
        dparts["(before the first address that code uses)"][0] += first - lo
        dparts["(before the first address that code uses)"][1].append(seg[2][:first - lo])
    for i, a in enumerate(starts):
        b = starts[i + 1] if i + 1 < len(starts) else hi
        who = users[a]
        body = seg[2][a - lo:b - lo]
        label = next(iter(who)) if len(who) == 1 else "(used by more than one part)"
        if is_text(body):
            label = TEXTS
            texts.append(body)
        dparts[label][0] += b - a
        dparts[label][1].append(body)
    print("| Part | Functions | Code | Code, gzip -9 | Data (estimate) | Data, gzip -9 |")
    print("|---|---|---|---|---|---|")
    labels = set(rows) | set(dparts)
    for label in sorted(labels, key=lambda l: -(rows[l][0] + dparts[l][0]) if l in rows or l in dparts else 0):
        c = rows.get(label, [0, 0, []])
        d = dparts.get(label, [0, []])
        print("| %s | %d | %s | %s | %s | %s |" % (label, c[1], f"{c[0]:,}", f"{gz(b''.join(c[2])):,}", f"{d[0]:,}", f"{gz(b''.join(d[1])):,}"))
    allcode = b"".join(data[at:at + size] for (size, _), at in zip(funcs, body_at))
    print("| All | %d | %s | %s | %s | %s |" % (len(funcs), f"{code:,}", f"{gz(allcode):,}", f"{seg[1]:,}", f"{gz(seg[2]):,}"))
    print()
    print("The groups of \"other\": " + ", ".join("%s %s" % (g, f"{n:,}") for g, n in others.most_common()))
    print()
    print("| Data | Bytes | gzip -9 |")
    print("|---|---|---|")
    zeros = seg[2].count(0)
    print("| The data segment | %s | %s |" % (f"{seg[1]:,}", f"{gz(seg[2]):,}"))
    print("| Its zero bytes | %s | |" % f"{zeros:,}")
    print()
    print("| The largest texts (first line) | Bytes | gzip -9 |")
    print("|---|---|---|")
    for t in sorted(texts, key=len, reverse=True)[:15]:
        line = t.lstrip(b"\0\n").split(b"\n")[0][:80].decode("utf-8", "replace").replace("|", "\\|")
        print("| %s | %s | %s |" % (line, f"{len(t):,}", f"{gz(t):,}"))
    # Generic functions: a name with a parameter list in parentheses, or
    # a `__anon_N`/`__N` suffix, without that part.
    gen = collections.defaultdict(lambda: [0, 0])
    for size, name in funcs:
        base = re.sub(r"\([^()]*(\([^()]*\)[^()]*)*\)", "(...)", name)
        base = re.sub(r"__(anon_)?\d+$", "", base)
        if base != name:
            gen[base][0] += 1
            gen[base][1] += size
    print()
    print("| Generic function (the parameters as `(...)`) | Copies | Code |")
    print("|---|---|---|")
    for base, (n, size) in sorted(gen.items(), key=lambda kv: -kv[1][1])[:20]:
        if n > 1:
            print("| `%s` | %d | %s |" % (base[:110].replace("|", "\\|"), n, f"{size:,}"))


def main():
    args = sys.argv[1:]
    top = 30
    match = None
    tsv = False
    path = None
    parts = False
    same = None
    while args:
        a = args.pop(0)
        if a == "--top":
            top = int(args.pop(0))
        elif a == "--match":
            match = args.pop(0)
        elif a == "--tsv":
            tsv = True
        elif a == "--parts":
            parts = True
        elif a == "--same":
            same = args.pop(0)
        else:
            path = a
    if path is None:
        sys.exit("usage: wasm-size.py FILE.wasm [--top N] [--match TEXT] [--tsv]")
    data = open(path, "rb").read()
    sections, exports, funcs, segments, body_at = parse(data)
    if same is not None:
        other = open(same, "rb").read()
        _, _, ofuncs, osegs, oat = parse(other)
        # The two builds have the same functions and data segments. A few
        # bodies differ by some bytes (the code of a build with names has
        # 80 to 90 bytes fewer), and the data has the same size.
        if len(funcs) != len(ofuncs) or [s[1] for s in segments] != [s[1] for s in osegs]:
            sys.exit("--same: the functions or the data segments of %s differ from %s" % (path, same))
        diff = [i for i, (a, b) in enumerate(zip(funcs, ofuncs)) if a[0] != b[0]]
        mine = sum(n for n, _ in funcs)
        theirs = sum(n for n, _ in ofuncs)
        changed = sum(sum(x != y for x, y in zip(a[2], b[2])) for a, b in zip(segments, osegs))
        print("%s: %s bytes. Same functions; %d bodies differ in size, code %+d bytes; data the same size, %d bytes differ." % (same, f"{len(other):,}", len(diff), theirs - mine, changed))
        print()
    if parts:
        parts_report(data, funcs, segments, body_at)
        return
    if tsv:
        for size, name in sorted(funcs, reverse=True):
            print("%d\t%s\t%s" % (size, group_of(name), name))
        return
    if match is not None:
        total = 0
        for size, name in sorted(funcs, reverse=True):
            if match in name:
                total += size
                print("%8d  %s" % (size, name[:150]))
        print("%8d  total" % total)
        return
    print("file: %d bytes, gzip -9: %d bytes" % (len(data), len(gzip.compress(data, 9))))
    print("\nsections")
    for label, size in sections:
        print("%10d  %s" % (size, label))
    kinds = collections.Counter(kind for _, kind, _ in exports)
    print("\nexports: %d functions, %d others" % (kinds[0], len(exports) - kinds[0]))
    code = sum(size for size, _ in funcs)
    print("\nfunctions: %d, %d bytes of code" % (len(funcs), code))
    groups = collections.defaultdict(lambda: [0, 0])
    for size, name in funcs:
        g = groups[group_of(name)]
        g[0] += size
        g[1] += 1
    print("\ncode bytes for each group (the first %d)" % top)
    for name, (size, count) in sorted(groups.items(), key=lambda kv: -kv[1][0])[:top]:
        print("%10d  %5.1f %%  %5d functions  %s" % (size, 100.0 * size / code, count, name))
    print("\nthe largest functions (the first %d)" % top)
    for size, name in sorted(funcs, reverse=True)[:top]:
        print("%10d  %s" % (size, name[:150]))
    print("\ndata segments: %d, %d bytes" % (len(segments), sum(n for _, n, _ in segments)))
    for offset, n, body in sorted(segments, key=lambda s: -s[1])[:8]:
        zeros = body.count(0)
        packed = len(gzip.compress(body, 9))
        where = "passive" if offset is None else "at %d" % offset
        print("%10d  %s, %d zero bytes, gzip -9 %d" % (n, where, zeros, packed))


main()
