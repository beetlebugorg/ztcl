# The command reference: ztcl::board::claim. The format is in
# docs/dev/reference-format.md.

command ztcl::board::claim {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::claim GROUP}
    summary {Frees the reserved pins of a group for the script.}
    description {A board such as `cr10v3` reserves the pins of its heaters, fans, stepper drivers, and display. The groups are `fan`, `stepper`, and `lcd` there. A pin with no group, such as a heater, stays reserved.}
    returns {An empty string.}
    page modules/avr/
    example {ztcl::board::claim fan; ztcl::board::pin mode 9 out; ztcl::board::pin read 9} 0
    error {ztcl::board::claim nope} {cr10v3 has no pins of the group "nope" to claim} NONE
}
