# The command reference: ztcl::avr::boards. The format is in
# docs/dev/reference-format.md.

command ztcl::avr::boards {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr}
    synopsis {ztcl::avr::boards}
    summary {Gives the names of the boards that the compiler knows.}
    description {Each name works with `-board`.}
    returns {A list of names.}
    page modules/avr/
    example {ztcl::avr::boards} {mega2560 cr10v3 uno m1284p}
    error {ztcl::avr::boards x} {wrong # args: should be "ztcl::avr::boards"} {TCL WRONGARGS}
}
