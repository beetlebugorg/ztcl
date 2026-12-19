# The command reference: web::bluetooth::uuid. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::uuid {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::uuid ID}
    summary {Gives the full UUID of a number or a name of Web Bluetooth.}
    description {
        A number from 0 to 0xffffffff gives the full UUID with the base of Bluetooth, such as `0000180d-0000-1000-8000-00805f9b34fb` for `0x180d`. A name, such as `heart_rate`, and a full UUID stay as they are. The other commands of `web::bluetooth::` call this command for each UUID that they take, so a script rarely calls it.

        A number out of the range gives an error.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {The UUID.}
    page web/bluetooth/
    argument ID {
        type {string}
        summary {A 16-bit or 32-bit number, a name such as heart_rate, or a full UUID.}
    }
    example {web::bluetooth::uuid 0x180d} {0000180d-0000-1000-8000-00805f9b34fb}
    example {web::bluetooth::uuid heart_rate} {heart_rate}
    error {web::bluetooth::uuid 0x100000000} {web::bluetooth: the UUID number 0x100000000 is out of the range 0 to 0xffffffff} NONE
    error {web::bluetooth::uuid} {wrong # args: should be "web::bluetooth::uuid id"} NONE
}
