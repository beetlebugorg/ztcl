# Module `ztcl::linux`

The commands `ztcl::linux::*` reach the desktop of Linux over D-Bus, with no window: `ztcl::linux::dbus call` calls one method of a service, `ztcl::linux::settings read` reads a setting of the desktop from the Settings portal, and `ztcl::linux::screenshot` takes a screenshot through the Screenshot portal.

`ztcl::linux::dbus call` calls a method of a service on the D-Bus session bus of the user, or on the system bus, on Linux. The client of ztcl speaks the wire format of the D-Bus specification on the Unix socket of the bus, with no library of the host.

```tcl
# The color scheme of the desktop: 0 no preference, 1 dark, 2 light.
ztcl::linux::dbus call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
    org.freedesktop.portal.Settings ReadOne -signature ss \
    org.freedesktop.appearance color-scheme
```

The command is not a package: it exists when the embedder turns on the capability `linux` (`--allow linux` of the `ztcl` program), and it is absent otherwise. A child interp has it only when its parent has it. A call reaches each service of the session bus, so an embedder gives `linux` only to a script that it trusts with them.

The values of the reply come back as a list. An integer and a double are numbers, an array is a list, a dict such as `a{sv}` is a dict, a struct is a list, and a variant is a list of its signature and its value. An error reply is a Tcl error with the code `DBUS NAME`. A call waits at most 5,000 ms by default (`-timeout MS`).

## The portals

`ztcl::linux::settings read NAMESPACE KEY` gives the value of a setting, with each variant of the reply taken off:

```tcl
# 0 no preference, 1 dark, 2 light.
ztcl::linux::settings read org.freedesktop.appearance color-scheme
```

`ztcl::linux::screenshot` gives the path of the image. The portal answers a call at once with a request object, and gives the result later in the `Response` signal of that object; the command waits for that signal up to its `-timeout`. With `-interactive` the user picks the area first, and `-parent HANDLE` puts the dialog over a window. A cancel by the user is an error with the code `DBUS CANCELED`.

```tcl
set png [ztcl::linux::screenshot -interactive -timeout 60000]
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::linux::dbus)
[//]: # (end commands)

[//]: # (commands ztcl::linux::settings)

| Command | Description |
|---|---|
| [`ztcl::linux::settings read ?-timeout MS? NAMESPACE KEY`](https://beetlebug.org/ztcl/reference/ztcl-linux-settings/read/) | Gives the value of one setting of the desktop. |

[//]: # (end commands)

[//]: # (commands ztcl::linux::screenshot)

| Command | Description |
|---|---|
| [`ztcl::linux::screenshot ?-interactive? ?-parent HANDLE? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-linux-screenshot/) | Takes a screenshot through the Screenshot portal and gives the path of the image. |

[//]: # (end commands)
