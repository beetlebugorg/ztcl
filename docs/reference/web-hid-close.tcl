# The command reference: web::hid::close. The format is in
# docs/dev/reference-format.md.

command web::hid::close {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::close DEVICE ?-command SCRIPT?}
    summary {Closes a HID device.}
    description {
        Calls `close` of the device. The script gets `ok` and an empty string, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and an empty string, or error and the message.}
        description {
            The script that gets ok and an empty string, or error and the message.
        }
        example {web::hid::close web2} {}
        error {web::hid::close} {wrong # args: should be "web::hid::close dev ?arg ...?"} NONE
    }
    example {web::hid::close web2} {}
    error {web::hid::close} {wrong # args: should be "web::hid::close dev ?arg ...?"} NONE
    error {web::hid::close web2 -speed 1} {bad option "-speed": must be -command} NONE
}
