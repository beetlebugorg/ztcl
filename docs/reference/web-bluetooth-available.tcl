# The command reference: web::bluetooth::available. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::available {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::available -command SCRIPT}
    summary {Tells a script whether the computer has a Bluetooth radio.}
    description {
        Calls `getAvailability` of `navigator.bluetooth`. The script gets `ok` and 1 or 0, or `error` and the message.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and 1 or 0, or `error` and the message.}
        description {
            The script that gets `ok` and 1 or 0, or `error` and the message.
        }
        example {web::bluetooth::available -command {apply {{status ok} {puts $ok}}}} {}
        error {web::bluetooth::available -command} {wrong # args: should be "web::bluetooth::available -command script"} NONE
    }
    example {web::bluetooth::available -command {apply {{status ok} {puts $ok}}}} {}
    error {web::bluetooth::available -speed 1} {bad option "-speed": must be -command} NONE
    error {web::bluetooth::available -command} {wrong # args: should be "web::bluetooth::available -command script"} NONE
}
