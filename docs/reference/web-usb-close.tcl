# The command reference: web::usb::close. The format is in
# docs/dev/reference-format.md.

command web::usb::close {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::close DEVICE ?-command SCRIPT?}
    summary {Closes a USB device.}
    description {
        Calls `close` of the device. The script gets `ok` and an empty string, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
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
        example {web::usb::close web2} {}
        error {web::usb::close} {wrong # args: should be "web::usb::close dev ?arg ...?"} NONE
    }
    example {web::usb::close web2} {}
    error {web::usb::close} {wrong # args: should be "web::usb::close dev ?arg ...?"} NONE
    error {web::usb::close web2 -speed 1} {bad option "-speed": must be -command} NONE
}
