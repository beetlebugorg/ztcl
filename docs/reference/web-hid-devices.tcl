# The command reference: web::hid::devices. The format is in
# docs/dev/reference-format.md.

command web::hid::devices {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::devices -command SCRIPT}
    summary {Gives the HID devices that the user granted before to a script.}
    description {
        Calls `getDevices` of `navigator.hid`. The script gets `ok` and a list of handles of devices, or `error` and the message. The list is empty when the user granted no device. The command shows no chooser.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of devices, or `error` and the message.}
        description {
            The script that gets `ok` and the list of devices, or `error` and the message.
        }
        example {web::hid::devices -command {apply {{status devs} {puts $devs}}}} {}
        error {web::hid::devices -command} {wrong # args: should be "web::hid::devices -command script"} NONE
    }
    example {web::hid::devices -command {apply {{status devs} {puts $devs}}}} {}
    error {web::hid::devices -speed 1} {bad option "-speed": must be -command} NONE
    error {web::hid::devices -command} {wrong # args: should be "web::hid::devices -command script"} NONE
}
