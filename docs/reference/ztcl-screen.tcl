# The command reference: ztcl::screen. The format is in
# docs/dev/reference-format.md.

command ztcl::screen {
    area ztcl
    since 1.0.0-beta.19
    capability screen
    flags {--allow screen}
    synopsis {ztcl::screen SUBCOMMAND ?ARG ...?}
    summary {Takes a picture of the screen, of one display, or of one window, and lists the displays.}
    description {
        `capture` takes one picture and gives the path of a PNG file, or the bytes of the PNG with `-data`. `displays` gives the displays of the desktop. The command exists only with the capability `screen` (`--allow screen`). The system can ask the user first: the capability is the first gate, and the consent of the system is the second.

        On Linux, the picture comes from the Screenshot portal on Wayland and with `-interactive`, and from the X11 server of `$DISPLAY` otherwise. A desktop with no portal falls back to X11. On Windows, it comes from GDI, with no `-interactive`. On macOS, it comes from ScreenCaptureKit, or CoreGraphics before macOS 14, with no `-interactive`; it needs the Screen Recording permission, else `ZTCL SCREEN DENIED`. The other platforms give `ZTCL SCREEN UNSUPPORTED` until their backends land (ztcl#2378); the page of the module has the table of the platforms.

        Each failure has a code of the list `ZTCL SCREEN`: `DENIED` when the system or the user refuses, `CANCELED` when the user closes the picker, `UNSUPPORTED` when the platform cannot do it, `TIMEOUT` after `-timeout`, `NOWINDOW` for a window that is not there or not shown, and `NODISPLAY` for an id that `displays` does not give.

        The examples of this page are errors of the arguments, which come before the system, so they need no display.
    }
    returns {The result of the subcommand.}
    page modules/screen/
    see {ztcl::linux::screenshot}
    example {
        catch {ztcl::screen capture -region {0 0 10}} msg
        set msg
    } {bad region "0 0 10": must be a list of x y width height}
    error {ztcl::screen bogus} {unknown or ambiguous subcommand "bogus": must be capture, or displays} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::screen} {wrong # args: should be "ztcl::screen subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand capture {
        synopsis {ztcl::screen capture ?-interactive? ?-display ID? ?-window ID? ?-region {x y w h}? ?-timeout MS? ?-file PATH | -data? ?-command SCRIPT?}
        summary {Takes one picture and gives the path of its PNG file, or its bytes.}
        description {With no option the picture has the whole desktop: each display, as the system gives it. The PNG has 8 bits for each of red, green, blue, and alpha. With no `-file` and no `-data`, the picture of the portal is the file that the portal wrote, and another picture goes to a new file of the temp folder of the host (`$TMPDIR`, else `/tmp`), which the script deletes when it is done.}
        returns {The path of a PNG file, or with `-data` a byte array.}
        example {
            catch {ztcl::screen capture -data -file a.png} msg
            set msg
        } {-data and -file cannot go together}
        error {ztcl::screen capture -bogus} {bad option "-bogus": must be -command, -data, -display, -file, -interactive, -region, -timeout, or -window} {TCL LOOKUP INDEX option}
        error {ztcl::screen capture -display 0 -window 5} {-display and -window cannot go together} NONE
        option -interactive {
            type flag
            summary {Lets the user pick the area or the window first.}
            description {The picker of the system shows: on Linux the dialog of the Screenshot portal. A close of the picker is the error `ZTCL SCREEN CANCELED`. The default `-timeout` is then 60,000 ms.}
            example {
                catch {ztcl::screen capture -interactive -timeout x} msg
                set msg
            } {expected integer but got "x"}
            noerrors {A flag takes no value.}
        }
        option -display {
            value ID
            type string
            summary {Takes only the display ID: an id that `ztcl::screen displays` gives.}
            description {On X11 the picture is the area of that monitor of RandR. The portal takes the whole desktop, so with the portal the option is `ZTCL SCREEN UNSUPPORTED`. An unknown id is `ZTCL SCREEN NODISPLAY`.}
            example {
                catch {ztcl::screen capture -display} msg
                set msg
            } {wrong # args: should be "ztcl::screen capture ?-interactive? ?-display ID? ?-window ID? ?-region {x y w h}? ?-timeout MS? ?-file PATH | -data? ?-command SCRIPT?"}
            noerrors {Each string is an id; an unknown one fails when the command reads the displays.}
        }
        option -window {
            value ID
            type integer
            summary {Takes only one window: the id of the system, such as the id of an X11 window.}
            description {The id is a count in decimal or with `0x` in hex. A window that is not there or not shown is `ZTCL SCREEN NOWINDOW`.}
            example {
                catch {ztcl::screen capture -window w1} msg
                set msg
            } {bad window id "w1": must be a count, such as 0x1e00007}
            error {ztcl::screen capture -window w1} {bad window id "w1": must be a count, such as 0x1e00007} {ZTCL SCREEN NOWINDOW}
        }
        option -region {
            value {{x y w h}}
            type list
            summary {Crops the picture to a part, in pixels of the picture.}
            description {The part is cut to the picture. A part with no pixel of the picture is an error.}
            example {
                catch {ztcl::screen capture -region {0 0 0 5}} msg
                set msg
            } {bad region "0 0 0 5": the width and the height must be more than 0}
            error {ztcl::screen capture -region {1 2 3}} {bad region "1 2 3": must be a list of x y width height} NONE
        }
        option -timeout {
            value MS
            type integer
            default {5000, or 60000 with -interactive}
            summary {The longest wait, in ms, for the system and the user.}
            description {A picture that takes longer stops with the code `ZTCL SCREEN TIMEOUT`.}
            example {
                catch {ztcl::screen capture -timeout -1} msg
                set msg
            } {bad timeout "-1": must be from 0 to 4294967295 ms}
            error {ztcl::screen capture -timeout -5} {bad timeout "-5": must be from 0 to 4294967295 ms} NONE
        }
        option -file {
            value PATH
            type path
            summary {Writes the PNG to PATH, through `file` and its root folder.}
            description {The option needs the capability `file` too, and PATH stays inside the root folder of the interpreter.}
            example {
                catch {ztcl::screen capture -file a.png} msg
                set msg
            } {-file needs the capability file}
            error {ztcl::screen capture -file a.png} {-file needs the capability file} {ZTCL SCREEN CAPABILITY file}
        }
        option -command {
            value SCRIPT
            type script
            summary {Gives at once, and runs SCRIPT later with the result.}
            description {The event loop runs SCRIPT with one more word: the dict `result VALUE`, where VALUE is what `capture` gives with no `-command`, or the dict `error MESSAGE code CODE`. It needs the event loop: the capability `event`. On the web, and on iOS and Android, a picture waits for the user, so `capture` needs `-command` there; on the web the result is the bytes of the PNG when there is no `-file`. On Linux and Windows the picture comes first, then the script runs in the event loop. `-timeout` is the deadline of the result.}
            example {
                catch {ztcl::screen capture -command} msg
                set msg
            } {wrong # args: should be "ztcl::screen capture ?-interactive? ?-display ID? ?-window ID? ?-region {x y w h}? ?-timeout MS? ?-file PATH | -data? ?-command SCRIPT?"}
            noerrors {Each string is a script; an error of the script goes to `bgerror`.}
        }
        option -data {
            type flag
            summary {Gives the bytes of the PNG, and writes no file.}
            description {The result is a byte array, which a script writes to a channel with `-translation binary`.}
            example {
                catch {ztcl::screen capture -data -file x.png} msg
                set msg
            } {-data and -file cannot go together}
            noerrors {A flag takes no value.}
        }
    }

    subcommand displays {
        synopsis {ztcl::screen displays ?-timeout MS?}
        summary {Gives the displays of the desktop: a list of dicts.}
        description {Each dict has the keys `id`, `x`, `y`, `width`, `height`, `scale`, and `primary`, in pixels of the desktop. On X11 the displays are the monitors of RandR 1.5, else the screen. On Wayland the list comes from Xwayland, so it needs `$DISPLAY`.}
        returns {A list of dicts.}
        example {
            catch {ztcl::screen displays -x} msg
            set msg
        } {bad option "-x": must be -timeout}
        error {ztcl::screen displays -timeout} {wrong # args: should be "ztcl::screen displays ?-timeout MS?"} {TCL WRONGARGS}
        option -timeout {
            type {integer}
            summary {Sets the deadline of the result in milliseconds.}
        }
    }
}
