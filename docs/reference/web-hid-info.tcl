# The command reference: web::hid::info. The format is in
# docs/dev/reference-format.md.

command web::hid::info {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::info DEVICE}
    summary {Gives a dict of the facts of a device.}
    description {
        The dict has the keys `vendor`, `product`, `name`, and `opened`. `vendor` and `product` are the numeric ids, `name` is the product name, and `opened` is 1 or 0.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A dict.}
    page web/hid/
    argument DEVICE {
        type {handle}
        summary {The handle of a device, such as web2.}
    }
    example {web::hid::info web2} {vendor 1133 product 49948 name {Macro Pad} opened 0}
    error {web::hid::info} {wrong # args: should be "web::hid::info dev"} NONE
}
