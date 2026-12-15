# The command reference: ztcl::pi::check. The format is in
# docs/dev/reference-format.md.

command ztcl::pi::check {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::pi}
    synopsis {ztcl::pi::check SCRIPT}
    summary {Checks that a script is in the subset of Tcl for the Raspberry Pi Zero 2 W.}
    description {ztcl parses SCRIPT with its own parser. A command outside the subset, a pin outside GPIO 0 to 27, or a write to a pin of the UART is an error with the line and a hint.}
    returns {An empty string.}
    page modules/pi/
    example {ztcl::pi::check {set x [expr {1 << 40}]}} {}
    error {ztcl::pi::check {ztcl::board::pin write 14 1}} {line 1: pin 14 is the UART TX of puts on pizero2w: a script may not drive it} {ZTCL PI CHECK 1}
}
