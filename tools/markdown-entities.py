#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Write src/markdown/entities.zig from the entity list of the HTML
standard (https://html.spec.whatwg.org/entities.json).

Usage: python3 -I tools/markdown-entities.py ENTITIES.JSON > src/markdown/entities.zig

CommonMark reads only the names that end with a semicolon, so the table
has only those, without the `&` and the `;`, sorted by their bytes for
a binary search. docs/references/markdown.md credits the list.
"""
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
rows = sorted((k[1:-1], v["characters"]) for k, v in data.items() if k.endswith(";"))
out = sys.stdout
out.write("//! The named character references of HTML for the Markdown reader,\n")
out.write("//! made by tools/markdown-entities.py from the entity list of the HTML\n")
out.write("//! standard (docs/references/markdown.md). Each row is a name without\n")
out.write("//! `&` and `;`, and its UTF-8 bytes. The rows are sorted by the bytes\n")
out.write("//! of the name, so `lookup` is a binary search.\n")
out.write("//!\n")
out.write("//! The names and their code points come from the HTML Standard,\n")
out.write("//! (c) WHATWG (Apple, Google, Mozilla, Microsoft), under CC BY 4.0\n")
out.write("//! (https://creativecommons.org/licenses/by/4.0/). The change: only\n")
out.write("//! the names with a `;`, in sorted order.\n")
out.write("//!\n//! SPDX-License-Identifier: BSD-2-Clause\n\n")
out.write("const std = @import(\"std\");\n\n")
out.write("pub const Entity = struct { name: []const u8, text: []const u8 };\n\n")
out.write("pub const table = [_]Entity{\n")
def zstr(s):
    b = s.encode("utf-8")
    return '"' + "".join(chr(c) if 32 <= c < 127 and c not in (34, 92) else "\\x%02x" % c for c in b) + '"'
for name, chars in rows:
    out.write(f"    .{{ .name = {zstr(name)}, .text = {zstr(chars)} }},\n")
out.write("};\n\n")
out.write("""/// The UTF-8 bytes of the entity `name`, or null.
pub fn lookup(name: []const u8) ?[]const u8 {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, table[mid].name, name)) {
            .eq => return table[mid].text,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

/// The length of the longest name, for the scan of `&name;`.
pub const max_name = blk: {
    @setEvalBranchQuota(100_000);
    var m: usize = 0;
    for (table) |e| m = @max(m, e.name.len);
    break :blk m;
};

test "entities: a name gives its bytes" {
    try std.testing.expectEqualStrings("&", lookup("amp").?);
    try std.testing.expectEqualStrings("\\xc3\\x86", lookup("AElig").?);
    try std.testing.expect(lookup("nope") == null);
}
""")
