# The command reference: ztcl::board::pwm. The format is in
# docs/dev/reference-format.md.

command ztcl::board::pwm {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::pwm PIN DUTY}
    summary {Drives a timer pin with a PWM duty.}
    description {DUTY is 0 to 255. The duty 0 drives the pin low, and 255 drives it high. The pin becomes an output. Only the PWM pins of the board work, and `ztcl::avr::board` lists them.}
    returns {An empty string.}
    page modules/avr/
    example {ztcl::board::claim fan; ztcl::board::pwm 9 255; ztcl::board::pin read 9} 1
    error {ztcl::board::pwm 4 100} {pin 4 has no PWM on cr10v3; the PWM pins are: 10 9 5 2 3 6 7 8 46 45 44} NONE
    error {ztcl::board::pwm 5 256} {the duty of pwm is 0 to 255} NONE
    error {ztcl::board::pwm 5} {usage: ztcl::board::pwm PIN DUTY} NONE
}
