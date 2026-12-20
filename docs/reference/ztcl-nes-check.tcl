# The command reference: ztcl::nes::check. The format is in
# docs/dev/reference-format.md.

command ztcl::nes::check {
    area ztcl
    since 1.0.0-beta.22
    setup {package require ztcl::nes}
    synopsis {ztcl::nes::check SCRIPT ?-board NAME?}
    summary {Checks that a script is in the 6502 subset and compiles it for the NES.}
    description {The check runs the front end of the subset and the 6502 back end. The default board is `nes`. `-board` takes only the boards of `ztcl::nes::boards`.}
    returns {An empty string.}
    page modules/nes/
    example {ztcl::nes::check {puts [expr {6 * 7}]}} {}
    error {ztcl::nes::check {set x 1.5}} {line 1: the 6502 has no doubles} {ZTCL NES CHECK 1}
}
