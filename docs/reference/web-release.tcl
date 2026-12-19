# The command reference: web::release. The format is in
# docs/dev/reference-format.md.

command web::release {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::release OBJ}
    summary {Ends a handle of the page and the scripts of `web::on` of its object.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that frees the handle `webN`. A handle stays until `web::release` or the end of the interpreter, so a script that gets many objects, such as the events of `%event`, releases each one when it is done. The scripts of `web::on` of the object end with the handle. A later use of the handle gives `invalid web handle "WORD"`.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {An empty string.}
    page modules/web/
    argument OBJ {
        type {handle}
        summary {The handle to end, such as web1.}
    }
    example {web::release web1} {}
    error {web::release} {wrong # args: should be "web::release obj"} NONE
}
