# The command reference: web::usb::open. The format is in
# docs/dev/reference-format.md.

command web::usb::open {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::open DEVICE ?-configuration N? ?-interface N? ?-in ENDPOINT? ?-out ENDPOINT? ?-packet BYTES? -command SCRIPT}
    summary {Opens a USB device, selects its configuration, and claims an interface.}
    description {
        Calls `open`, then `selectConfiguration` when the configuration is not the one selected, then `claimInterface`. With `-in` or `-out` the script gets `ok` and a channel name `webusbN`: `open` of the name with `r+` gives a channel where a read gives the bytes of `transferIn` of the endpoint IN and a write goes to `transferOut` of the endpoint OUT, in packets of the size of `-packet`. With neither option the script gets `ok` and an empty string. The numbers of the interface and of the endpoints come from the descriptors of the device. The script gets `error` and the message when a step fails.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    option -configuration {
        type {integer}
        value N
        summary {The configuration to select.}
        description {
            The default is 1.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    }
    option -interface {
        type {integer}
        value N
        summary {The interface to claim.}
        description {
            The default is 0.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    }
    option -in {
        type {integer}
        value ENDPOINT
        summary {The endpoint of the reads of the channel.}
        description {
            The endpoint of the reads of the channel.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    }
    option -out {
        type {integer}
        value ENDPOINT
        summary {The endpoint of the writes of the channel.}
        description {
            The endpoint of the writes of the channel.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    }
    option -packet {
        type {integer}
        value BYTES
        summary {The size of one read of the channel.}
        description {
            The default is 64.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the channel name, or error and the message.}
        description {
            The script that gets ok and the channel name, or error and the message.
        }
        example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
        error {web::usb::open web2 -speed 1 -command x} {bad option "-speed": must be -command, -configuration, -in, -interface, -out, or -packet} NONE
    }
    example {web::usb::open web2 -interface 1 -in 1 -out 2 -command opened} {}
    error {web::usb::open web2} {wrong # args: should be "web::usb::open device ?-configuration n? ?-interface n? ?-in endpoint? ?-out endpoint? ?-packet bytes? -command script"} NONE
    error {web::usb::open web2 -speed 1 -command x} {bad option "-speed": must be -command, -configuration, -in, -interface, -out, or -packet} NONE
}
