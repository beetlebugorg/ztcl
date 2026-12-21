# The command reference: ztcl::board::array. The format is in
# docs/dev/reference-format.md.

command ztcl::board::array {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::array NAME SIZE ?int|double|byte?}
    summary {Makes a fixed array of the given size, with each element 0.}
    description {The type is `int` by default. The 6502 boards (C64, C128, NES) have no `double` and add `byte`: 1 byte for each element, from 0 to 255, and a write keeps the low byte of the value. The command keeps its full name, since `array` is a command of Tcl. On the fake board the array is a global Tcl array with the keys 0 to SIZE - 1.}
    returns {An empty string.}
    page modules/avr/
    example {ztcl::board::array a 3 double; set a(1)} 0.0
    error {ztcl::board::array a 3 float} {the type of an array is int or double} NONE
}
