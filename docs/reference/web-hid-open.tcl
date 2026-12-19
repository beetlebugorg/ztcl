# The command reference: web::hid::open. The format is in
# docs/dev/reference-format.md.

command web::hid::open {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::open DEVICE ?-command SCRIPT?}
    summary {Opens a HID device.}
    description {
        Calls `open` of the device. A device must be open before it gets reports or sends them. The script gets `ok` and an empty string, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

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
        example {web::hid::open web2 -command {opened web2}} {}
        error {web::hid::open} {wrong # args: should be "web::hid::open dev ?arg ...?"} NONE
    }
    example {web::hid::open web2 -command {opened web2}} {}
    error {web::hid::open} {wrong # args: should be "web::hid::open dev ?arg ...?"} NONE
    error {web::hid::open web2 -speed 1} {bad option "-speed": must be -command} NONE
}
