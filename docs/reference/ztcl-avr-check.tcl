# The command reference: ztcl::avr::check. The format is in
# docs/dev/reference-format.md.

command ztcl::avr::check {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr}
    synopsis {ztcl::avr::check SCRIPT ?-board NAME?}
    summary {Checks that a script is in the AVR subset of Tcl.}
    description {ztcl parses SCRIPT with its own parser. A command outside the subset, or a reserved pin of the board, is an error with the line and a hint. The board is `mega2560` when no `-board` is given.}
    returns {An empty string.}
    page modules/avr/
    example {ztcl::avr::check {set x 1}} {}
    error {ztcl::avr::check {lappend l 1}} {line 1: "lappend" is not in the subset of avr: a list grows at run time. Use a fixed array: ztcl::board::array name SIZE, then set name($i) VALUE} {ZTCL AVR CHECK 1}
}
