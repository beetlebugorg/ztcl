# The command reference: web::bluetooth::ondisconnect. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::ondisconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::ondisconnect DEVICE SCRIPT}
    summary {Runs a script when a device disconnects.}
    description {
        Runs SCRIPT for the event `gattserverdisconnected` of the device, which comes when the device goes out of range, turns off, or disconnects. The script gets the handle of the device as one more word. A second call for the same device replaces the script, and an empty SCRIPT ends it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::bluetooth::ondisconnect web2 {apply {{dev} {puts "lost $dev"}}}} {}
    error {web::bluetooth::ondisconnect web2} {wrong # args: should be "web::bluetooth::ondisconnect device script"} NONE
}
