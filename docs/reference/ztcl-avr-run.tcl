# The command reference: ztcl::avr::run. The format is in
# docs/dev/reference-format.md.

command ztcl::avr::run {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr}
    synopsis {ztcl::avr::run SCRIPT ?-board NAME? ?-in TEXT? ?-max-cycles N?}
    summary {Compiles a script of the AVR subset and runs the code in a simulator of the chip.}
    description {The simulator runs the machine code with the UART, Timer0, the ADC, the EEPROM, and the pins. `-in` is the text that the serial port receives. `-max-cycles` stops a run that does not end.}
    returns {A dict: `out`, the text of the serial port; `status`, one of `done`, `error`, `limit`, or `fault`; and `cycles`. On a board with a display, such as `cr10v3`, the dict has `lcd` too: the 4 lines of the display.}
    page modules/avr/
    example {dict get [ztcl::avr::run {puts [expr {-7 / 2}]}] out} "-4\n"
    error {ztcl::avr::run {puts hi} -board nope} {no board "nope": see ztcl::avr::boards} {ZTCL AVR BOARD}
}
