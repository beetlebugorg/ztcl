# The command reference: web::gamepad::ondisconnect. The format is in
# docs/dev/reference-format.md.

command web::gamepad::ondisconnect {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::ondisconnect SCRIPT}
    summary {Runs a script when a pad goes away.}
    description {
        Listens to the event `gamepaddisconnected` of `window`. SCRIPT gets the index and the id of the pad as two more words. A second call replaces the script, and an empty SCRIPT ends it.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/gamepad/
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::gamepad::ondisconnect {apply {{index id} {puts "pad $index went away"}}}} {}
    error {web::gamepad::ondisconnect} {wrong # args: should be "web::gamepad::ondisconnect script"} NONE
}
