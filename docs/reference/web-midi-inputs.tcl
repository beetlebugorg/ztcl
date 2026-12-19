# The command reference: web::midi::inputs. The format is in
# docs/dev/reference-format.md.

command web::midi::inputs {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::inputs}
    summary {Gives the ids of the MIDI input ports.}
    description {
        The ids are the keys of the map `inputs` of the MIDI access. The command needs `web::midi::request` to have ended with `ok`, and gives the error `web::midi: no MIDI access: call web::midi::request first` before.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A list of port ids.}
    page web/midi/
    example {web::midi::inputs} {in1 in2}
    error {web::midi::inputs x} {wrong # args: should be "web::midi::inputs"} NONE
    error {web::midi::inputs} {web::midi: no MIDI access: call web::midi::request first} NONE
}
