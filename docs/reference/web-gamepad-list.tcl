# The command reference: web::gamepad::list. The format is in
# docs/dev/reference-format.md.

command web::gamepad::list {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::list}
    summary {Gives the indexes of the connected pads.}
    description {
        Reads `navigator.getGamepads()` once and gives the index of each pad whose `connected` is true. The list is empty when no pad is there. A browser shows a pad to the page only after a press of a button on it. A browser with no Gamepad API gives the error `web::gamepad: this browser has no Gamepad API`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A list of integers.}
    page web/gamepad/
    example {web::gamepad::list} {0 1}
    error {web::gamepad::list x} {wrong # args: should be "web::gamepad::list"} NONE
}
