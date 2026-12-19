# The command reference: web::serial::request. The format is in
# docs/dev/reference-format.md.

command web::serial::request {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::serial::request ?-filters list? -command script}
    summary {Shows the port chooser of the browser and gives the port as a channel name to a script.}
    description {
        The command of Web Serial in `ztcl-host.wasm` that calls `requestPort` of `navigator.serial`. LIST is the list of the filters, each a dict with the keys of the filter of the API, such as `usbVendorId`. The script gets `ok` and the name of the port, such as `webserial1`, or `error` and the message, such as `web: NotFoundError: No port selected by the user.`. `open` of the name with `r` or `r+` gives a channel, and `fconfigure -mode` opens the port.

        A browser shows the chooser only after a gesture of the user, so call the command from a script of `dom on` for a click.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:serial` with `allow`. The native `ztcl` program has no `web::` commands. The call is one compute unit.
    }
    returns {An empty string.}
    page web/serial/
    option -filters {
        type {list}
        value LIST
        summary {The filters of the chooser, each a dict, such as usbVendorId 9025.}
        description {
            A list of dicts with the keys of the filter of Web Serial. With no -filters, the chooser shows each port.
        }
        example {web::serial::request -filters {{usbVendorId 9025}} -command {apply {{status port} {puts $port}}}} {}
        error {web::serial::request} {wrong # args: should be "web::serial::request ?-filters list? -command script"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the port name, or error and the message.}
        description {
            The option is required. The script runs at the global level when the user picks a port or closes the chooser.
        }
        example {web::serial::request -filters {{usbVendorId 9025}} -command {apply {{status port} {puts $port}}}} {}
        error {web::serial::request} {wrong # args: should be "web::serial::request ?-filters list? -command script"} NONE
    }
    example {web::serial::request -filters {{usbVendorId 9025}} -command {apply {{status port} {puts $port}}}} {}
    error {web::serial::request} {wrong # args: should be "web::serial::request ?-filters list? -command script"} NONE
    error {web::serial::request -speed 9600} {bad option "-speed": must be -command or -filters} NONE
}
