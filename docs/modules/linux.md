# Module `ztcl::linux`

`ztcl::linux::dbus call` calls a method of a service on the D-Bus session bus of the user, or on the system bus, on Linux. The client of ztcl speaks the wire format of the D-Bus specification on the Unix socket of the bus, with no library of the host.

```tcl
# The color scheme of the desktop: 0 no preference, 1 dark, 2 light.
ztcl::linux::dbus call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
    org.freedesktop.portal.Settings ReadOne -signature ss \
    org.freedesktop.appearance color-scheme
```

The command is not a package: it exists when the embedder turns on the capability `linux` (`--allow linux` of the `ztcl` program), and it is absent otherwise. A child interp has it only when its parent has it. A call reaches each service of the session bus, so an embedder gives `linux` only to a script that it trusts with them.

The values of the reply come back as a list. An integer and a double are numbers, an array is a list, a dict such as `a{sv}` is a dict, a struct is a list, and a variant is a list of its signature and its value. An error reply is a Tcl error with the code `DBUS NAME`. A call waits at most 5,000 ms by default (`-timeout MS`).

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::linux::dbus)

| Command | Description |
|---|---|
| [`ztcl::linux::dbus call ?-system? ?-timeout MS? DEST PATH INTERFACE METHOD ?-signature SIG? ?ARG ...?`](https://beetlebug.org/ztcl/reference/ztcl-linux-dbus/call/) | Calls one method and gives the values of its reply. |

[//]: # (end commands)
