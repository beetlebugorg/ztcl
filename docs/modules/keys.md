# ztcl::keys

`ztcl::keys` turns the bytes of a raw terminal into key, paste, mouse,
focus, and resize events, with the decoder of the shell. It does no I/O
and needs no capability.

```tcl
package require ztcl::keys
set dec [ztcl::keys new]
foreach ev [$dec feed $bytes] { puts $ev }
after 50 [list $dec flush]   ;# a lone Esc becomes Escape
$dec delete
```

| Command | Result |
|---|---|
| `ztcl::keys new` | A decoder command. |
| `$dec feed BYTES` | The events of the bytes. The bytes of an incomplete sequence wait for the next call. |
| `$dec flush` | The events of the waiting bytes: an incomplete escape sequence gives `Escape`, then its other bytes as keys. A script calls it after 50 ms with no bytes. |
| `$dec delete` | Deletes the decoder. |
| `ztcl::keys decode BYTES ?-flush?` | A list of the events and the bytes that wait. |

Each event is a dict:

- `type key`: `keysym` (the keysym of Tk: `a`, `A`, `Return`, `Escape`, `Up`, `F5`, `BackSpace`, `Prior`, `bracketleft`), `char` (the text, the control character with Control, or empty), and `mods` (a list of `Shift`, `Control`, `Alt`, `Meta`).
- `type paste`: `text`, the bytes of a bracketed paste, with no keys inside.
- `type mouse`: `button` (1 to 3, 4 and 5 for the wheel, 0 for a release with no button), `x` and `y` from 0, `action` (`press`, `release`, `move`, `wheel`), and `mods`. Only SGR reports (mode 1006) are read.
- `type focus`: `focus` `in` or `out` (mode 1004).
- `type resize`: `rows` and `cols` (mode 2048).

CSI u and the modifyOtherKeys form give the same events as the legacy
forms. A byte that is not UTF-8 gives `char` U+FFFD.
