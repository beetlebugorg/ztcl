# The command reference: web::bluetooth::request. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::request {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::request ?-filters LIST? ?-services LIST? ?-name NAME? ?-prefix TEXT? ?-optional LIST? ?-all BOOL? -command SCRIPT}
    summary {Shows the device chooser of the browser and gives the device to a script.}
    description {
        Calls `requestDevice` of `navigator.bluetooth`. The chooser shows only the devices that match a filter, and the page gets only the services of the filters and of `-optional`. `-services`, `-name`, and `-prefix` make one more filter from their values, and `-filters` is a list of filters of the API, each a dict such as `services heart_rate` or `namePrefix Polar`. A device matches one filter or another. `-all 1` shows each device and goes with no filter. The script gets `ok` and the handle of the device, or `error` and the message, such as `web: NotFoundError: User cancelled the requestDevice() chooser.`

        A browser shows the chooser only after a gesture of the user, so call the command from a script of `dom on` for a click. A browser with no Web Bluetooth gives the error `web::bluetooth: this browser has no Web Bluetooth` at the call.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    option -filters {
        type {list}
        value LIST
        summary {A list of filters of the API, each a dict.}
        description {
            A list of filters of the API, each a dict.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    }
    option -services {
        type {list}
        value LIST
        summary {The services of a filter: names or UUIDs.}
        description {
            The services of a filter: names or UUIDs.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    }
    option -name {
        type {string}
        value NAME
        summary {The exact name of a filter.}
        description {
            The exact name of a filter.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -all 1 -name x -command found} {web::bluetooth::request: -all 1 goes with no filter} NONE
    }
    option -prefix {
        type {string}
        value TEXT
        summary {The start of the name, as a filter.}
        description {
            The start of the name, as a filter.
        }
        example {web::bluetooth::request -prefix BBC -optional e95d6100-251d-470a-a062-fa1922dfa9a8 -command found} {}
        error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    }
    option -optional {
        type {list}
        value LIST
        summary {The services that the page may use besides the services of the filters.}
        description {
            The services that the page may use besides the services of the filters.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    }
    option -all {
        type {boolean}
        value BOOL
        summary {Shows each device and goes with no filter.}
        description {
            Shows each device and goes with no filter.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -all 1 -name x -command found} {web::bluetooth::request: -all 1 goes with no filter} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the device handle, or `error` and the message.}
        description {
            The script that gets `ok` and the device handle, or `error` and the message.
        }
        example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
        error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    }
    example {web::bluetooth::request -services heart_rate -optional battery_service -command found} {}
    example {web::bluetooth::request -prefix BBC -optional e95d6100-251d-470a-a062-fa1922dfa9a8 -command found} {}
    error {web::bluetooth::request -command found} {web::bluetooth::request: give a filter (-filters, -services, -name, or -prefix) or -all 1} NONE
    error {web::bluetooth::request -all 1 -name x -command found} {web::bluetooth::request: -all 1 goes with no filter} NONE
    error {web::bluetooth::request -name x} {wrong # args: should be "web::bluetooth::request ?-filters list? ?-services list? ?-name name? ?-prefix text? ?-optional list? ?-all bool? -command script"} NONE
}
