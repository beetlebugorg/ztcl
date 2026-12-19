# The command reference: web::gamepad::poll. The format is in
# docs/dev/reference-format.md.

command web::gamepad::poll {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::poll ?-interval MS? -command SCRIPT}
    summary {Runs a script with the states of the pads at an interval.}
    description {
        Reads the states of the pads each MS milliseconds with `after` and runs SCRIPT with the list of the dicts of `web::gamepad::state` as one more word. The default interval is 16 ms, which is about 60 times a second. A second call replaces the poll, and an empty SCRIPT ends it. The command needs the event loop of the page, so the page grants `event` too. With no event loop it gives the error `web::gamepad::poll: the page has no event loop: grant "event"`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow` and `event`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/gamepad/
    option -interval {
        type {integer}
        value MS
        summary {The time between two reads, in milliseconds, 1 or more.}
        description {
            The time between two reads, in milliseconds, 1 or more.
        }
        example {web::gamepad::poll -interval 16 -command frame} {}
        error {web::gamepad::poll -interval 0 -command frame} {expected a positive integer interval but got "0"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets the list of the states of the pads, or an empty string to end the poll.}
        description {
            The script that gets the list of the states of the pads, or an empty string to end the poll.
        }
        example {web::gamepad::poll -interval 16 -command frame} {}
        error {web::gamepad::poll -interval 0 -command frame} {expected a positive integer interval but got "0"} NONE
    }
    example {web::gamepad::poll -interval 16 -command frame} {}
    example {web::gamepad::poll -command {}} {}
    error {web::gamepad::poll -interval 0 -command frame} {expected a positive integer interval but got "0"} NONE
    error {web::gamepad::poll -interval} {wrong # args: should be "web::gamepad::poll ?-interval ms? -command script"} NONE
}
