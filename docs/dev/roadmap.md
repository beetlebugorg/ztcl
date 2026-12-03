# Roadmap

## The goal: a drop-in replacement for Tcl

ztcl aims to become a complete drop-in replacement for Tcl. It is not one yet. [Compatibility](compatibility.md) has the measured state for each test file of Tcl 8.6.16.

Two rules stay while the work continues:

- The sandbox is the default. An interpreter with no capability reaches no host data.
- Host access is an explicit capability of the embedder: `clock`, `package`, `interp`, channels, `file`, `socket`, `exec`, and the event loop.

Loading C extensions is a separate later project.

## Tcl 9

ztcl follows Tcl 9.1 by default and Tcl 8.6.16 with `--tcl 8.6`. The parts of 9.1 that are not done are in [Tcl 9.1 and Tcl 8.6](../tcl91.md), and the baseline for Tcl 9.1.0 is in [Tcl 8.6 and Tcl 9](tcl9.md).

1. Decide on each proposed choice in that page.
2. Add the commands of Tcl 9 that the choices accept.

## Other known gaps

- The resolver of `socket` (ztcl#1279): `getaddrinfo` on a helper thread on macOS; for the client of Linux (`dns.zig`) the `search` list, `ndots`, TCP for a truncated answer, mDNS, `nsswitch.conf` and `gai.conf`; a fuzz target for each config parser; and a lookup that does not block the event loop.
- The `http` package, the table encodings (`koi8-r`, `shiftjis`, and others), and step traces.

- The test files in [Compatibility](compatibility.md): TclOO, step traces, `coroutine`, `tailcall`, and the longest-match rules of regular expressions.
- A decision on the commands that the sandbox omits.
- A `compact` that keeps the compiled forms of procs.
- An in-place write to an existing key of a dict at the global level.
- Cheaper proc frames.
- A cached list form for a string value. `llength` and `lindex` parse a string value again at each call.
