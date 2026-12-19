# The command reference: web::usb::info. The format is in
# docs/dev/reference-format.md.

command web::usb::info {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::info DEVICE}
    summary {Gives a dict of the facts of a device.}
    description {
        The dict has the keys `vendor`, `product`, `manufacturer`, `name`, `serial`, `class`, `opened`, and `configuration`. `vendor` and `product` are the numeric ids, and `configuration` is the number of the selected configuration, or an empty string when none is selected.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A dict.}
    page web/usb/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    example {web::usb::info web2} {vendor 11914 product 10 manufacturer {Raspberry Pi} name {Pico} serial E660 class 2 opened 0 configuration {}}
    error {web::usb::info} {wrong # args: should be "web::usb::info dev"} NONE
}
