# The command reference: web::bluetooth::info. The format is in
# docs/dev/reference-format.md.

command web::bluetooth::info {
    area ztcl
    since 1.0.0-beta.24
    ztcl 1.0.0-beta.24
    module web
    synopsis {web::bluetooth::info OBJ}
    summary {Gives a dict of the facts of a device, a service, or a characteristic.}
    description {
        The keys depend on the kind of the object. A device has `kind device`, `id`, `name`, and `connected`. A service has `kind service`, `uuid`, `primary`, and `device`. A characteristic has `kind characteristic`, `uuid`, `properties`, and `service`, where `properties` is the list of the names of the properties that are on, such as `read` and `notify`. An object of another kind gives an error.

        The command exists only in `ztcl-host.wasm`, after the page grants the group `web:bluetooth` with `allow`. The native `ztcl` program has no `web::` commands.
    }
    returns {A dict.}
    page web/bluetooth/
    argument OBJ {
        type {handle}
        summary {The handle of a device, a service, or a characteristic.}
    }
    example {web::bluetooth::info web2} {kind device id aBcD name {Heart Strap} connected 1}
    error {web::bluetooth::info} {wrong # args: should be "web::bluetooth::info obj"} NONE
}
