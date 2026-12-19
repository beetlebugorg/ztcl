# The command reference: web::bluetooth::notify. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::notify {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::notify CHARACTERISTIC SCRIPT ?-command SCRIPT?}
    summary {Runs a script for each new value of a characteristic.}
    description {
        Calls `startNotifications` of the characteristic and runs the first SCRIPT for each event `characteristicvaluechanged`, with the bytes of the value as one more word. An empty first SCRIPT ends the notifications: the command calls `stopNotifications`. The second SCRIPT, of `-command`, gets `ok` and an empty string, or `error` and the message, when the call ends. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/bluetooth/
    argument CHARACTERISTIC {
        type {handle}
        summary {The handle of a characteristic.}
    }
    argument SCRIPT {
        type {script}
        summary {The script for each value, or an empty string to end it.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and an empty string, or error and the message.}
        description {
            The script that gets ok and an empty string, or error and the message.
        }
        example {web::bluetooth::notify web4 {apply {{bytes} {puts [binary encode hex $bytes]}}}} {}
        error {web::bluetooth::notify web4} {wrong # args: should be "web::bluetooth::notify char script ?arg ...?"} NONE
    }
    example {web::bluetooth::notify web4 {apply {{bytes} {puts [binary encode hex $bytes]}}}} {}
    example {web::bluetooth::notify web4 {}} {}
    error {web::bluetooth::notify web4} {wrong # args: should be "web::bluetooth::notify char script ?arg ...?"} NONE
    error {web::bluetooth::notify web4 {} -speed 1} {bad option "-speed": must be -command} NONE
}
