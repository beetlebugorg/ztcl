# The command reference: web::bluetooth::read. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::read {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::read CHARACTERISTIC -command SCRIPT}
    summary {Reads the value of a characteristic.}
    description {
        Calls `readValue` of the characteristic. The script gets `ok` and the value as a byte array, or `error` and the message. Use `binary scan` to get numbers from the bytes.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument CHARACTERISTIC {
        type {handle}
        summary {The handle of a characteristic.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the bytes of the value, or `error` and the message.}
        description {
            The script that gets `ok` and the bytes of the value, or `error` and the message.
        }
        example {web::bluetooth::read web4 -command {apply {{status v} {puts [scan $v %c]}}}} {}
        error {web::bluetooth::read} {wrong # args: should be "web::bluetooth::read char ?arg ...?"} NONE
    }
    example {web::bluetooth::read web4 -command {apply {{status v} {puts [scan $v %c]}}}} {}
    error {web::bluetooth::read} {wrong # args: should be "web::bluetooth::read char ?arg ...?"} NONE
    error {web::bluetooth::read web4 -speed 1} {bad option "-speed": must be -command} NONE
}
