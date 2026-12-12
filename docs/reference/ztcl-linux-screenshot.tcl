# The command reference: ztcl::linux::screenshot. The format is in
# docs/dev/reference-format.md.

command ztcl::linux::screenshot {
    area ztcl
    since 1.0.0-beta.19
    capability linux
    flags {--allow linux}
    synopsis {ztcl::linux::screenshot ?-interactive? ?-parent HANDLE? ?-timeout MS?}
    summary {Takes a screenshot through the Screenshot portal and gives the path of the image.}
    description {
        Asks the portal `org.freedesktop.portal.Screenshot` of the session bus for a screenshot, on Linux. The desktop can ask the user first. The portal answers with a request object, and the command waits for the `Response` signal of that object, which has the URI of the image. The result is the path of the file of that URI.

        When the user cancels, the error has the code `DBUS CANCELED`. Another failure of the portal has the code `DBUS FAILED`. A desktop with no Screenshot portal gives the code `DBUS NOSERVICE`. `ztcl::screen capture` is the command of each platform. On another platform the command gives the error `ztcl::linux is only on Linux` with the code `ZTCL LINUX UNAVAILABLE`.

        The examples of this page run with `--allow linux` and are errors of the arguments, which come before the connection, so they need no bus.
    }
    returns {The path of the image.}
    example {
        catch {ztcl::linux::screenshot -window} msg
        set msg
    } {bad option "-window": must be -interactive, -parent, or -timeout}
    page modules/linux/
    see {ztcl::linux::dbus ztcl::linux::settings}
    option -interactive {
        type flag
        summary {Lets the user choose the area of the screenshot.}
        description {The portal shows its dialog, where the user picks a window or an area before the screenshot.}
        example {
            catch {ztcl::linux::screenshot -interactive -timeout x} msg
            set msg
        } {expected integer but got "x"}
        noerrors {A flag takes no value.}
    }
    option -parent {
        value HANDLE
        type string
        default {an empty string}
        summary {The window that the dialog of the portal goes over.}
        description {The handle of a window in the form of the portals, such as `x11:1a00004` or `wayland:HANDLE`. ztk gives it for a dialog over one of its windows.}
        example {
            catch {ztcl::linux::screenshot -parent} msg
            set msg
        } {wrong # args: should be "ztcl::linux::screenshot ?-interactive? ?-parent HANDLE? ?-timeout MS?"}
        noerrors {Each string is a handle; the portal ignores one that it does not know.}
    }
    option -timeout {
        value MS
        type integer
        default 5000
        summary {The longest wait, in ms, for the connection, the reply, and the Response of the portal.}
        description {A screenshot that the user leaves open for longer stops with the code `DBUS TIMEOUT`.}
        example {
            catch {ztcl::linux::screenshot -timeout -1} msg
            set msg
        } {bad timeout "-1": must be from 0 to 4294967295 ms}
        error {ztcl::linux::screenshot -timeout -5} {bad timeout "-5": must be from 0 to 4294967295 ms} NONE
    }
    error {ztcl::linux::screenshot -window} {bad option "-window": must be -interactive, -parent, or -timeout} NONE
}
