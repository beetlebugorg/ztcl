# The command reference: ztcl::nes::build. The format is in
# docs/dev/reference-format.md.

command ztcl::nes::build {
    area ztcl
    since 1.0.0-beta.22
    setup {package require ztcl::nes}
    synopsis {ztcl::nes::build SCRIPT ?-board NAME?}
    summary {Compiles a script of the 6502 subset to a .nes file.}
    description {The code has no interpreter: each proc is 6502 machine code. The file has a header of NES 2.0, the PRG ROM, and the CHR ROM. The default board is `nes`.}
    returns {The bytes of the .nes file.}
    page modules/nes/
    example {string range [ztcl::nes::build {puts hi}] 0 2} {NES}
    error {ztcl::nes::build {puts [expr {40000}]}} {line 1: the int 40000 does not fit in the 16 bits of an int on the 6502} {ZTCL NES CHECK 1}
}
