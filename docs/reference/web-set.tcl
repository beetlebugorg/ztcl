# The command reference: web::set. The format is in
# docs/dev/reference-format.md.

command web::set {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::set OBJ ATTR VALUE}
    summary {Sets an attribute of an object of the page.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that writes an attribute. ATTR must be a writable attribute of the interface of OBJ in the table of the Web IDL, and its group must be one that the page granted. The bridge converts VALUE by the type of the attribute, as it does for an argument of `web::call`: a number, a string, a list, a dict, a byte array, or a handle.

        An attribute that is read only gives `web: the attribute "ATTR" of INTERFACE is read-only`, and an attribute of an event handler type gives `web: the attribute "ATTR" is an event handler: use web::on`. An attribute that is not in the table gives `web: the interface "NAME" has no attribute "ATTR"`. A value that does not fit the type gives an error with the name of the type.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {An empty string.}
    page modules/web/
    argument OBJ {
        type {handle}
        summary {The handle of the object, such as web1.}
    }
    argument ATTR {
        type {string}
        summary {The name of the attribute.}
    }
    argument VALUE {
        type {value}
        summary {The new value, converted by the type of the attribute.}
    }
    example {web::set web1 binaryType arraybuffer} {}
    error {web::set web1 binaryType} {wrong # args: should be "web::set obj attr value"} NONE
}
