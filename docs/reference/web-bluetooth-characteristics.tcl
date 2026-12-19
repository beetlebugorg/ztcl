# The command reference: web::bluetooth::characteristics. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::characteristics {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::characteristics SERVICE ?UUID? -command SCRIPT}
    summary {Gives the characteristics of a service, or the ones with a UUID.}
    description {
        Calls `getCharacteristics` of the service. The script gets `ok` and a list of handles of characteristics, or `error` and the message.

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
        optional
        summary {A 16-bit or 32-bit number, a name such as heart_rate, or a full UUID.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of characteristics, or `error` and the message.}
        description {
            The script that gets `ok` and the list of characteristics, or `error` and the message.
        }
        example {web::bluetooth::characteristics web3 -command got} {}
        error {web::bluetooth::characteristics} {wrong # args: should be "web::bluetooth::characteristics service ?arg ...?"} NONE
    }
    example {web::bluetooth::characteristics web3 -command got} {}
    error {web::bluetooth::characteristics} {wrong # args: should be "web::bluetooth::characteristics service ?arg ...?"} NONE
    error {web::bluetooth::characteristics web3 -speed 1} {bad option "-speed": must be -command} NONE
}
