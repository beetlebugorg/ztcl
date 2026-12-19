# The command reference: web::midi::request. The format is in
# docs/dev/reference-format.md.

command web::midi::request {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::midi::request ?-sysex BOOL? ?-software BOOL? -command SCRIPT}
    summary {Asks for the MIDI access of the page and tells a script when it is ready.}
    description {
        Calls `requestMIDIAccess` of `navigator`. The script gets `ok` and an empty string, or `error` and the message, such as `web: SecurityError` for a denied access. The other commands of `web::midi::` need the access, so a script calls `request` first. A browser shows the permission prompt only after a gesture of the user, so call the command from a script of `dom on` for a click. A browser with no Web MIDI gives the error `web::midi: this browser has no Web MIDI` at the call.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:midi` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/midi/
    option -sysex {
        type {boolean}
        value BOOL
        summary {Asks for the right to send and get system exclusive messages.}
        description {
            The default is 0.
        }
        example {web::midi::request -sysex 1 -command ready} {}
        error {web::midi::request -sysex 1} {wrong # args: should be "web::midi::request ?-sysex bool? ?-software bool? -command script"} NONE
    }
    option -software {
        type {boolean}
        value BOOL
        summary {Asks for the software synthesizers of the system.}
        description {
            The default is 0.
        }
        example {web::midi::request -command ready} {}
        error {web::midi::request -sysex 1} {wrong # args: should be "web::midi::request ?-sysex bool? ?-software bool? -command script"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and an empty string, or error and the message.}
        description {
            The script that gets ok and an empty string, or error and the message.
        }
        example {web::midi::request -command ready} {}
        error {web::midi::request -sysex 1} {wrong # args: should be "web::midi::request ?-sysex bool? ?-software bool? -command script"} NONE
    }
    example {web::midi::request -command ready} {}
    example {web::midi::request -sysex 1 -command ready} {}
    error {web::midi::request -sysex 1} {wrong # args: should be "web::midi::request ?-sysex bool? ?-software bool? -command script"} NONE
    error {web::midi::request -speed 1} {bad option "-speed": must be -command, -software, or -sysex} NONE
}
