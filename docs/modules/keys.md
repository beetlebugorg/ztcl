# Module `ztcl::keys`

`ztcl::keys` decodes the bytes that a terminal sends to a program: keys with their modifiers, pastes, mouse reports, changes of the focus, and changes of the size. A script that reads a terminal in raw mode ([`ztcl::pty tty raw`](pty.md)) gives the bytes to a decoder and gets events, so it needs no code for escape sequences. The shell of the `ztcl` program uses the same decoder.

The module needs no capability. A decoder reads no channel and sets no timer.

<!-- run: native -->
```tcl
package require ztcl::keys
set d [ztcl::keys new]
foreach event [$d feed "a\x01\x1b\[A"] {puts $event}
$d delete
```

```text
type key keysym a char a mods {}
type key keysym a char {} mods Control
type key keysym Up char {} mods {}
```

## Commands

[//]: # (commands ztcl::keys)
[//]: # (end commands)

`ztcl::keys new` gives the name of a new command, the decoder:

| Command | Description |
|---|---|
| `DECODER feed BYTES` | Adds BYTES and gives the list of the events that are complete. The start of a sequence stays in the decoder until the rest comes, so a sequence can be in two or more calls. |
| `DECODER flush` | Gives the events of an escape sequence with no end: the key Escape for a lone escape byte. |
| `DECODER delete` | Frees the decoder. `rename DECODER {}` does the same. |

BYTES is a byte string, so read the terminal with `-translation binary`. A character above U+00FF is an error with the code `ZT KEYS BYTES`.

## The Escape key

The Escape key sends the byte `\x1b`, and each escape sequence starts with the same byte. After `feed "\x1b"` the decoder waits. When no more bytes come for about 50 ms, call `flush`, which gives the key Escape:

```tcl
chan configure stdin -blocking 0 -translation binary
set d [ztcl::keys new]
set timer {}
proc readable {} {
    after cancel $::timer
    foreach event [$::d feed [read stdin]] {handle $event}
    set ::timer [after 50 {foreach event [$::d flush] {handle $event}}]
}
chan event stdin readable readable
```

`flush` gives `Alt` with `[` for `ESC [` and `Alt` with `O` for `ESC O`. It drops a longer sequence that has no end. A paste and a UTF-8 character with no end stay in the decoder.

## Events

Each event is a dict. The key `type` gives its kind:

| Type | Keys |
|---|---|
| `key` | `keysym`, `char`, `mods` |
| `paste` | `text` |
| `mouse` | `action`, `button`, `x`, `y`, `mods` |
| `focus` | `state`: `in` or `out` |
| `resize` | `cols`, `rows` |

`mods` is a list of `Shift`, `Control`, `Alt`, and `Meta`, in this order.

### Keys

- `keysym` is the keysym of Tk: `a`, `A`, `space`, `percent`, `eacute`, `Return`, `Tab`, `BackSpace`, `Escape`, `Up`, `Down`, `Left`, `Right`, `Home`, `End`, `Insert`, `Delete`, `Prior` (Page Up), `Next` (Page Down), and `F1` to `F20`. A character above U+00FF is its own keysym.
- `char` is the text to insert. It is empty for a key with no text, and for a key with `Control`, `Alt`, or `Meta`.
- A capital letter of ASCII has `Shift` in `mods`. Another character that needs Shift, such as `!`, does not, because a terminal does not send it.
- Some keys send the same byte: Ctrl-I is `Tab`, Ctrl-M and Ctrl-J are `Return`, Ctrl-H is `BackSpace`, and Ctrl-@ is Ctrl-space. A terminal with CSI u or with `modifyOtherKeys` sends a sequence for each of these keys, and the decoder then gives them apart, except for Ctrl-@.
- CSI u (also from the Kitty keyboard protocol) and `modifyOtherKeys` give the same event as the older form of a key. The release of a key gives no event.
- A byte that is not valid UTF-8 gives U+FFFD, one for each byte.

### Pastes

With bracketed paste on, a paste is one event, whatever its size, and an escape sequence in it stays text. The text has the bytes as the terminal sends them: most terminals send a carriage return for each line end. A byte that is not valid UTF-8 is U+FFFD.

### The mouse

`action` is `press`, `release`, `move`, or `wheel`. `button` is 1 for the left, 2 for the middle, and 3 for the right button. It is 4 for the wheel up, 5 down, 6 left, and 7 right, and 8 to 11 for the other buttons. It is 0 for a move with no button, and for a release in a form that has no button. `x` is the column and `y` the row of the cell, and the top left cell is 1, 1. The decoder reads the SGR form (mode 1006), the form of urxvt (mode 1015), and the first form of xterm, which ends at column 223.

### Modes

A terminal sends most of these events only after the program turns on a mode. The program writes these sequences to the terminal:

| Events | On | Off |
|---|---|---|
| `paste` | `ESC [ ? 2004 h` | `ESC [ ? 2004 l` |
| `mouse`: press, release, and wheel | `ESC [ ? 1000 h` and `ESC [ ? 1006 h` | `ESC [ ? 1000 l` and `ESC [ ? 1006 l` |
| `focus` | `ESC [ ? 1004 h` | `ESC [ ? 1004 l` |
| `resize` | `ESC [ ? 2048 h` | `ESC [ ? 2048 l` |

## Unknown sequences

A sequence that the decoder does not know, such as a reply of the terminal, gives no event. A byte that cannot be in a sequence ends it: the decoder drops the start and reads that byte as the start of the next event.

## Limits

`feed` costs one compute unit for each 1,024 bytes and one for about 4 events. The bytes that wait in a decoder count toward the memory limit of the interpreter.
