# Module `ztcl::file`

`ztcl::file` writes the data of a file to the disk. A script uses it when the order of the writes matters, for example a file that a program renames over an older file, and then the folder of the rename. It needs the capability `file`, and each path stays inside the root folder.

The subcommand `file sync` is the same command. It works for the forms `file sync CHANNEL` and `file sync -dir PATH`, and it is ztcl only: Tcl has no `file sync`. `ztcl::file` stays.

> [!NOTE]
> `ztcl::file sync CHANNEL` works on Linux, macOS, Windows, and WASI preview 1. `ztcl::file sync -dir PATH` works on Linux, macOS, and WASI preview 1. On Windows `sync -dir` checks the path, then does nothing and gives no error.

<!-- run: --root . --allow file,channels -->
```tcl
set f [open data.txt w]
puts $f hello
ztcl::file sync $f
close $f
ztcl::file sync -dir .
puts [file size data.txt]
```

```text
6
```

## Synopsis

```tcl
ztcl::file sync CHANNEL
ztcl::file sync -dir PATH
```

`CHANNEL` is the name of a channel from `open`. The command exists when the embedder turns on `file`. The `ztcl` program turns it on with `--allow file`. It needs no `package require`.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::file)

| Command | Description |
|---|---|
| [`ztcl::file sync CHANNEL` or `ztcl::file sync -dir PATH`](https://beetlebug.org/ztcl/reference/ztcl-file/sync/) | Flushes a channel and syncs its file, or syncs a folder. |

[//]: # (end commands)

## Errors

| Error code | Message | Cause |
|---|---|---|
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::file sync ?-dir? channel"` | The command or `sync` got the wrong count of arguments. |
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::file sync -dir path"` | `sync -dir` got no path, or got more arguments. |
| `TCL LOOKUP SUBCOMMAND` | `unknown subcommand "X": must be sync` | An unknown subcommand. |
| `TCL LOOKUP CHANNEL` | `can not find channel named "X"` | `X` is not a channel. |
| `ZTCL FILE SYNC CHANNEL` | `channel "X" is not a file` | The channel is a socket, a pipe, or a reflected channel. |
| `POSIX ENOENT ...` | `could not sync folder: no such file or directory` | `PATH` does not exist. |
| `POSIX ENOTDIR ...` | `could not sync folder: not a directory` | `PATH` is not a folder. |
| `POSIX EACCES ...` | `couldn't access "PATH": permission denied` | `PATH` is outside the root. |

<!-- run: --root . --allow file,channels -->
```tcl
puts [catch {ztcl::file sync nosuch} m]
puts $m
lassign [chan pipe] r w
puts [catch {ztcl::file sync $r} m]
puts [string match {channel "file*" is not a file} $m]
close $r
close $w
```

```text
1
can not find channel named "nosuch"
1
1
```

## Platforms

- Linux: `fsync` for a file and for a folder.
- macOS: `F_FULLFSYNC` for a file, and `fsync` for a folder.
- Windows: `FlushFileBuffers` for a file. `sync -dir` checks the path, then does nothing and gives no error.
- WASI: `fd_sync` of WASI preview 1. WASI 0.3 gives the error `ENOSYS`.