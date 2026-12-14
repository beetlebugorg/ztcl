# The command reference: ztcl::avr::board. The format is in
# docs/dev/reference-format.md.

command ztcl::avr::board {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr}
    synopsis {ztcl::avr::board NAME}
    summary {Gives the facts of a board.}
    description {The reserved pins are pins that a script cannot use, such as the heaters of a 3D printer.}
    returns {A dict with `axes`, `name`, `mcu`, `pins`, `analog`, `eeprom`, `reserved`, and `groups`: the pins that `ztcl::board::claim` can free, with their group. `axes` gives each axis of `ztcl::board::stepper -axis` with its step, dir, and enable pins, and 1 when its dir is inverted.}
    page modules/avr/
    example {dict get [ztcl::avr::board uno] mcu} atmega328p
    error {ztcl::avr::board nope} {no board "nope": see ztcl::avr::boards} {ZTCL AVR BOARD}
}
