# The command reference: web::midi::note. The format is in
# docs/dev/reference-format.md.

command web::midi::note {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::note ID KEY ?-velocity N? ?-channel N? ?-off BOOL?}
    summary {Sends a note on or a note off to a MIDI output.}
    description {
        Sends a note on, or with `-off 1` a note off, of the key KEY on the channel. The velocity is 100 and the channel is 1 by default. KEY and the velocity are numbers from 0 to 127, and the channel is a number from 1 to 16. A value out of the range gives an error that names it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/midi/
    argument ID {
        type {string}
        summary {The id of a port, as `inputs` and `outputs` give it.}
    }
    argument KEY {
        type {integer}
        summary {The number of the key, from 0 to 127, where 60 is middle C.}
    }
    option -velocity {
        type {integer}
        value N
        summary {The velocity, from 0 to 127.}
        description {
            The velocity, from 0 to 127.
        }
        example {web::midi::note out1 60 -velocity 90} {}
        error {web::midi::note out1 60 -channel 17} {web::midi::note: expected a channel from 1 to 16 but got "17"} NONE
    }
    option -channel {
        type {integer}
        value N
        summary {The channel, from 1 to 16.}
        description {
            The channel, from 1 to 16.
        }
        example {web::midi::note out1 60 -velocity 90} {}
        error {web::midi::note out1 60 -channel 17} {web::midi::note: expected a channel from 1 to 16 but got "17"} NONE
    }
    option -off {
        type {boolean}
        value BOOL
        summary {Sends a note off.}
        description {
            Sends a note off.
        }
        example {web::midi::note out1 60 -off 1} {}
        error {web::midi::note out1 60 -channel 17} {web::midi::note: expected a channel from 1 to 16 but got "17"} NONE
    }
    example {web::midi::note out1 60 -velocity 90} {}
    example {web::midi::note out1 60 -off 1} {}
    error {web::midi::note out1 60 -channel 17} {web::midi::note: expected a channel from 1 to 16 but got "17"} NONE
    error {web::midi::note out1} {wrong # args: should be "web::midi::note id key ?arg ...?"} NONE
}
