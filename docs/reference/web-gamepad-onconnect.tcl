# The command reference: web::gamepad::onconnect. The format is in
# docs/dev/reference-format.md.

command web::gamepad::onconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::onconnect SCRIPT}
    summary {Runs a script when a new pad shows to the page.}
    description {
        Listens to the event `gamepadconnected` of `window`. A browser shows a pad to the page only after a press of a button on it, for privacy. SCRIPT gets the index and the id of the pad as two more words. A second call replaces the script, and an empty SCRIPT ends it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/gamepad/
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::gamepad::onconnect {apply {{index id} {puts "pad $index: $id"}}}} {}
    error {web::gamepad::onconnect} {wrong # args: should be "web::gamepad::onconnect script"} NONE
}
