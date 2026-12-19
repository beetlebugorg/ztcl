# The command reference: web::usb::transmit. The format is in
# docs/dev/reference-format.md.

command web::usb::transmit {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::transmit DEVICE ENDPOINT BYTES ?-command SCRIPT?}
    summary {Does one transfer to an endpoint of a device.}
    description {
        Calls `transferOut` of the device. The script gets `ok` and the count of bytes that the device took, or `error` and the message. A transfer with a status other than `ok` gives `error` and the text `web::usb: the transfer gave the status "STATUS"`. With no `-command`, an error goes to the error handler of the page.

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
    argument BYTES {
        type {bytes}
        summary {The data, a byte array.}
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the count of bytes, or error and the message.}
        description {
            The script that gets ok and the count of bytes, or error and the message.
        }
        example {web::usb::transmit web2 2 [binary format c3 {1 2 3}]} {}
        error {web::usb::transmit web2 2} {wrong # args: should be "web::usb::transmit dev endpoint bytes ?arg ...?"} NONE
    }
    example {web::usb::transmit web2 2 [binary format c3 {1 2 3}]} {}
    error {web::usb::transmit web2 2} {wrong # args: should be "web::usb::transmit dev endpoint bytes ?arg ...?"} NONE
    error {web::usb::transmit web2 2 x -speed 1} {bad option "-speed": must be -command} NONE
}
