# The command reference: web::get. The format is in
# docs/dev/reference-format.md.

command web::get {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::get OBJ ATTR}
    summary {Gives the value of an attribute of an object of the page.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that reads an attribute. ATTR must be an attribute of the interface of OBJ in the table of the Web IDL, and its group must be one that the page granted. The value is converted by the type of the attribute: a string, a number, 0 or 1 for a boolean, a handle `webN` for an interface, a byte array for bytes, and an empty string for `undefined` and `null`.

        An attribute of an event handler type, such as `onconnect`, gives `web: the attribute "onconnect" is an event handler: use web::on`. An attribute that is not in the table gives `web: the interface "NAME" has no attribute "ATTR"`. A word that is not a handle gives `invalid web handle "WORD"`.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {The value of the attribute.}
    page modules/web/
    argument OBJ {
        type {handle}
        summary {The handle of the object, such as web1.}
    }
    argument ATTR {
        type {string}
        summary {The name of the attribute.}
    }
    example {web::get web1 binaryType} {blob}
    example {web::get web1 readyState} {0}
    error {web::get web1} {wrong # args: should be "web::get obj attr"} NONE
    error {web::get nothing readyState} {invalid web handle "nothing"} NONE
}
