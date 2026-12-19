# The command reference: web::new. The format is in
# docs/dev/reference-format.md.

command web::new {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::new INTERFACE ?ARG ...?}
    summary {Makes an object of an interface of the page with its constructor, such as a WebSocket, and gives its handle.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that calls `new` on a class of the page. INTERFACE must be an interface of the table of the Web IDL with a constructor, in a group that the page granted, such as `WebSocket` in the group `websocket`. The arguments follow the constructor of the table, as the arguments of `web::call` follow a method: a string, a number, a list for a sequence, a dict for a dictionary, a byte array for bytes, and a handle for an interface. The result is a handle `webN` for `web::get`, `web::set`, `web::call`, `web::on`, and `web::release`.

        An interface of a group that the page did not grant gives `web: the group "NAME" is not allowed`. An interface with no constructor in the table gives `web: the interface "NAME" has no constructor`, and a page with no such class gives `web: this browser has no NAME`. An exception of the constructor, such as a `SyntaxError` for a bad URL of a `WebSocket`, is an error with the name and the message of the exception after `web: `.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {The handle of the new object.}
    page modules/web/
    argument INTERFACE {
        type {interface name}
        summary {An interface of the table of the Web IDL that has a constructor, such as WebSocket.}
    }
    argument ARG {
        type {value}
        optional
        repeats
        summary {An argument of the constructor, converted by its type in the table.}
    }
    example {web::new WebSocket ws://127.0.0.1:8080/ {chat}} web1
    example {web::get web1 binaryType} blob
    error {web::new Navigator} {web: the interface "Navigator" has no constructor} NONE
    error {web::new WebSocket} {web: wrong # args: should be "web::new WebSocket url ?protocols?"} NONE
}
