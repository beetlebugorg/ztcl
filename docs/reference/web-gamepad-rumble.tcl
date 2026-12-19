# The command reference: web::gamepad::rumble. The format is in
# docs/dev/reference-format.md.

command web::gamepad::rumble {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::gamepad::rumble INDEX ?-duration MS? ?-strong LEVEL? ?-weak LEVEL? ?-command SCRIPT?}
    summary {Plays a dual-rumble effect on a pad.}
    description {
        Calls `playEffect` of the `vibrationActuator` of the pad with the effect `dual-rumble`. LEVEL is a number from 0 to 1 for the strong motor and the weak motor, and 1.0 by default. The duration is 200 ms by default. A pad with no motors gives the error `web::gamepad: pad INDEX has no rumble`. The script of `-command` gets `ok` and the result, or `error` and the message. With no `-command`, an error goes to the error handler of the page.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:gamepad` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/gamepad/
    argument INDEX {
        type {integer}
        summary {The index of the pad.}
    }
    option -duration {
        type {integer}
        value MS
        summary {The length of the effect, in milliseconds.}
        description {
            The length of the effect, in milliseconds.
        }
        example {web::gamepad::rumble 0 -duration 300 -strong 1.0 -weak 0.5} {}
        error {web::gamepad::rumble} {wrong # args: should be "web::gamepad::rumble index ?arg ...?"} NONE
    }
    option -strong {
        type {number}
        value LEVEL
        summary {The level of the strong motor, from 0 to 1.}
        description {
            The level of the strong motor, from 0 to 1.
        }
        example {web::gamepad::rumble 0 -duration 300 -strong 1.0 -weak 0.5} {}
        error {web::gamepad::rumble} {wrong # args: should be "web::gamepad::rumble index ?arg ...?"} NONE
    }
    option -weak {
        type {number}
        value LEVEL
        summary {The level of the weak motor, from 0 to 1.}
        description {
            The level of the weak motor, from 0 to 1.
        }
        example {web::gamepad::rumble 0 -duration 300 -strong 1.0 -weak 0.5} {}
        error {web::gamepad::rumble} {wrong # args: should be "web::gamepad::rumble index ?arg ...?"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the result, or error and the message.}
        description {
            The script that gets ok and the result, or error and the message.
        }
        example {web::gamepad::rumble 0 -duration 300 -strong 1.0 -weak 0.5} {}
        error {web::gamepad::rumble} {wrong # args: should be "web::gamepad::rumble index ?arg ...?"} NONE
    }
    example {web::gamepad::rumble 0 -duration 300 -strong 1.0 -weak 0.5} {}
    error {web::gamepad::rumble} {wrong # args: should be "web::gamepad::rumble index ?arg ...?"} NONE
    error {web::gamepad::rumble 0 -speed 1} {bad option "-speed": must be -command, -duration, -strong, or -weak} NONE
}
