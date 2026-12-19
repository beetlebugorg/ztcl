# The command reference: web::bluetooth::write. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::write {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::write CHARACTERISTIC BYTES ?-response BOOL? ?-command SCRIPT?}
    summary {Writes the value of a characteristic.}
    description {
        Calls `writeValue` of the characteristic. With `-response 1` it calls `writeValueWithResponse`, and with `-response 0` it calls `writeValueWithoutResponse`. The script gets `ok` and an empty string, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument CHARACTERISTIC {
        type {handle}
        summary {The handle of a characteristic.}
    }
    argument BYTES {
        type {bytes}
        summary {The value, a byte array, such as the result of binary format.}
    }
    option -response {
        type {boolean}
        value BOOL
        summary {Chooses a write with a response, or with none.}
        description {
            Chooses a write with a response, or with none.
        }
        example {web::bluetooth::write web4 [binary format su 500] -response 0} {}
        error {web::bluetooth::write web4 x -response maybe} {expected boolean but got "maybe"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and an empty string, or error and the message.}
        description {
            The script that gets ok and an empty string, or error and the message.
        }
        example {web::bluetooth::write web4 [binary format su 500] -response 0} {}
        error {web::bluetooth::write web4 x -response maybe} {expected boolean but got "maybe"} NONE
    }
    example {web::bluetooth::write web4 [binary format su 500] -response 0} {}
    error {web::bluetooth::write web4 x -response maybe} {expected boolean but got "maybe"} NONE
    error {web::bluetooth::write web4} {wrong # args: should be "web::bluetooth::write char bytes ?arg ...?"} NONE
    error {web::bluetooth::write web4 x -speed 1} {bad option "-speed": must be -command, or -response} NONE
}
