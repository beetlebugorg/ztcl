# The command reference: web::midi::onchange. The format is in
# docs/dev/reference-format.md.

command web::midi::onchange {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::onchange SCRIPT}
    summary {Runs a script when a MIDI port connects or disconnects.}
    description {
        Runs SCRIPT for each event `statechange` of the MIDI access. The script gets the id and the state of the port, `connected` or `disconnected`, as two more words. A second call replaces the script, and an empty SCRIPT ends it. The command needs `web::midi::request` to have ended with `ok`. Firefox never fires the event.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/midi/
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::midi::onchange {apply {{id state} {puts "$id is $state"}}}} {}
    error {web::midi::onchange} {wrong # args: should be "web::midi::onchange script"} NONE
    error {web::midi::onchange x} {web::midi: no MIDI access: call web::midi::request first} NONE
}
