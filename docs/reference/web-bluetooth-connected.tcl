# The command reference: web::bluetooth::connected. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::connected {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::connected DEVICE}
    summary {Tells whether a device has a connection to its GATT server.}
    description {
        Reads `connected` of the `gatt` of the device. A device with no `gatt` gives 0.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {1 or 0.}
    page web/bluetooth/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    example {web::bluetooth::connected web2} {1}
    error {web::bluetooth::connected} {wrong # args: should be "web::bluetooth::connected device"} NONE
}
