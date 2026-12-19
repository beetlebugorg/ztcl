# The command reference: web::usb::devices. The format is in
# docs/dev/reference-format.md.

command web::usb::devices {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::devices -command SCRIPT}
    summary {Gives the USB devices that the user granted before to a script.}
    description {
        Calls `getDevices` of `navigator.usb`. The script gets `ok` and a list of handles of devices, or `error` and the message. The list is empty when the user granted no device. The command shows no chooser.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of devices, or `error` and the message.}
        description {
            The script that gets `ok` and the list of devices, or `error` and the message.
        }
        example {web::usb::devices -command {apply {{status devs} {puts $devs}}}} {}
        error {web::usb::devices -command} {wrong # args: should be "web::usb::devices -command script"} NONE
    }
    example {web::usb::devices -command {apply {{status devs} {puts $devs}}}} {}
    error {web::usb::devices -speed 1} {bad option "-speed": must be -command} NONE
    error {web::usb::devices -command} {wrong # args: should be "web::usb::devices -command script"} NONE
}
