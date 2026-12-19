# The command reference: web::hid::onconnect. The format is in
# docs/dev/reference-format.md.

command web::hid::onconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::onconnect SCRIPT}
    summary {Runs a script when the system connects a device that the page may use.}
    description {
        Listens to the event `connect` of `navigator.hid`. SCRIPT gets the handle of the device as one more word. A second call replaces the script, and an empty SCRIPT ends it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::hid::onconnect {apply {{dev} {puts "connect $dev"}}}} {}
    error {web::hid::onconnect} {wrong # args: should be "web::hid::onconnect script"} NONE
}
