#!/usr/bin/env python3
"""Checks the DLLs that Windows programs of ztcl load at their start.

    python3 -I tools/pe-imports.py [--list] FILE...

Reads the import table and the table of delay-loaded DLLs of each PE
file (an .exe or a .dll), and fails when a DLL of the import table is not
in ci/windows-imports.txt. A DLL of the import table loads before the
program runs: when a Windows has no such DLL, the program does not
start, and the loader looks for it in the folder of the program, the
current folder, and PATH. So each DLL there must be one that each
supported Windows has. A DLL of an optional feature of Windows, such as
the Windows Hypervisor Platform, loads at its first use from the folder
of the system (`LoadLibraryExW` with LOAD_LIBRARY_SEARCH_SYSTEM32).

With --list, prints the DLLs of each file and checks nothing.

The format is the PE/COFF specification of Microsoft: the optional
header, its data directories 1 (import) and 13 (delay import), and the
section table.
"""
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ALLOW = os.path.join(HERE, '..', 'ci', 'windows-imports.txt')


def imports(path):
    d = open(path, 'rb').read()
    if d[:2] != b'MZ':
        raise ValueError(f'{path}: not a PE file')
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    if d[pe:pe + 4] != b'PE\0\0':
        raise ValueError(f'{path}: not a PE file')
    nsec = struct.unpack_from('<H', d, pe + 6)[0]
    opt_size = struct.unpack_from('<H', d, pe + 20)[0]
    opt = pe + 24
    magic = struct.unpack_from('<H', d, opt)[0]
    dirs = opt + (112 if magic == 0x20b else 96)
    secs = []
    for i in range(nsec):
        s = opt + opt_size + i * 40
        vsize, va, rsize, raw = struct.unpack_from('<IIII', d, s + 8)
        secs.append((va, max(vsize, rsize), raw))

    def off(rva):
        for va, size, raw in secs:
            if va <= rva < va + size:
                return raw + rva - va
        raise ValueError(f'{path}: RVA {rva:#x} in no section')

    def name(rva):
        o = off(rva)
        return d[o:d.index(b'\0', o)].decode('ascii')

    def table(index, entry, name_at):
        rva = struct.unpack_from('<I', d, dirs + index * 8)[0]
        out = []
        if rva == 0:
            return out
        o = off(rva)
        while True:
            n = struct.unpack_from('<I', d, o + name_at)[0]
            if n == 0:
                return out
            out.append(name(n))
            o += entry

    return table(1, 20, 12), table(13, 32, 4)


def main(argv):
    listing = argv[:1] == ['--list']
    files = argv[1:] if listing else argv
    if not files:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    allow = set()
    for line in open(ALLOW, encoding='utf-8'):
        line = line.split('#', 1)[0].strip()
        if line:
            allow.add(line.lower())
    bad = 0
    for f in files:
        load, delay = imports(f)
        if listing:
            print(f'{f}: {" ".join(sorted(load, key=str.lower))}')
            if delay:
                print(f'{f}: delay-loaded: {" ".join(sorted(delay, key=str.lower))}')
            continue
        for dll in sorted(load, key=str.lower):
            if dll.lower() not in allow:
                print(f'{f}: {dll} loads at the start and is not in ci/windows-imports.txt')
                bad += 1
        if not bad:
            print(f'{f}: {len(load)} DLLs at the start, each in the list')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
