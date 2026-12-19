# The command reference: web::hid::feature. The format is in
# docs/dev/reference-format.md.

command web::hid::feature {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::feature DEVICE REPORT ?BYTES? ?-command SCRIPT?}
    summary {Reads or writes a feature report of a device.}
    description {
        With no BYTES the command calls `receiveFeatureReport` and needs `-command`: the script gets `ok` and the bytes, or `error` and the message. With BYTES it calls `sendFeatureReport`, and the script gets `ok` and an empty string, or `error` and the message. With no `-command` for a write, an error goes to the error handler of the page.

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
        optional
        summary {The data to write, which a call with no data replaces with a read.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the bytes for a read, or an empty string for a write, or error and the message.}
        description {
            The script that gets ok and the bytes for a read, or an empty string for a write, or error and the message.
        }
        example {web::hid::feature web2 3 -command {apply {{status bytes} {puts [binary encode hex $bytes]}}}} {}
        error {web::hid::feature web2 3} {wrong # args: should be "web::hid::feature device report ?bytes? ?-command script?"} NONE
    }
    example {web::hid::feature web2 3 -command {apply {{status bytes} {puts [binary encode hex $bytes]}}}} {}
    example {web::hid::feature web2 4 [binary format c 1]} {}
    error {web::hid::feature web2 3} {wrong # args: should be "web::hid::feature device report ?bytes? ?-command script?"} NONE
    error {web::hid::feature web2 3 x -speed 1} {bad option "-speed": must be -command} NONE
}
