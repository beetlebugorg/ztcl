# The command reference: ztcl::board::adc. The format is in
# docs/dev/reference-format.md.

command ztcl::board::adc {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::adc CHANNEL}
    summary {Reads an analog input of the board.}
    description {The value is 0 to 1023. On the fake board it is 0 until `ztcl::avr::fake adc CHANNEL VALUE` sets it.}
    returns {The value, an integer from 0 to 1023.}
    page modules/avr/
    example {ztcl::avr::fake adc 3 512; ztcl::board::adc 3} 512
    error {ztcl::board::adc 99} {no such ADC channel: 99} NONE
}
