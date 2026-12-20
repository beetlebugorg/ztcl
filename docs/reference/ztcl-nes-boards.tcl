# The command reference: ztcl::nes::boards. The format is in
# docs/dev/reference-format.md.

command ztcl::nes::boards {
    area ztcl
    since 1.0.0-beta.22
    setup {package require ztcl::nes}
    synopsis {ztcl::nes::boards}
    summary {Gives the names of the NES cartridges that the 6502 compiler knows.}
    description {Each name works with `-board`.}
    returns {A list of names.}
    page modules/nes/
    example {ztcl::nes::boards} {nes nes-cnrom nes-uxrom}
    error {ztcl::nes::boards x} {wrong # args: should be "ztcl::nes::boards"} {TCL WRONGARGS}
}
