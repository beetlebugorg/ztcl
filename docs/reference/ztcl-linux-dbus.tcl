# The command reference: ztcl::linux::dbus. The format is in
# docs/dev/reference-format.md.

command ztcl::linux::dbus {
    area ztcl
    since 1.0.0-beta.19
    capability linux
    flags {--allow linux}
    synopsis {ztcl::linux::dbus SUBCOMMAND ?ARG ...?}
    summary {Calls the services of the D-Bus buses of a Linux desktop.}
    description {
        Calls a method of a service on the session bus of the user or on the system bus, on Linux, with no library of the host: the client of ztcl speaks the wire format of the D-Bus specification on the Unix socket of the bus. On another platform each call gives the error `ztcl::linux is only on Linux` with the code `ZTCL LINUX UNAVAILABLE`.

        The command is not a package: it exists when the embedder turns on the capability `linux`, and a child interp has it only when its parent has it. A call reaches each service of the session bus, such as the desktop portals, the secret service, and the settings of the desktop, so an embedder gives `linux` only to a script that it trusts with them.

        The examples of this page run with `--allow linux` and are errors of the arguments, which come before the connection, so they need no bus.
    }
    example {
        catch {ztcl::linux::dbus call org.example.App / org.example.App Ping -signature s} msg
        set msg
    } {the D-Bus signature "s" needs more values}
    page modules/linux/
    see {ztcl::notify}
    subcommand call {
        synopsis {ztcl::linux::dbus call ?-system? ?-timeout MS? DEST PATH INTERFACE METHOD ?-signature SIG? ?ARG ...?}
        summary {Calls one method and gives the values of its reply.}
        description {
            Connects to the bus, sends the method call METHOD of INTERFACE to the object PATH of the service DEST, and waits for the reply. The values of the reply come back as a list, one element for each value of the reply. Each call has its own connection, which it closes at the end.

            The arguments ARG are the values of the D-Bus signature SIG, one ARG for each complete type of it. The types map to Tcl values with these rules: an integer and a double are numbers, `b` is 0 or 1, `s`, `o`, and `g` are strings, an array is a list, an array of dict entries such as `a{sv}` is a dict, a struct is a list, and a variant `v` is a list of its signature and its value. A reply follows the same rules, so a variant of a string comes back as `{s TEXT}`.

            The session bus is `Interp.dbus_session` when the embedder gives one, else `DBUS_SESSION_BUS_ADDRESS` of the environment of the host, else `$XDG_RUNTIME_DIR/bus`. The system bus is `/run/dbus/system_bus_socket`.

            An error reply of the service is an error with the code `DBUS NAME`, where NAME is the name of the D-Bus error, and the first string of the reply as its message. The other errors of the bus have the codes `DBUS NOBUS` (no bus at the address), `DBUS AUTH` (the bus refused the user), `DBUS TIMEOUT`, `DBUS CLOSED`, `DBUS MESSAGE` (a bad message or one longer than 64 MiB), and `DBUS IO`.
        }
        returns {The list of the values of the reply.}
        example {
            catch {ztcl::linux::dbus call org.example.App / org.example.App Add -signature ii 1} msg
            set msg
        } {the D-Bus signature "ii" needs more values}
        option -system {
            type flag
            summary {Calls a service of the system bus.}
            description {The bus of the system, at `/run/dbus/system_bus_socket`, in place of the session bus of the user.}
            example {
                catch {ztcl::linux::dbus call -system org.freedesktop.DBus / org.freedesktop.DBus Ping -signature {} x} msg
                set msg
            } {the D-Bus signature "" has too many values}
            noerrors {A flag takes no value.}
        }
        option -timeout {
            value MS
            type integer
            default 5000
            summary {The longest wait, in ms, for the connection and the reply.}
            description {A call that waits longer stops with the code `DBUS TIMEOUT`. The wait uses no compute units.}
            example {
                catch {ztcl::linux::dbus call -timeout 100 a / b c -signature y} msg
                set msg
            } {the D-Bus signature "y" needs more values}
            error {ztcl::linux::dbus call -timeout -1 a / b c} {bad timeout "-1": must be from 0 to 4294967295 ms} NONE
        }
        option -signature {
            value SIG
            type string
            default {an empty string}
            summary {The D-Bus signature of the arguments ARG.}
            description {It comes after METHOD. A signature that is not valid, or a count of ARG that does not match it, is an error before the connection.}
            example {
                catch {ztcl::linux::dbus call a / b c -signature a{sv} {k {s v}} extra} msg
                set msg
            } {the D-Bus signature "a{sv}" has too many values}
            error {ztcl::linux::dbus call a / b c -signature (i 1} {bad D-Bus signature "(i"} NONE
        }
        argument DEST {
            type string
            summary {The bus name of the service, such as `org.freedesktop.portal.Desktop`.}
        }
        argument PATH {
            type string
            summary {The object path, such as `/org/freedesktop/portal/desktop`.}
        }
        argument INTERFACE {
            type string
            summary {The interface of the method.}
        }
        argument METHOD {
            type string
            summary {The name of the method.}
        }
        error {ztcl::linux::dbus call a b c} {wrong # args: should be "ztcl::linux::dbus call ?-system? ?-timeout MS? dest path interface method ?-signature SIG? ?arg ...?"} {TCL WRONGARGS}
    }
    error {ztcl::linux::dbus send} {unknown or ambiguous subcommand "send": must be call} NONE
    error {ztcl::linux::dbus} {wrong # args: should be "ztcl::linux::dbus subcommand ?arg ...?"} {TCL WRONGARGS}
}
