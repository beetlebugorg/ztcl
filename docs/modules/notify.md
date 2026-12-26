# Module `ztcl::notify`

`ztcl::notify` shows a notification of the system: a title, and an optional subtitle and body.

```tcl
ztcl::notify "Build done" -subtitle ztcl -body "All 312 tests pass."
```

The command is not a package: it exists when the embedder turns on the capability `notify`, and it is absent otherwise. A child interp has it only when its parent has it.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::notify)
[//]: # (end commands)

## Try it

The browser page cannot show a notification of the system, so the commands of this helper do not run in the page. The helper builds the command and checks the lengths of the texts from the table above.

<!-- helper: Make a notification | Type a title, a subtitle, and a body, and see the ztcl::notify command. -->
```tcl
# shell: none
# height: 200
helper::form
helper::row Title [ttk::entry .f.t -textvariable title]
helper::row Subtitle [ttk::entry .f.s -textvariable sub]
helper::row Body [ttk::entry .f.b -textvariable body]
helper::footer 2 0
set title "Build done"
set sub ztcl
set body "All 312 tests pass."
# The length of a text in UTF-8.
proc bytes {s} {
    set n 0
    foreach c [split $s ""] {
        scan $c %c u
        incr n [expr {$u < 0x80 ? 1 : $u < 0x800 ? 2 : $u < 0x10000 ? 3 : 4}]
    }
    return $n
}
proc build {} {
    set cmd [list ztcl::notify $::title]
    if {$::sub ne ""} { lappend cmd -subtitle $::sub }
    if {$::body ne ""} { lappend cmd -body $::body }
    set helper::cmd $cmd
    set n(title) [bytes $::title]
    set n(subtitle) [bytes $::sub]
    set n(body) [bytes $::body]
    if {$n(title) == 0} { return [helper::result 0 "ZTCL NOTIFY TEXT: a notification needs a title"] }
    foreach {part max} {title 256 subtitle 256 body 4096} {
        if {$n($part) > $max} { return [helper::result 0 "ZTCL NOTIFY LENGTH: the $part of a notification has more than $max bytes"] }
    }
    helper::result 1 "Bytes: title $n(title), subtitle $n(subtitle), body $n(body). It needs the capability notify."
}
helper::watch build title sub body
```

## The notifier

The notifier is the first of these that exists:

1. `Interp.hosts.notify` of the embedder. It gets each notification (`notify.Note`: the title, the subtitle, and the body) and gives false on a failure. An app in a macOS app bundle shows it with `UNUserNotificationCenter`, and the tests record the calls.
2. The system notifier of the platform.

| Platform | System notifier |
|---|---|
| macOS | `/usr/bin/osascript` with `display notification`. The notification shows under the name of Script Editor. A program in an app bundle uses `hosts.notify` to show it under the name of the app. |
| Windows | A toast of the notification center, through `Windows.UI.Notifications` of WinRT: a `ToastGeneric` toast with the title, the subtitle, and the body as its texts. The toast shows under the name `ztcl`. An unpackaged program needs an app user model ID for a toast, so the first notification writes the key `HKCU\Software\Classes\AppUserModelId\ztcl.ztcl` with its `DisplayName`, and a program in a package or a ztk app can give `hosts.notify`. |
| Linux | `Notify` of `org.freedesktop.Notifications` on the D-Bus session bus (the Desktop Notifications Specification), under the name `ztcl`, with the time of the server. The service has no subtitle, so the subtitle is the first line of the body. A server with the capability `body-markup` reads the body as markup, so `&`, `<`, and `>` go to it as `&amp;`, `&lt;`, and `&gt;`. The bus is `DBUS_SESSION_BUS_ADDRESS`, else `$XDG_RUNTIME_DIR/bus`, and each call waits at most 5 seconds. With no bus or no service, the command gives `ZTCL NOTIFY UNAVAILABLE`. |
| WASI, the web | The command needs a host. |

On macOS the texts go to a fixed script as its arguments:

```applescript
on run argv
display notification (item 2 of argv) with title (item 1 of argv) subtitle (item 3 of argv)
end run
```

So no text of the caller is AppleScript code. The standard input, output, and error of `osascript` are `/dev/null`, and the command waits for its exit status.

## Errors

| `-errorcode` | Message |
|---|---|
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::notify title ?-subtitle text? ?-body text?"` |
| `NONE` | `bad option "-icon": must be -body or -subtitle` |
| `ZTCL NOTIFY TEXT` | `a notification needs a title` |
| `ZTCL NOTIFY TEXT` | `the body of a notification has a NUL byte` (and for the title and the subtitle) |
| `ZTCL NOTIFY TEXT` | `the title of a notification is not UTF-8` (and for the subtitle and the body) |
| `ZTCL NOTIFY LENGTH` | `the title of a notification has more than 256 bytes`, and `... more than 4096 bytes` for the body |
| `ZTCL NOTIFY FAILED` | `the system did not show the notification`: the host gave false, `osascript` ended with a status other than 0, a call of WinRT for the toast failed, or the service of freedesktop gave an error |
| `ZTCL NOTIFY UNAVAILABLE` | `no notification service of freedesktop: no service on the session bus` (or `no D-Bus session bus`) on Linux, and `ztcl::notify is not available on this platform yet` elsewhere: no host, and no system notifier |

```tcl
if {[catch {ztcl::notify Done -body "Saved."} msg]} {
    puts "no notification: $msg ($::errorCode)"
}
```

## Security

- The capability shows text of the script in the user interface of the system, outside the windows of the program. A script can show a notification that looks like one of another app, so give `notify` only to a script that you trust with that.
- The texts never become code: `osascript` gets them as arguments of a fixed script.
- The command does not limit how often it shows a notification. The system can limit it, and an embedder can limit it in `hosts.notify`.
