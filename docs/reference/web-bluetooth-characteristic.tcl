# The command reference: web::bluetooth::characteristic. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::characteristic {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::characteristic SERVICE UUID -command SCRIPT}
    summary {Gives one characteristic of a service by its UUID.}
    description {
        Calls `getCharacteristic` of the service. The script gets `ok` and the handle of the characteristic, or `error` and the message.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument SERVICE {
        type {handle}
        summary {The handle of a service.}
    }
    argument UUID {
        type {string}
        summary {A 16-bit or 32-bit number, a name such as heart_rate, or a full UUID.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the characteristic handle, or `error` and the message.}
        description {
            The script that gets `ok` and the characteristic handle, or `error` and the message.
        }
        example {web::bluetooth::characteristic web3 heart_rate_measurement -command got} {}
        error {web::bluetooth::characteristic web3} {wrong # args: should be "web::bluetooth::characteristic service id ?arg ...?"} NONE
    }
    example {web::bluetooth::characteristic web3 heart_rate_measurement -command got} {}
    error {web::bluetooth::characteristic web3} {wrong # args: should be "web::bluetooth::characteristic service id ?arg ...?"} NONE
    error {web::bluetooth::characteristic web3 battery_level -speed 1} {bad option "-speed": must be -command} NONE
}
