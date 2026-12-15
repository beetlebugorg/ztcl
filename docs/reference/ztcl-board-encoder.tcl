# The command reference: ztcl::board::encoder. The format is in
# docs/dev/reference-format.md.

command ztcl::board::encoder {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN? ?-steps-per-detent 2|4?}
    summary {Makes the command NAME for a knob with a quadrature encoder.}
    description {
        The command works as the command of a Tk widget does. The board reads the pins at each tick of its timer, so no click is lost while the script draws. The pins get their pull-ups. On `cr10v3` the knob of the display is `-a 33 -b 31 -button 35`.

        Each call of the new command takes 1 ms of the clock of the fake board. On the fake board, `ztcl::avr::fake turn NAME CLICKS` turns the knob and `ztcl::avr::fake press NAME` presses its button.
    }
    returns {NAME.}
    page modules/avr/
    example {ztcl::board::encoder k -a 33 -b 31 -button 35} k
    error {ztcl::board::encoder k -a 33} {encoder k needs -a PIN and -b PIN} NONE
    error {ztcl::board::encoder k -a} {usage: ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN? ?-steps-per-detent 2|4?} NONE
    option -a {
        type pin
        value PIN
        summary {The pin of line A of the encoder.}
        description {Required. The count goes up when line A changes ahead of line B.}
        example {ztcl::board::encoder k -a 33 -b 31} k
        error {ztcl::board::encoder k -b 31} {encoder k needs -a PIN and -b PIN} NONE
    }
    option -b {
        type pin
        value PIN
        summary {The pin of line B of the encoder.}
        description {Required.}
        example {ztcl::board::encoder k -a 33 -b 31} k
        error {ztcl::board::encoder k -a 33} {encoder k needs -a PIN and -b PIN} NONE
    }
    option -button {
        type pin
        value PIN
        summary {The pin of the button of the knob.}
        description {With no `-button`, the knob has no button.}
        example {ztcl::board::encoder k -a 33 -b 31 -button 35} k
        noerrors {The pin is not checked at the call.}
    }
    option -steps-per-detent {
        type choice
        value N
        default 4
        values {2 4}
        choice 2 {A knob with half a cycle for a click.}
        choice 4 {A knob with a full cycle for a click.}
        summary {The changes of the lines for each click.}
        description {The default is 4.}
        example {ztcl::board::encoder k -a 33 -b 31 -steps-per-detent 2; ztcl::avr::fake turn k 3; k count} 3
        error {ztcl::board::encoder k -a 33 -b 31 -steps-per-detent 3} {-steps-per-detent of k: 2 or 4} NONE
    }
    subcommand count {
        synopsis {NAME count}
        summary {Gives the clicks since the start or the last `zero`.}
        description {The count goes up for a turn that is clockwise on the knob of `cr10v3`, and down for the other way.}
        returns {The clicks, an integer that can be negative.}
        example {ztcl::board::encoder k -a 33 -b 31; ztcl::avr::fake turn k -2; k count} -2
        error {k count 1} {usage: k count} NONE
    }
    subcommand pressed {
        synopsis {NAME pressed}
        summary {Tells whether the button was pressed.}
        description {The answer is 1 once for each press. The call clears it.}
        returns {1 or 0.}
        example {ztcl::board::encoder k -a 33 -b 31 -button 35; ztcl::avr::fake press k; list [k pressed] [k pressed]} {1 0}
        error {k pressed 1} {usage: k pressed} NONE
    }
    subcommand zero {
        synopsis {NAME zero}
        summary {Makes the count 0.}
        description {The button is not changed.}
        returns {An empty string.}
        example {ztcl::board::encoder k -a 33 -b 31; ztcl::avr::fake turn k 5; k zero; k count} 0
        error {k zero 1} {usage: k zero} NONE
    }
}
