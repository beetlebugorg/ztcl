# The command reference: ztcl::c64::check. The format is in
# docs/dev/reference-format.md.

command ztcl::c64::check {
    area ztcl
    since 1.0.0-beta.21
    setup {package require ztcl::c64}
    synopsis {ztcl::c64::check SCRIPT ?-board NAME?}
    summary {Checks that a script is in the 6502 subset and compiles it for a C64 or a C128.}
    description {The check runs the front end of the subset and the 6502 back end, so a constant that does not fit in the 16 bits of an int is an error too. The default board is `c64`.}
    returns {An empty string.}
    page modules/c64/
    example {ztcl::c64::check {puts [expr {6 * 7}]}} {}
    error {ztcl::c64::check {set x 1.5}} {line 1: the 6502 has no doubles} {ZTCL C64 CHECK 1}
}
