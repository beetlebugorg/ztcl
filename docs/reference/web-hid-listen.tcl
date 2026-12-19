# The command reference: web::hid::listen. The format is in
# docs/dev/reference-format.md.

command web::hid::listen {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::listen DEVICE SCRIPT}
    summary {Runs a script for each input report of a device.}
    description {
        Runs SCRIPT for each event `inputreport` of the device. The script gets the handle of the device, the id of the report, and the data as a byte array, as three more words. A second call for the same device replaces the script, and an empty SCRIPT ends it. The device must be open.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::hid::listen web2 report} {}
    error {web::hid::listen web2} {wrong # args: should be "web::hid::listen dev script"} NONE
}
