# The command reference: web::bluetooth::service. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::service {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::service DEVICE UUID -command SCRIPT}
    summary {Gives one primary service of a device by its UUID.}
    description {
        Calls `getPrimaryService` of the `gatt` of the device. The script gets `ok` and the handle of the service, or `error` and the message, such as `web: NotFoundError: No Services matching UUID`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    argument UUID {
        type {string}
        summary {A 16-bit or 32-bit number, a name such as heart_rate, or a full UUID.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the service handle, or `error` and the message.}
        description {
            The script that gets `ok` and the service handle, or `error` and the message.
        }
        example {web::bluetooth::service web2 heart_rate -command got} {}
        error {web::bluetooth::service web2} {wrong # args: should be "web::bluetooth::service device id ?arg ...?"} NONE
    }
    example {web::bluetooth::service web2 heart_rate -command got} {}
    error {web::bluetooth::service web2} {wrong # args: should be "web::bluetooth::service device id ?arg ...?"} NONE
    error {web::bluetooth::service web2 heart_rate -speed 1} {bad option "-speed": must be -command} NONE
}
