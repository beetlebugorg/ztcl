# The command reference: web::off. The format is in
# docs/dev/reference-format.md.

command web::off {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::off OBJ EVENT}
    summary {Ends the script of `web::on` for an event of an object of the page.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that removes the script that `web::on` set for EVENT on OBJ. The events that come later run no script. An event that has no script gives no error.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {An empty string.}
    page modules/web/
    argument OBJ {
        type {handle}
        summary {The handle of the object, such as web1.}
    }
    argument EVENT {
        type {string}
        summary {The type of the event.}
    }
    example {web::off web1 connect} {}
    error {web::off web1} {wrong # args: should be "web::off obj event"} NONE
}
