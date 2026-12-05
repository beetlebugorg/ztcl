#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Reads the changelog entries of changes/ (one file for each pull request,
# changes/README.md), in the order of their issue numbers.
#
#   python3 -I tools/changelog.py            prints the entries
#   python3 -I tools/changelog.py --release  moves them into the section
#                                           "## Unreleased" of CHANGELOG.md
#                                           and deletes their files
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def entries(root=ROOT):
    """The text of each entry file, in the order of the number at the start
    of its name, then of its name."""
    files = [p for p in (root / "changes").glob("*.md") if p.name != "README.md"]

    def key(p):
        m = re.match(r"(\d+)", p.name)
        return (int(m.group(1)) if m else 1 << 30, p.name)

    out = []
    for p in sorted(files, key=key):
        text = p.read_text(encoding="utf-8").strip()
        if text:
            out.append((p, text))
    return out


def with_entries(changelog, texts):
    """CHANGELOG.md with the entries at the end of the list of its section
    "## Unreleased"."""
    head = "## Unreleased\n"
    i = changelog.find(head)
    if i < 0:
        raise SystemExit("CHANGELOG.md has no section \"## Unreleased\"")
    j = changelog.find("\n## ", i + len(head))
    end = len(changelog) if j < 0 else j + 1
    body = changelog[i + len(head):end].rstrip("\n")
    add = "\n".join(texts)
    body = (body + "\n" + add if body.strip() else "\n" + add) + "\n\n"
    return changelog[:i] + head + body + changelog[end:]


def main(argv):
    found = entries()
    if argv[1:] == ["--release"]:
        path = ROOT / "CHANGELOG.md"
        path.write_text(with_entries(path.read_text(encoding="utf-8"), [t for _, t in found]), encoding="utf-8")
        for p, _ in found:
            p.unlink()
        print(f"changelog: {len(found)} entries moved into CHANGELOG.md")
    elif argv[1:]:
        raise SystemExit("usage: tools/changelog.py [--release]")
    else:
        for _, t in found:
            print(t)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
