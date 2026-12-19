# The command reference: web::hid::send. The format is in
# docs/dev/reference-format.md.

command web::hid::send {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::send DEVICE REPORT BYTES ?-command SCRIPT?}
    summary {Sends an output report to a device.}
    description {
        Calls `sendReport` of the device. REPORT is the id of the report, 0 for a device with no report ids. The script gets `ok` and an empty string, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    argument REPORT {
        type {integer}
        summary {The id of the report.}
    }
    argument BYTES {
        type {bytes}
        summary {The data of the report, a byte array.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and an empty string, or error and the message.}
        description {
            The script that gets ok and an empty string, or error and the message.
        }
        example {web::hid::send web2 1 [binary format c3 {255 0 128}]} {}
        error {web::hid::send web2 1} {wrong # args: should be "web::hid::send dev report bytes ?arg ...?"} NONE
    }
    example {web::hid::send web2 1 [binary format c3 {255 0 128}]} {}
    error {web::hid::send web2 1} {wrong # args: should be "web::hid::send dev report bytes ?arg ...?"} NONE
    error {web::hid::send web2 1 x -speed 1} {bad option "-speed": must be -command} NONE
}
