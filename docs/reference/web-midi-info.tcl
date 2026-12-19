# The command reference: web::midi::info. The format is in
# docs/dev/reference-format.md.

command web::midi::info {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::info ID}
    summary {Gives a dict of the facts of a MIDI port.}
    description {
        The dict has the keys `id`, `name`, `manufacturer`, `type`, `state`, `connection`, and `version`, from the attributes of the port. `type` is `input` or `output`. A port that is not there gives the error `web::midi: no port "ID"`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A dict.}
    page web/midi/
    argument ID {
        type {string}
        summary {The id of a port, as `inputs` and `outputs` give it.}
    }
    example {web::midi::info out1} {id out1 name Synth manufacturer Acme type output state connected connection closed version 1.0}
    error {web::midi::info} {wrong # args: should be "web::midi::info id"} NONE
    error {web::midi::info out1} {web::midi: no MIDI access: call web::midi::request first} NONE
}
