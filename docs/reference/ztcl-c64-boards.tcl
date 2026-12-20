# The command reference: ztcl::c64::boards. The format is in
# docs/dev/reference-format.md.

command ztcl::c64::boards {
    area ztcl
    since 1.0.0-beta.21
    setup {package require ztcl::c64}
    synopsis {ztcl::c64::boards}
    summary {Gives the names of the machines that the 6502 compiler knows.}
    description {Each name works with `-board`.}
    returns {A list of names.}
    page modules/c64/
    example {ztcl::c64::boards} {c64 c128 nes nes-cnrom nes-uxrom}
    error {ztcl::c64::boards x} {wrong # args: should be "ztcl::c64::boards"} {TCL WRONGARGS}
}
