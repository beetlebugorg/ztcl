# The command reference: web::gamepad::state. The format is in
# docs/dev/reference-format.md.

command web::gamepad::state {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::state ?INDEX?}
    summary {Gives the state of one pad, or of each pad, at the time of the call.}
    description {
        The state of a pad is a dict with the keys `index`, `id`, `mapping`, `connected`, `timestamp`, `axes`, `buttons`, and `pressed`. `axes` is a list of numbers from -1 to 1, `buttons` is a list of the values of the buttons from 0 to 1, and `pressed` is a list of 0 and 1. `mapping` is `standard` or an empty string. A stick at rest gives values near 0, and not exactly 0.

        With no INDEX the result is a list of the dicts of the pads. A pad that is not there gives the error `web::gamepad: no pad INDEX`. The states come from one call of the host, with no handle.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A dict, or a list of dicts.}
    page web/gamepad/
    argument INDEX {
        type {integer}
        optional
        summary {The index of the pad, from 0.}
    }
    example {web::gamepad::state 0} {index 0 id {Pad (Vendor: 045e)} mapping standard connected 1 timestamp 1204.5 axes {0.0 0.0 0.0 0.0} buttons {0 0 0 0} pressed {0 0 0 0}}
    error {web::gamepad::state x} {expected a pad index but got "x"} NONE
    error {web::gamepad::state 0 1} {wrong # args: should be "web::gamepad::state ?index?"} NONE
}
