# The command reference: ztcl::pi::run. The format is in
# docs/dev/reference-format.md.

command ztcl::pi::run {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::pi}
    synopsis {ztcl::pi::run SCRIPT ?-in TEXT? ?-max-cycles N?}
    summary {Compiles a script of the subset for the Raspberry Pi Zero 2 W and runs the code in a simulator of the board.}
    description {The simulator runs the AArch64 code of core 0 with the GPIO, the PL011 UART, and the system timer. `-in` is the text that the UART receives. `-max-cycles` stops a run that does not end, in instructions.}
    returns {A dict: `out`, the text of the UART; `status`, one of `done`, `error`, `limit`, or `fault`; and `cycles`, the count of instructions.}
    page modules/pi/
    example {dict get [ztcl::pi::run {puts [expr {-7 / 2}]}] out} "-4\n"
    error {ztcl::pi::run} {wrong # args: should be "ztcl::pi::run script ?-in text? ?-max-cycles n?"} {TCL WRONGARGS}
}
