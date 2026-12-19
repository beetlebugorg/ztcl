# The command reference: web::on. The format is in
# docs/dev/reference-format.md.

command web::on {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::on OBJ EVENT SCRIPT}
    summary {Runs a script for each event of a type that an object of the page gets.}
    description {
        The command of the bridge `web::` of `ztcl-host.wasm` that listens to an event. EVENT is the type of the event, such as `connect`, and the interface of OBJ must have an attribute `on` followed by the type, of the type `EventHandler`, in the table of the Web IDL. A second `web::on` of the same object and the same event replaces the script. An event of an interface with no such attribute gives `web: the interface "NAME" has no event "EVENT"`.

        `runEvents` of the page runs SCRIPT at the global level, with its own compute limit. Before the run, these names in SCRIPT get the values of the event, each as one list element: `%type`, `%target`, `%detail`, `%value`, `%data`, `%binary`, `%event`, and `%%` for one `%`. A script that uses `%event` releases the handle with `web::release`. [The page of `web::`](modules/web/#events) has the table.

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
    argument SCRIPT {
        type {script}
        summary {The script to run for each event, with the % names replaced.}
    }
    example {web::on web1 connect {puts "connect: [web::call %target getInfo]"}} {}
    error {web::on web1 connect} {wrong # args: should be "web::on obj event script"} NONE
}
