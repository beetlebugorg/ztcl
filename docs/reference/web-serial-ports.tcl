# The command reference: web::serial::ports. The format is in
# docs/dev/reference-format.md.

command web::serial::ports {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::serial::ports -command script}
    summary {Gives the ports that the user granted before as channel names to a script.}
    description {
        The command of Web Serial in `ztcl-host.wasm` that calls `getPorts` of `navigator.serial`. The script gets `ok` and a list of port names, such as `webserial1`, or `error` and the message. The list is empty when the user granted no port. `open` of a name with `r` or `r+` gives a channel. The command shows no chooser, so it needs no gesture of the user.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:serial` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {An empty string.}
    page web/serial/
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the list of port names, or error and the message.}
        description {
            The option is required.
        }
        example {web::serial::ports -command {apply {{status ports} {puts $ports}}}} {}
        error {web::serial::ports} {wrong # args: should be "web::serial::ports -command script"} NONE
    }
    example {web::serial::ports -command {apply {{status ports} {puts $ports}}}} {}
    error {web::serial::ports} {wrong # args: should be "web::serial::ports -command script"} NONE
}
