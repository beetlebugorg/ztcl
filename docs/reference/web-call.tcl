# The command reference: web::call. The format is in
# docs/dev/reference-format.md.

command web::call {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::call ?-bytes? OBJ METHOD ?ARG ...? ?-command SCRIPT?}
    summary {Calls a method of an object of the page and gives its value, or gives the result of a promise to a script.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that calls a method. METHOD must be a method of the interface of OBJ in the table of the Web IDL, and its group must be one that the page granted. The bridge converts each ARG by the type of the argument in the table: a string, a number, a list for a sequence, a dict for a dictionary, a byte array for bytes, and a handle for an interface. An object that the method gives is a handle `webN`.

        A method that gives a promise needs `-command SCRIPT` as the last two words. The call gives an empty string. When the promise ends, `runEvents` of the page runs SCRIPT at the global level with two words appended: `ok` and the value, or `error` and the message. A call of such a method with no `-command` gives `web: the method "NAME" gives a promise: use -command`.

        With `-bytes`, an argument of a union of text and bytes, such as the data of `WebSocket.send`, is bytes. With no `-bytes`, it is text.

        The command exists only in `ztcl-host.wasm`, after the page grants a group of `web:` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {The value of the method, or an empty string when the method gives a promise.}
    page modules/web/
    argument OBJ {
        type {handle}
        summary {The handle of the object, such as web1.}
    }
    argument METHOD {
        type {string}
        summary {The name of the method.}
    }
    argument ARG {
        type {value}
        optional
        repeats
        summary {An argument of the method, converted by its type in the table.}
    }
    example {web::call web1 getInfo} {usbProductId 22336 usbVendorId 9025}
    example {web::call web1 getPorts -command {puts}} {}
    example {web::call -bytes web2 send {a b}} {}
    error {web::call web1} {wrong # args: should be "web::call ?-bytes? obj method ?arg ...? ?-command script?"} NONE
    error {web::call web1 getPorts} {web: the method "getPorts" gives a promise: use -command} NONE
}
