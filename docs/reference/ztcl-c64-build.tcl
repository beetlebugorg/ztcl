# The command reference: ztcl::c64::build. The format is in
# docs/dev/reference-format.md.

command ztcl::c64::build {
    area ztcl
    since 1.0.0-beta.21
    setup {package require ztcl::c64}
    synopsis {ztcl::c64::build SCRIPT ?-board NAME?}
    summary {Compiles a script of the 6502 subset to a .prg file for a C64 or a C128.}
    description {The code has no interpreter: each proc is 6502 machine code. The file starts with the load address and a BASIC line `10 SYS N`, so the machine loads it with LOAD and starts it with RUN.}
    returns {The bytes of the .prg file.}
    page modules/c64/
    example {binary encode hex [string range [ztcl::c64::build {puts hi}] 0 1]} {0108}
    error {ztcl::c64::build {puts [expr {40000}]}} {line 1: the int 40000 does not fit in the 16 bits of an int on the 6502} {ZTCL C64 CHECK 1}
}
