# The command reference: web::bluetooth::devices. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::devices {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::devices -command SCRIPT}
    summary {Gives the devices that the user granted before to a script.}
    description {
        Calls `getDevices` of `navigator.bluetooth`. The script gets `ok` and a list of handles of devices, or `error` and the message. The list is empty when the user granted no device. The command shows no chooser. A browser gives `getDevices` only behind a flag in some versions: see the support table of the page of the group.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of devices, or `error` and the message.}
        description {
            The script that gets `ok` and the list of devices, or `error` and the message.
        }
        example {web::bluetooth::devices -command {apply {{status devs} {puts $devs}}}} {}
        error {web::bluetooth::devices -command} {wrong # args: should be "web::bluetooth::devices -command script"} NONE
    }
    example {web::bluetooth::devices -command {apply {{status devs} {puts $devs}}}} {}
    error {web::bluetooth::devices -speed 1} {bad option "-speed": must be -command} NONE
    error {web::bluetooth::devices -command} {wrong # args: should be "web::bluetooth::devices -command script"} NONE
}
