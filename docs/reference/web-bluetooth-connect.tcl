# The command reference: web::bluetooth::connect. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::connect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::connect DEVICE -command SCRIPT}
    summary {Connects to the GATT server of a device.}
    description {
        Calls `connect` of the `gatt` of the device. The script gets `ok` and the handle of the device, or `error` and the message, such as `web: NetworkError: Connection attempt failed.` A device with no `gatt` gives the error `web::bluetooth: the device HANDLE has no GATT server`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the device handle, or `error` and the message.}
        description {
            The script that gets `ok` and the device handle, or `error` and the message.
        }
        example {web::bluetooth::connect web2 -command connected} {}
        error {web::bluetooth::connect} {wrong # args: should be "web::bluetooth::connect device ?arg ...?"} NONE
    }
    example {web::bluetooth::connect web2 -command connected} {}
    error {web::bluetooth::connect} {wrong # args: should be "web::bluetooth::connect device ?arg ...?"} NONE
    error {web::bluetooth::connect web2 -speed 1} {bad option "-speed": must be -command} NONE
}
