# Module `ztcl::appdata`

`ztcl::appdata` gives the data folder of an app for the user: the folder where a program keeps the data of that user. It needs the capability `file`, as `file home` does, and no `env` capability. It reads the variables of the process itself, and it does not make the array `env` visible to the script.

> [!NOTE]
> `ztcl::appdata` gives a folder of the system on Linux, macOS, and Windows. On another system, host mode gives `TCL VALUE PATH HOMELESS`.

<!-- run: --root . --allow file,channels -->
```tcl
puts [ztcl::appdata cardbox]
```

```text
/.local/share/cardbox
```

## The folder

With a root folder (`--root DIR`, or `fsroot.setRoot` in Zig), the folder is `/.local/share/NAME` inside the root, the same on each system. `file home` gives `/` there.

In host mode (`fsroot.setHost` in Zig, or no `--root` in the `ztcl` program), the folder follows the system:

| System | The folder of `NAME` |
|---|---|
| Linux | `$XDG_DATA_HOME/NAME` when `XDG_DATA_HOME` is set and not empty, else `$HOME/.local/share/NAME` |
| macOS | `$HOME/Library/Application Support/NAME` |
| Windows | `%APPDATA%\NAME` when `APPDATA` is set and not empty, else `$HOME\AppData\Roaming\NAME` |

An empty variable counts as absent. With no `HOME` (and no `APPDATA` on Windows), the command gives `TCL VALUE PATH HOMELESS`, as `file home` does.

WebAssembly and WASI have only the folder in a root folder, `/.local/share/NAME`: host mode there has no environment of the process.

## Commands

[//]: # (commands ztcl::appdata)

| Command | Description |
|---|---|
| [`ztcl::appdata NAME`](https://beetlebug.org/ztcl/reference/ztcl-appdata/) | Gives the data folder of an app for the user, with no env capability. |

[//]: # (end commands)

## Errors

| Error code | Message | Cause |
|---|---|---|
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::appdata name"` | The command got no name, or more than one. |
| `TCL VALUE PATH NAME` | `bad name "NAME": must be one path element` | `NAME` is empty, is `.` or `..`, or has a slash. |
| `TCL VALUE PATH HOMELESS` | `couldn't find HOME environment variable to expand path` | Host mode has no `HOME` (and no `APPDATA` on Windows). |

<!-- run: --root . --allow file,channels -->
```tcl
puts [catch {ztcl::appdata a/b} m o]
puts $m
puts [dict get $o -errorcode]
```

```text
1
bad name "a/b": must be one path element
TCL VALUE PATH NAME
```
