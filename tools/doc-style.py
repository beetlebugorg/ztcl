#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Checks the form of command text on the pages of the docs site.

The rules are in the section "Commands in the docs" of
docs/dev/reference.md in ztcl and of WRITING.md in ztk. ztcl and ztk
have the same copy of this file. The check reads each Markdown page of
docs/ and the pages of the site at the top of the repository (TOP). It
skips docs/dev/, docs/references/, and the task lists.

The check splits a page into fenced blocks and text. In the text it
also skips each code span, each link target, and each HTML tag. It
prints one line for each fault, FILE:LINE: TEXT, and exits with 1 when
it finds a fault.

Use: python3 -I tools/doc-style.py [ROOT]
"""

import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
SKIP_DIRS = {"dev", "references", "tasks"}
# The Markdown files at the top of the repository that are pages of the
# site. The change log is history, so its old text keeps its old form.
TOP = ("README.md", "SECURITY.md", "CONTRIBUTING.md")
# A command name with a namespace of the two projects.
NS = r"(?:ztcl|ztk|web|tkdnd)::[A-Za-z_][\w:]*[A-Za-z0-9_]"
FENCE = re.compile(r"^(```+)([^\n]*)\n(.*?)^\1[ \t]*$", re.M | re.S)
# The words that the last column of a table of options or commands must
# not use: the column is "Description".
LAST_COLUMN = {"What it does", "Meaning", "Use", "Summary"}
FIRST_COLUMN = {"Option", "Argument", "Name", "Command", "Subcommand", "Flag", "Flags", "Options"}


def pages():
    files = list((ROOT / "docs").rglob("*.md")) + [ROOT / n for n in TOP if (ROOT / n).is_file()]
    for f in sorted(files):
        rel = f.relative_to(ROOT)
        if SKIP_DIRS & set(rel.parts[:-1]):
            continue
        yield f, rel


def check_block(lang, body, line, say):
    lines = body.split("\n")
    if lang in ("bash", "shell", "shell-session", "sh-session", "zsh"):
        say(line, f"a fenced block `{lang}`: use `sh` for commands, or `console` for commands with output")
    if lang == "sh":
        for i, l in enumerate(lines):
            if l.startswith("$ "):
                say(line + 1 + i, "a `$ ` prompt in a `sh` block: drop the prompt, or use a `console` block for commands with output")
                break
    if lang == "console":
        first = next((l for l in lines if l.strip()), "")
        if not first.startswith("$ "):
            say(line + 1, "a `console` block must start with a command after `$ `")
    if lang == "tcl":
        for i, l in enumerate(lines):
            if re.search(r"#\s*(=>|->|→)", l):
                say(line + 1 + i, "a result after `=>`, `->`, or `→`: write the result as a comment `;# RESULT`")
            if l.startswith("% "):
                say(line + 1 + i, "a `% ` prompt in a `tcl` block: write the result as a comment `;# RESULT`")


def strip_inline(text):
    """The text of a line with no code spans, link targets, or HTML tags."""
    return re.sub(r"`[^`]*`|\]\([^)]*\)|<[^>]+>|https?://\S+", " ", text)


def check_text(text, line, say):
    lines = text.split("\n")
    in_comment = False
    table_header = None
    for i, l in enumerate(lines):
        n = line + i
        if "<!--" in l and "-->" not in l:
            in_comment = True
        if in_comment:
            in_comment = "-->" not in l
            continue
        h = re.match(r"#{1,6} (.*)$", l)
        if h and re.match(NS + r"(\s|$)", h.group(1)):
            say(n, "a command name in a heading: put it in code")
        if re.search(r"\[" + NS + r"\]\(", l):
            say(n, "a link to a command with the name as plain text: put the name in code")
        m = re.search(r"(?<![\w/\[:.-])" + NS + r"(?![\w`])", strip_inline(l))
        if m:
            say(n, f"the command name {m.group(0)} as plain text: put it in code")
        # The bold label of a list item, such as "- **`exec`**: TEXT", is
        # the one place for bold code.
        if re.search(r"\*\*`[^`]+`\*\*|(?<![*\w])\*`[^`]+`\*(?!\*)", re.sub(r"^[-*] \*\*[^*]+\*\*:", "", re.sub(r"`[^`]*`", "`C`", l))):
            say(n, "a code span in bold or italic: use plain code")
        a = re.match(r">\s*\[!(\w+)\]", l)
        if a and a.group(1) not in ("NOTE", "WARNING"):
            say(n, f"the alert [!{a.group(1)}]: use [!NOTE] or [!WARNING]")
        if re.match(r"(>\s*)?\*\*(Note|Warning|Tip|Important|Caution)\b", l) or re.match(r"(Note|Warning):\s", l):
            say(n, "a note in bold or with a label: use an alert `> [!NOTE]` or `> [!WARNING]`")
        for code in re.findall(r"`([^`\n]+)`", l):
            if re.match(r"\S+ ", code) and re.search(r"(?<![\w<])<[a-z][\w-]*>", code) and "=" not in code:
                say(n, f"a placeholder in angle brackets in `{code}`: write it in capitals")
            if re.search(r"\[-[\w-]+[^\]]*\]", code):
                say(n, f"an optional part in square brackets in `{code}`: use ?-option value?")
        # The header row of a table, and the row of dashes after it.
        if l.startswith("|") and i + 1 < len(lines) and re.match(r"\|[-:| ]+\|\s*$", lines[i + 1]):
            cells = [c.strip() for c in l.strip().strip("|").split("|")]
            table_header = cells
            if cells[0] in ("Flag", "Flags", "Options"):
                say(n, f"the first column {cells[0]!r} of a table: use 'Option'")
            if cells[0] in FIRST_COLUMN and len(cells) > 1 and cells[-1] in LAST_COLUMN:
                say(n, f"the last column {cells[-1]!r} of a table of {cells[0].lower()}s: use 'Description'")
    return table_header


def main():
    faults = 0
    for f, rel in pages():
        text = f.read_text(encoding="utf-8")

        def say(n, msg):
            nonlocal faults
            faults += 1
            print(f"{rel}:{n}: {msg}")

        pos = 0
        for m in FENCE.finditer(text):
            start = text.count("\n", 0, m.start()) + 1
            check_text(text[pos:m.start()], text.count("\n", 0, pos) + 1, say)
            check_block(m.group(2).strip().split(" ")[0], m.group(3), start, say)
            pos = m.end()
        check_text(text[pos:], text.count("\n", 0, pos) + 1, say)
    if faults:
        print(f"{faults} faults of form: see \"Commands in the docs\" in docs/dev/reference.md (ztcl) or WRITING.md (ztk)")
        sys.exit(1)
    print("ok: the command text of each page has the forms of the docs")


if __name__ == "__main__":
    main()
