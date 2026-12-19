# The command reference: web::usb::control. The format is in
# docs/dev/reference-format.md.

command web::usb::control {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::control DEVICE -direction in|out -type standard|class|vendor -recipient device|interface|endpoint|other -request N -value N -index N ?-length N? ?-data BYTES? -command SCRIPT}
    summary {Does a control transfer to a device.}
    description {
        With `-direction in` the command calls `controlTransferIn` and needs `-command`: the script gets `ok` and the bytes, up to `-length`. With `-direction out` it calls `controlTransferOut` with `-data`, and the script gets `ok` and the count of bytes. The defaults are the direction `in`, the type `vendor`, the recipient `device`, the numbers 0, and the length 64. A transfer with a status other than `ok` gives `error` and the text `web::usb: the transfer gave the status "STATUS"`. A bad direction gives an error.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    option -direction {
        type {in|out}
        value DIR
        summary {The direction of the transfer.}
        description {
            The direction of the transfer.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -type {
        type {standard|class|vendor}
        value TYPE
        summary {The type of the request.}
        description {
            The type of the request.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -recipient {
        type {device|interface|endpoint|other}
        value RECIPIENT
        summary {The recipient of the request.}
        description {
            The recipient of the request.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -request {
        type {integer}
        value N
        summary {The number of the request.}
        description {
            The number of the request.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -value {
        type {integer}
        value N
        summary {The value of the setup packet.}
        description {
            The value of the setup packet.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -index {
        type {integer}
        value N
        summary {The index of the setup packet.}
        description {
            The index of the setup packet.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -length {
        type {integer}
        value N
        summary {The most bytes to get for an `in` transfer.}
        description {
            The most bytes to get for an `in` transfer.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -data {
        type {bytes}
        value BYTES
        summary {The data of an `out` transfer, a byte array.}
        description {
            The data of an `out` transfer, a byte array.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the bytes or the count, or error and the message.}
        description {
            The script that gets ok and the bytes or the count, or error and the message.
        }
        example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
        error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    }
    example {web::usb::control web2 -direction in -type vendor -recipient device -request 2 -value 0 -index 0 -length 4 -command got} {}
    example {web::usb::control web2 -direction out -type vendor -recipient device -request 1 -value 0x0100 -index 0} {}
    error {web::usb::control web2 -direction up -command got} {bad direction "up": must be in or out} NONE
    error {web::usb::control web2 -direction in} {wrong # args: should be "web::usb::control device -direction in|out -type standard|class|vendor -recipient device|interface|endpoint|other -request n -value n -index n ?-length n? ?-data bytes? -command script"} NONE
    error {web::usb::control web2 -speed 1} {bad option "-speed": must be -command, -data, -direction, -index, -length, -recipient, -request, -type, or -value} NONE
}
