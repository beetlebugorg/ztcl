# Module `ztcl::watch`

`ztcl::watch` gives the changes below a folder: the files and the folders that a program makes, changes, deletes, or moves. A script reads the changes when it wants them, for example from an event loop or a timer. It needs the capability `file`, and it watches only folders that the file commands can reach.

> [!NOTE]
> `ztcl::watch` works on Linux, macOS, and Windows. On WebAssembly, `add` gives the error `ZTCL WATCH UNAVAILABLE`. The designs of the other platforms are in the plan of the repository (`docs/dev/watch.md`).

<!-- run: --root . --allow file,channels -->
```tcl
file mkdir site
set w [ztcl::watch add site]
set f [open site/index.html w]
puts $f hello
close $f
puts [ztcl::watch changes -wait 2000 $w]
ztcl::watch remove $w
```

```text
{created /site/index.html}
```

## Synopsis

```tcl
ztcl::watch add ?-recursive? PATH
ztcl::watch changes ?-wait MS? W
ztcl::watch fd W
ztcl::watch remove W
```

`W` is a handle from `add`. The command exists when the embedder turns on `file`. The `ztcl` program turns it on with `--allow file`.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::watch)

| Command | Description |
|---|---|
| [`ztcl::watch add ?-recursive? PATH`](https://beetlebug.org/ztcl/reference/ztcl-watch/add/) | Starts a watch of a folder and gives its handle. |
| [`ztcl::watch changes ?-wait MS? WATCHER`](https://beetlebug.org/ztcl/reference/ztcl-watch/changes/) | Gives the events that wait, as a list of pairs of a kind and a path. |
| [`ztcl::watch fd WATCHER`](https://beetlebug.org/ztcl/reference/ztcl-watch/fd/) | Gives the descriptor that an embedder can wait on. |
| [`ztcl::watch remove WATCHER`](https://beetlebug.org/ztcl/reference/ztcl-watch/remove/) | Stops a watch. |

[//]: # (end commands)

## Try the commands

The browser has no folders to watch, so the commands of this helper do not run in the page. The helper builds the commands for a folder under a root folder (`ztcl --root DIR --allow file`), and shows the result of `changes` after one action of a program, from the rules above.

<!-- helper: Watch a folder | Type a folder, pick what the program does, and see the ztcl::watch script. -->
```tcl
# shell: none
# height: 215
helper::form
helper::row Folder [ttk::entry .f.dir -textvariable dir -font TkFixedFont]
helper::row "" [ttk::checkbutton .f.rec -text -recursive -variable rec]
helper::row "A program" [ttk::combobox .f.act -textvariable act -state readonly -values {
    "makes a.txt" "changes a.txt" "deletes a.txt" "moves a.txt out"
    "makes a.txt, then changes it" "makes and deletes a.txt"
}]
helper::footer 3 0
set dir /site
set rec 0
set act "makes a.txt, then changes it"
proc build {} {
    set add [list ztcl::watch add]
    if {$::rec} { lappend add -recursive }
    lappend add $::dir
    set helper::cmd "set w \[$add\]; ztcl::watch changes \$w"
    set path [string trimright $::dir /]/a.txt
    switch -- $::act {
        "makes a.txt" - "makes a.txt, then changes it" { set kind created }
        "changes a.txt" { set kind modified }
        "deletes a.txt" - "makes and deletes a.txt" { set kind deleted }
        "moves a.txt out" { set kind moved }
    }
    helper::result 1 "add gives watch1, and changes gives:\n[list $kind $path]"
}
helper::watch build dir rec act
```

## Errors

| Error code | Message | Cause |
|---|---|---|
| `TCL WRONGARGS` | `wrong # args: should be "ztcl::watch add ?-recursive? path"` | A subcommand got the wrong count of arguments. |
| `TCL LOOKUP SUBCOMMAND X` | `unknown subcommand "X": must be add, changes, fd, or remove` | An unknown subcommand. The name is checked before the count of arguments and the handle. |
| `ZTCL WATCH HANDLE` | `can not find watcher named "X"` | A handle that `add` did not give, or a removed handle. |
| `POSIX ENOENT ...` | `couldn't watch the folder: no such file or directory` | `PATH` is not a folder. Each other error of the system has its POSIX code. |
| `POSIX EACCES ...` | `couldn't access "PATH": permission denied` | With a root folder, `PATH` is outside the root. |
| `ZTCL WATCH UNAVAILABLE` | `ztcl::watch is not available on this platform yet` | `add` on a platform with no backend. |

<!-- run: --root . --allow file,channels -->
```tcl
puts [catch {ztcl::watch add nosuch} m o]
puts $m
puts [lindex [dict get $o -errorcode] 1]
puts [catch {ztcl::watch changes watch9} m]
puts $m
```

```text
1
couldn't watch the folder: no such file or directory
ENOENT
1
can not find watcher named "watch9"
```

## Platforms

- Linux: inotify, in the `ztcl` program and in each embedder that turns on `file`.
- Windows: `ReadDirectoryChangesW`, with `-recursive` as the watch of the subtree, so a new folder needs no step of its own. A change of the time of a folder, which Windows gives for each change in the folder, is no event, as on Linux. The file system keeps the changes between two calls of `changes` in a buffer, and a full buffer (64 KiB of records: more than 1,000 changes of names of 20 characters) gives `{overflow /}`. Windows reports a move out of the watched folder as a removal, so such a move gives `deleted`.
- macOS: an FSEvents stream with the events of each file, on the real path of the folder, so a new folder needs no step of its own. FSEvents delivers a change some milliseconds after it (the stream asks for 50 ms at most), so `changes` right after a write can give nothing yet: a script that waits for a change calls `changes` again, or waits on `fd`. FSEvents merges the flags of one path, so the kind comes from the flags and the file: a path that was there before the watch and changes is `modified`. A dropped event of the system gives `{overflow /}`. CoreServices loads on the first `add`.
- WebAssembly and WASI: `add` gives `ZTCL WATCH UNAVAILABLE`, and `changes`, `fd`, and `remove` give `can not find watcher named "W"`.
