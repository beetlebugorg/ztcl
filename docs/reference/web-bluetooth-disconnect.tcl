# The command reference: web::bluetooth::disconnect. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::disconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::disconnect DEVICE}
    summary {Disconnects from the GATT server of a device.}
    description {
        Calls `disconnect` of the `gatt` of the device. The command gives at once and has no script.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    example {web::bluetooth::disconnect web2} {}
    error {web::bluetooth::disconnect} {wrong # args: should be "web::bluetooth::disconnect device"} NONE
}
