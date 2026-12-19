# The command reference: web::root. The format is in
# docs/dev/reference-format.md.

command web::root {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::root NAME}
    summary {Gives the handle of a root object of the page, such as `navigator.serial`.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that looks up a global object by its path. NAME is a path of names with dots, such as `navigator.serial` or `window`. The path starts at the global object that the option `webRoot` of `Interp.create` sets, which is `globalThis` by default. The result is a handle `webN` for `web::get`, `web::set`, `web::call`, `web::on`, and `web::release`. The same object gives the same handle.

        A path that is not a root of the table gives `web: no root "NAME": must be` and the list of the roots. A root that the browser does not have gives `web: this browser has no NAME`. A root of a group that the page did not grant gives `web: the group "NAME" is not allowed`.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {The handle of the object.}
    page modules/web/
    argument NAME {
        type {path}
        summary {The path of the object from the global object, such as navigator.serial.}
    }
    example {web::root navigator.serial} {web1}
    example {web::root window} {web2}
    error {web::root} {wrong # args: should be "web::root name"} NONE
    error {web::root a b} {wrong # args: should be "web::root name"} NONE
}
