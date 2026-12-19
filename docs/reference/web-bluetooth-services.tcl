# The command reference: web::bluetooth::services. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::services {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::services DEVICE ?UUID? -command SCRIPT}
    summary {Gives the primary services of a device, or the ones with a UUID.}
    description {
        Calls `getPrimaryServices` of the `gatt` of the device. The script gets `ok` and a list of handles of services, or `error` and the message. The device must be connected, and the page gets only the services of the filters and of `-optional` of `request`.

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
        optional
        summary {A 16-bit or 32-bit number, a name such as heart_rate, or a full UUID.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of services, or `error` and the message.}
        description {
            The script that gets `ok` and the list of services, or `error` and the message.
        }
        example {web::bluetooth::services web2 -command got} {}
        error {web::bluetooth::services} {wrong # args: should be "web::bluetooth::services device ?arg ...?"} NONE
    }
    example {web::bluetooth::services web2 -command got} {}
    example {web::bluetooth::services web2 battery_service -command got} {}
    error {web::bluetooth::services} {wrong # args: should be "web::bluetooth::services device ?arg ...?"} NONE
    error {web::bluetooth::services web2 -speed 1} {bad option "-speed": must be -command} NONE
}
