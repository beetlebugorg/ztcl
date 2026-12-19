# The command reference: web::midi::listen. The format is in
# docs/dev/reference-format.md.

command web::midi::listen {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::listen ID SCRIPT}
    summary {Runs a script for each message of a MIDI input.}
    description {
        Runs SCRIPT for each event `midimessage` of the input and opens the port. The script gets the id of the port and the message as a list of numbers from 0 to 255, such as `144 60 100` for a note on of middle C, as two more words. A second call for the same port replaces the script, and an empty SCRIPT ends it. An id of an output port gives the error `web::midi: the port "ID" is not an input`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/midi/
    argument ID {
        type {string}
        summary {The id of a port, as `inputs` and `outputs` give it.}
    }
    argument SCRIPT {
        type {script}
        summary {The script to run, or an empty string to end it.}
    }
    example {web::midi::listen in1 heard} {}
    error {web::midi::listen in1} {wrong # args: should be "web::midi::listen id script"} NONE
}
