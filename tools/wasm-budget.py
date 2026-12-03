#!/usr/bin/env python3
# Checks the size of each wasm library against its row in
# tools/wasm-budget.tsv (ztcl#1306).
#
#   python3 -I tools/wasm-budget.py [--write] DIR
#
# DIR has the libraries of `zig build wasm wasm-host wasm-shell`
# (zig-out/lib). Each row has the raw size, the primary number, and the
# size with gzip -9, both in bytes. A size may differ from its row by at
# most 0.5 % of the row or 10,000 bytes, whichever is less. A larger
# growth fails, and a larger gain fails too, so that the row moves down
# and the gate holds the gain. A PR that changes a size by more than that
# writes the new rows in the same PR: --write puts the sizes of DIR in
# the file.
# SPDX-License-Identifier: BSD-2-Clause
import gzip
import os
import sys

BUDGET = os.path.join(os.path.dirname(os.path.abspath(__file__)), "wasm-budget.tsv")


def sizes(path):
    with open(path, "rb") as f:
        data = f.read()
    return len(data), len(gzip.compress(data, 9, mtime=0))


def allowance(row):
    return min(row * 5 // 1000, 10000)


def main(argv):
    write = "--write" in argv
    args = [a for a in argv if a != "--write"]
    if len(args) != 1:
        print("usage: tools/wasm-budget.py [--write] DIR", file=sys.stderr)
        return 2
    folder = args[0]
    with open(BUDGET, encoding="utf-8") as f:
        lines = f.read().splitlines()
    out = []
    failed = 0
    for line in lines:
        if line.startswith("#") or line.startswith("file\t") or not line.strip():
            out.append(line)
            continue
        name, raw_row, gz_row = line.split("\t")[:3]
        raw, gz = sizes(os.path.join(folder, name))
        if write:
            out.append(f"{name}\t{raw}\t{gz}")
            print(f"{name}: raw {int(raw_row)} -> {raw} ({raw - int(raw_row):+d}), gzip {int(gz_row)} -> {gz} ({gz - int(gz_row):+d})")
            continue
        out.append(line)
        for kind, size, row in (("raw", raw, int(raw_row)), ("gzip", gz, int(gz_row))):
            diff = size - row
            if abs(diff) <= allowance(row):
                print(f"ok   {name} {kind}: {size} bytes, row {row} ({diff:+d})")
                continue
            failed += 1
            what = "grew" if diff > 0 else "shrank"
            print(f"FAIL {name} {kind}: {size} bytes, row {row}: it {what} by {abs(diff)} bytes, "
                  f"more than {allowance(row)}; write the new rows in the same PR "
                  f"(python3 -I tools/wasm-budget.py --write {folder})")
    if write:
        with open(BUDGET, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(out) + "\n")
        return 0
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
