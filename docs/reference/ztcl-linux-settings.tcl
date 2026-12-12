# The command reference: ztcl::linux::settings. The format is in
# docs/dev/reference-format.md.

command ztcl::linux::settings {
    area ztcl
    since 1.0.0-beta.19
    capability linux
    flags {--allow linux}
    synopsis {ztcl::linux::settings SUBCOMMAND ?ARG ...?}
    summary {Reads the settings of the desktop from the Settings portal.}
    description {
        Reads a setting of the desktop, such as the color scheme or the accent color, from the portal `org.freedesktop.portal.Settings` on the session bus, on Linux. On another platform it gives the error `ztcl::linux is only on Linux` with the code `ZTCL LINUX UNAVAILABLE`.

        The examples of this page run with `--allow linux` and are errors of the arguments, which come before the connection, so they need no bus.
    }
    example {
        catch {ztcl::linux::settings read org.freedesktop.appearance} msg
        set msg
    } {wrong # args: should be "ztcl::linux::settings read ?-timeout MS? namespace key"}
    page modules/linux/
    see {ztcl::linux::dbus ztcl::linux::screenshot}
    subcommand read {
        synopsis {ztcl::linux::settings read ?-timeout MS? NAMESPACE KEY}
        summary {Gives the value of one setting of the desktop.}
        description {
            Calls `ReadOne` of the Settings portal, or `Read` on an older portal that has no `ReadOne`, and gives the value with each variant taken off. The value follows the type rules of `ztcl::linux::dbus call`: the key `color-scheme` of the namespace `org.freedesktop.appearance` gives 0 (no preference), 1 (dark), or 2 (light).

            A key that the portal does not know is an error with the code `DBUS org.freedesktop.portal.Error.NotFound`. With no portal on the bus the code is `DBUS org.freedesktop.DBus.Error.ServiceUnknown`.
        }
        returns {The value of the setting.}
        example {
            catch {ztcl::linux::settings read -timeout} msg
            set msg
        } {wrong # args: should be "ztcl::linux::settings read ?-timeout MS? namespace key"}
        option -timeout {
            value MS
            type integer
            default 5000
            summary {The longest wait, in ms, for the connection and the reply.}
            description {A read that waits longer stops with the code `DBUS TIMEOUT`.}
            example {
                catch {ztcl::linux::settings read -timeout 100 org.freedesktop.appearance} msg
                set msg
            } {wrong # args: should be "ztcl::linux::settings read ?-timeout MS? namespace key"}
            error {ztcl::linux::settings read -timeout -1 a b} {bad timeout "-1": must be from 0 to 4294967295 ms} NONE
        }
        argument NAMESPACE {
            type string
            summary {The namespace of the setting, such as `org.freedesktop.appearance`.}
        }
        argument KEY {
            type string
            summary {The key of the setting in its namespace, such as `color-scheme`.}
        }
        error {ztcl::linux::settings read a} {wrong # args: should be "ztcl::linux::settings read ?-timeout MS? namespace key"} {TCL WRONGARGS}
    }
    error {ztcl::linux::settings write} {unknown or ambiguous subcommand "write": must be read} NONE
    error {ztcl::linux::settings} {wrong # args: should be "ztcl::linux::settings subcommand ?arg ...?"} {TCL WRONGARGS}
}
