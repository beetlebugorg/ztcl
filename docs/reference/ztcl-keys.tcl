# The command reference: ztcl::keys. The format is in
# docs/dev/reference-format.md.

command ztcl::keys {
    area ztcl
    since 1.0.0-beta.28
    setup {package require ztcl::keys}
    synopsis {ztcl::keys new}
    summary {Decodes the bytes of a terminal to events: keys, pastes, and the mouse.}
    description {
        Decodes the bytes that a terminal sends to a program in raw mode. A decoder gives an event for each key with its modifiers, each bracketed paste, each mouse report, and each change of the focus or of the size. The shell of the `ztcl` program uses the same decoder.

        Load the module with `package require ztcl::keys`. It needs no capability, reads no channel, and sets no timer.
    }
    returns {The result of the subcommand.}
    page modules/keys/
    names {ztcl::keys::new}
    see {ztcl::pty ztcl::vt}
    example {
        set d [ztcl::keys new]
        set events [$d feed "a\x1b\[A"]
        $d delete
        set events
    } {{type key keysym a char a mods {}} {type key keysym Up char {} mods {}}}
    error {ztcl::keys bogus} {unknown or ambiguous subcommand "bogus": must be new} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand new {
        synopsis {ztcl::keys new}
        summary {Makes a decoder and gives its command.}
        description {
            The result is the name of a new command DECODER:

            - `DECODER feed BYTES` adds BYTES, a byte string, and gives the list of the events that are complete. The start of a sequence stays in the decoder until the rest comes.
            - `DECODER flush` gives the events of an escape sequence with no end. A lone escape byte is the key `Escape`. Call it when no byte comes for about 50 ms after a `feed`. A paste and a UTF-8 character with no end stay in the decoder.
            - `DECODER delete` frees the decoder. `rename DECODER {}` does the same.

            An event is a dict, and its key `type` gives its kind:

            - `key` has `keysym` (the keysym of Tk, such as `a`, `Return`, or `F5`), `char` (the text to insert, or empty), and `mods` (a list of `Shift`, `Control`, `Alt`, and `Meta`).
            - `paste` has `text`, the text of a bracketed paste of any size.
            - `mouse` has `action` (`press`, `release`, `move`, or `wheel`), `button`, `x`, `y`, and `mods`. The top left cell is 1, 1.
            - `focus` has `state`, `in` or `out`.
            - `resize` has `cols` and `rows`.

            CSI u and the `modifyOtherKeys` form of xterm give the same event as the older form of a key. A byte that is not valid UTF-8 gives U+FFFD. A sequence that is broken or unknown gives no event.
        }
        returns {The name of the decoder command.}
        cost {`feed` pays one compute unit for each 1,024 bytes and one for about 4 events.}
        example {
            set d [ztcl::keys new]
            list [$d feed \x1b] [$d flush]
        } {{} {{type key keysym Escape char {} mods {}}}}
        example {
            set d [ztcl::keys new]
            list [$d feed "\x1b\[1;"] [$d feed "5C"]
        } {{} {{type key keysym Right char {} mods Control}}}
        example {[ztcl::keys new] feed "\x1b\[200~two words\x1b\[201~"} {{type paste text {two words}}}
        example {[ztcl::keys new] feed "\x1b\[<0;200;50M"} {{type mouse action press button 1 x 200 y 50 mods {}}}
        error {ztcl::keys new x} {wrong # args: should be "ztcl::keys new"} {TCL WRONGARGS}
        error {[ztcl::keys new] feed} {wrong # args: should be "DECODER feed bytes"} {TCL WRONGARGS}
        error {[ztcl::keys new] feed \u4e2d} {the bytes have a character above U+00FF: read the terminal with -translation binary} {ZT KEYS BYTES}
        error {[ztcl::keys new] bogus} {unknown subcommand "bogus": must be delete, feed, or flush} {TCL LOOKUP SUBCOMMAND bogus}
    }
}
