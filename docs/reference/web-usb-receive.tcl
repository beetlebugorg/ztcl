# The command reference: web::usb::receive. The format is in
# docs/dev/reference-format.md.

command web::usb::receive {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::receive DEVICE ENDPOINT LENGTH -command SCRIPT}
    summary {Does one transfer from an endpoint of a device.}
    description {
        Calls `transferIn` of the device. The script gets `ok` and the bytes, or `error` and the message. A transfer with a status other than `ok` gives `error` and the text `web::usb: the transfer gave the status "STATUS"`.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    argument ENDPOINT {
        type {integer}
        summary {The number of the endpoint.}
    }
    argument LENGTH {
        type {integer}
        summary {The most bytes to get.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the bytes, or `error` and the message.}
        description {
            The script that gets `ok` and the bytes, or `error` and the message.
        }
        example {web::usb::receive web2 1 64 -command {apply {{status bytes} {puts [binary encode hex $bytes]}}}} {}
        error {web::usb::receive web2 1} {wrong # args: should be "web::usb::receive dev endpoint length ?arg ...?"} NONE
    }
    example {web::usb::receive web2 1 64 -command {apply {{status bytes} {puts [binary encode hex $bytes]}}}} {}
    error {web::usb::receive web2 1} {wrong # args: should be "web::usb::receive dev endpoint length ?arg ...?"} NONE
    error {web::usb::receive web2 1 64 -speed 1} {bad option "-speed": must be -command} NONE
}
