# The command reference: ztcl::board::pin. The format is in
# docs/dev/reference-format.md.

command ztcl::board::pin {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::pin SUBCOMMAND PIN ?ARG?}
    summary {Sets the mode of a pin of the board, drives it, and reads it.}
    description {The pins have the numbers of Arduino. A pin that the board reserves cannot be set, written, or toggled: free it first with `ztcl::board::claim`. A read of a reserved pin works.}
    page modules/avr/
    example {ztcl::board::pin mode 13 out; ztcl::board::pin write 13 1; ztcl::board::pin read 13} 1
    error {ztcl::board::pin nope 13} {usage: ztcl::board::pin mode|write|read|toggle PIN ...} NONE
    subcommand mode {
        synopsis {ztcl::board::pin mode PIN in|out|pullup}
        summary {Sets the mode of a pin.}
        description {A pin that is not out reads as 0 with `in`, and as 1 with `pullup`, unless the outside drives it.}
        returns {An empty string.}
        example {ztcl::board::pin mode 13 pullup; ztcl::board::pin read 13} 1
        error {ztcl::board::pin mode 13 up} {usage: ztcl::board::pin mode PIN in|out|pullup} NONE
        error {ztcl::board::pin mode 99 out} {no such pin: 99} NONE
    }
    subcommand write {
        synopsis {ztcl::board::pin write PIN 0|1}
        summary {Drives a pin to low or high.}
        description {Any value but 0 is high.}
        returns {An empty string.}
        example {ztcl::board::pin mode 13 out; ztcl::board::pin write 13 1; ztcl::board::pin read 13} 1
        error {ztcl::board::pin write 13} {usage: ztcl::board::pin write PIN 0|1} NONE
        error {ztcl::board::pin write 8 1} {the pin is reserved on this board: pin 8 is the heater of the bed} NONE
    }
    subcommand read {
        synopsis {ztcl::board::pin read PIN}
        summary {Reads the level of a pin.}
        description {An out pin gives the level that the script wrote. Other pins give the level that the outside drives, or the level of the pull-up.}
        returns {0 or 1.}
        example {ztcl::board::pin read 13} 0
        error {ztcl::board::pin read 99} {no such pin: 99} NONE
    }
    subcommand toggle {
        synopsis {ztcl::board::pin toggle PIN}
        summary {Flips the level of a pin.}
        description {The pin keeps its mode.}
        returns {An empty string.}
        example {ztcl::board::pin mode 13 out; ztcl::board::pin toggle 13; ztcl::board::pin read 13} 1
        error {ztcl::board::pin toggle 99} {no such pin: 99} NONE
    }
}
