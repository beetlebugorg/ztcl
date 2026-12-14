# The command reference: ztcl::avr::build. The format is in
# docs/dev/reference-format.md.

command ztcl::avr::build {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr}
    synopsis {ztcl::avr::build SCRIPT ?-board NAME?}
    summary {Compiles a script of the AVR subset to native code for a board.}
    description {The code has no interpreter: each proc is AVR machine code. Write the result to a file and flash it with avrdude.}
    returns {The text of an Intel HEX file.}
    page modules/avr/
    example {string range [ztcl::avr::build {puts hi} -board uno] 0 8} {:10000000}
    error {ztcl::avr::build {lappend l 1}} {line 1: "lappend" is not in the subset of avr: a list grows at run time. Use a fixed array: ztcl::board::array name SIZE, then set name($i) VALUE} {ZTCL AVR CHECK 1}
}
