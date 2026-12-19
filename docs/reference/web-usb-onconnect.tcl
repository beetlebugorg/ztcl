# The command reference: web::usb::onconnect. The format is in
# docs/dev/reference-format.md.

command web::usb::onconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::onconnect SCRIPT}
    summary {Runs a script when the system connects a device that the page may use.}
    description {
        Listens to the event `connect` of `navigator.usb`. SCRIPT gets the handle of the device as one more word. A second call replaces the script, and an empty SCRIPT ends it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::usb::onconnect {apply {{dev} {puts "connect $dev"}}}} {}
    error {web::usb::onconnect} {wrong # args: should be "web::usb::onconnect script"} NONE
}
