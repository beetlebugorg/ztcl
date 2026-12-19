# The command reference: web::hid::request. The format is in
# docs/dev/reference-format.md.

command web::hid::request {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::hid::request ?-filters LIST? ?-vendor ID? ?-product ID? ?-page N? ?-usage N? -command SCRIPT}
    summary {Shows the device chooser of the browser and gives the devices to a script.}
    description {
        Calls `requestDevice` of `navigator.hid`. `-vendor`, `-product`, `-page`, and `-usage` make one more filter, and `-filters` is a list of filters of the API, each a dict such as `vendorId 1133`. `-page` and `-usage` pick the devices by the usage of their top collection, such as `-page 1 -usage 5` for game pads. A vendor page, from `0xff00`, is the usual page of a custom firmware. The script gets `ok` and a list of handles of devices, or `error` and the message. The list is empty when the user picks no device.

        A browser shows the chooser only after a gesture of the user, so call the command from a script of `dom on` for a click.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:hid` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/hid/
    option -filters {
        type {list}
        value LIST
        summary {A list of filters of the API, each a dict.}
        description {
            A list of filters of the API, each a dict.
        }
        example {web::hid::request -page 0xff00 -command got} {}
        error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    }
    option -vendor {
        type {integer}
        value ID
        summary {The vendor id of a filter.}
        description {
            The vendor id of a filter.
        }
        example {web::hid::request -vendor 0x046d -product 0xc52b -command got} {}
        error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    }
    option -product {
        type {integer}
        value ID
        summary {The product id of a filter.}
        description {
            The product id of a filter.
        }
        example {web::hid::request -vendor 0x046d -product 0xc52b -command got} {}
        error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    }
    option -page {
        type {integer}
        value N
        summary {The usage page of a filter.}
        description {
            The usage page of a filter.
        }
        example {web::hid::request -page 0xff00 -command got} {}
        error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    }
    option -usage {
        type {integer}
        value N
        summary {The usage of a filter.}
        description {
            The usage of a filter.
        }
        example {web::hid::request -page 0xff00 -command got} {}
        error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets `ok` and the list of devices, or `error` and the message.}
        description {
            The script that gets `ok` and the list of devices, or `error` and the message.
        }
        example {web::hid::request -page 0xff00 -command got} {}
        error {web::hid::request -speed 1 -command got} {bad option "-speed": must be -command, -filters, -page, -product, -usage, or -vendor} NONE
    }
    example {web::hid::request -page 0xff00 -command got} {}
    example {web::hid::request -vendor 0x046d -product 0xc52b -command got} {}
    error {web::hid::request -page 1} {wrong # args: should be "web::hid::request ?-filters list? ?-vendor id? ?-product id? ?-page n? ?-usage n? -command script"} NONE
    error {web::hid::request -speed 1 -command got} {bad option "-speed": must be -command, -filters, -page, -product, -usage, or -vendor} NONE
}
