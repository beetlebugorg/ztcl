# The command reference: web::midi::send. The format is in
# docs/dev/reference-format.md.

command web::midi::send {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::send ID MESSAGE ?-at MS?}
    summary {Sends a message to a MIDI output.}
    description {
        Calls `send` of the output. MESSAGE is a list of bytes from 0 to 255, such as `0xC0 5` for the program change to program 5 on channel 1. A byte out of the range gives the error `web::midi::send: expected a byte from 0 to 255 but got "N"`. With `-at` the browser sends the message at that time of `performance.now()`, so a script can play a sequence on time. An id of an input port gives the error `web::midi: the port "ID" is not an output`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/midi/
    argument ID {
        type {string}
        summary {The id of a port, as `inputs` and `outputs` give it.}
    }
    argument MESSAGE {
        type {list}
        summary {The bytes of the message.}
    }
    option -at {
        type {number}
        value MS
        summary {The time of `performance.now()` to send the message.}
        description {
            The time of `performance.now()` to send the message.
        }
        example {web::midi::send out1 {144 60 100} -at 1200.5} {}
        error {web::midi::send out1} {wrong # args: should be "web::midi::send id message ?arg ...?"} NONE
    }
    example {web::midi::send out1 {0xC0 5}} {}
    example {web::midi::send out1 {144 60 100} -at 1200.5} {}
    error {web::midi::send out1} {wrong # args: should be "web::midi::send id message ?arg ...?"} NONE
    error {web::midi::send out1 {60} -speed 1} {bad option "-speed": must be -at} NONE
}
