# The command reference: web::midi::outputs. The format is in
# docs/dev/reference-format.md.

command web::midi::outputs {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::outputs}
    summary {Gives the ids of the MIDI output ports.}
    description {
        The ids are the keys of the map `outputs` of the MIDI access. The command needs `web::midi::request` to have ended with `ok`, and gives the error `web::midi: no MIDI access: call web::midi::request first` before.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A list of port ids.}
    page web/midi/
    example {web::midi::outputs} {out1}
    error {web::midi::outputs x} {wrong # args: should be "web::midi::outputs"} NONE
    error {web::midi::outputs} {web::midi: no MIDI access: call web::midi::request first} NONE
}
