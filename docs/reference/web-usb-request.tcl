# The command reference: web::usb::request. The format is in
# docs/dev/reference-format.md.

command web::usb::request {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::usb::request ?-filters LIST? ?-vendor ID? ?-product ID? ?-class CODE? -command SCRIPT}
    summary {Shows the device chooser of the browser and gives the device to a script.}
    description {
        Calls `requestDevice` of `navigator.usb`. `-vendor`, `-product`, and `-class` make one more filter, and `-filters` is a list of filters of the API, each a dict such as `vendorId 11914`. The script gets `ok` and the handle of the device, or `error` and the message, such as `web: NotFoundError: No device selected.`

        A browser shows the chooser only after a gesture of the user, so call the command from a script of `dom on` for a click.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:usb` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {An empty string.}
    page web/usb/
    option -filters {
        type {list}
        value LIST
        summary {A list of filters of the API, each a dict.}
        description {
            A list of filters of the API, each a dict.
        }
        example {web::usb::request -vendor 0x2e8a -command got} {}
        error {web::usb::request -vendor 0x2e8a} {wrong # args: should be "web::usb::request ?-filters list? ?-vendor id? ?-product id? ?-class code? -command script"} NONE
    }
    option -vendor {
        type {integer}
        value ID
        summary {The vendor id of a filter.}
        description {
            The vendor id of a filter.
        }
        example {web::usb::request -vendor 0x2e8a -command got} {}
        error {web::usb::request -vendor 0x2e8a} {wrong # args: should be "web::usb::request ?-filters list? ?-vendor id? ?-product id? ?-class code? -command script"} NONE
    }
    option -product {
        type {integer}
        value ID
        summary {The product id of a filter.}
        description {
            The product id of a filter.
        }
        example {web::usb::request -vendor 0x2e8a -command got} {}
        error {web::usb::request -vendor 0x2e8a} {wrong # args: should be "web::usb::request ?-filters list? ?-vendor id? ?-product id? ?-class code? -command script"} NONE
    }
    option -class {
        type {integer}
        value CODE
        summary {The device class of a filter.}
        description {
            The device class of a filter.
        }
        example {web::usb::request -vendor 0x2e8a -command got} {}
        error {web::usb::request -vendor 0x2e8a} {wrong # args: should be "web::usb::request ?-filters list? ?-vendor id? ?-product id? ?-class code? -command script"} NONE
    }
    option -command {
        type {script}
        value SCRIPT
        summary {The script that gets ok and the device handle, or error and the message.}
        description {
            The script that gets ok and the device handle, or error and the message.
        }
        example {web::usb::request -vendor 0x2e8a -command got} {}
        error {web::usb::request -speed 1 -command got} {bad option "-speed": must be -class, -command, -filters, -product, or -vendor} NONE
    }
    example {web::usb::request -vendor 0x2e8a -command got} {}
    error {web::usb::request -vendor 0x2e8a} {wrong # args: should be "web::usb::request ?-filters list? ?-vendor id? ?-product id? ?-class code? -command script"} NONE
    error {web::usb::request -speed 1 -command got} {bad option "-speed": must be -class, -command, -filters, -product, or -vendor} NONE
}
