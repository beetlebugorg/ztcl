# The command reference: ztcl::file. The format is in
# docs/dev/reference-format.md.

command ztcl::file {
    area ztcl
    since 1.0.0-beta.9
    capability file
    flags {--root . --allow file,channels}
    synopsis {ztcl::file SUBCOMMAND ?ARG ...?}
    summary {Flushes a file channel to the disk, and syncs a folder after a rename.}
    description {
        The command for the order of writes to the disk. `sync` flushes the buffer of a file channel and then syncs its file, or syncs a folder after a rename into it.

        The command exists when the embedder turns on the capability `file`, and the `ztcl` program turns it on with `--allow file`. It needs no `package require`. Each path goes through the folder jail of `file` and `open`, so a path outside the root is an error. A channel name is a name of the interpreter.

        `sync CHANNEL` flushes the buffer of CHANNEL, then calls `fsync` on Linux, `F_FULLFSYNC` on macOS, and `FlushFileBuffers` on Windows. `sync -dir PATH` syncs the folder PATH on Linux and macOS. On Windows it checks the path, then does nothing and gives no error.

        The examples of this page run in an empty root folder with `--root . --allow file,channels`.
    }
    returns {The result of the subcommand.}
    page modules/file/
    see {file flush open}
    example {
        set f [open sync.txt w]
        puts $f hello
        ztcl::file sync $f
        close $f
        ztcl::file sync -dir .
    } {}
    error {ztcl::file} {wrong # args: should be "ztcl::file sync ?-dir? channel"} {TCL WRONGARGS}
    error {ztcl::file bogus} {unknown subcommand "bogus": must be sync} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand sync {
        synopsis {ztcl::file sync CHANNEL}
        synopsis {ztcl::file sync -dir PATH}
        summary {Flushes a channel and syncs its file, or syncs a folder.}
        description {
            With CHANNEL, flushes the buffer of the channel and syncs its file to the disk. The channel stays open, and the result is empty. A channel that is not a file of the disk, such as a socket, a pipe, or a reflected channel, is an error. A file channel that is open for reading has no buffer to flush.

            With `-dir`, syncs the folder PATH, for use after a rename into the folder. The result is empty. On Windows the command checks the path, then does nothing and gives no error, since Windows has no sync of a folder.
        }
        returns {An empty string.}
        see {flush file}
        argument CHANNEL {
            type channel
            summary {The file channel to flush and sync.}
        }
        argument PATH {
            type path
            summary {The folder to sync.}
        }
        option -dir {
            type flag
            summary {Syncs the folder PATH in place of a channel.}
            description {With `-dir`, the argument is a folder path. The command syncs the folder, for use after a rename. On Windows it checks the path, then does nothing and gives no error.}
            example {
                file mkdir d
                set f [open d/a.txt w]
                puts $f x
                close $f
                file rename d/a.txt d/b.txt
                ztcl::file sync -dir d
            } {}
            error {ztcl::file sync -dir} {wrong # args: should be "ztcl::file sync -dir path"} {TCL WRONGARGS}
        }
        example {
            set f [open data.txt w]
            puts -nonewline $f hello
            ztcl::file sync $f
            set g [open data.txt r]
            set d [read $g]
            close $g
            close $f
            set d
        } hello
        error {ztcl::file sync nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
        error {
            proc refl {cmd c args} {
                if {$cmd eq "initialize"} {return {initialize finalize watch read}}
            }
            set c [chan create read refl]
            ztcl::file sync $c
        } {channel "rc0" is not a file} {ZTCL FILE SYNC CHANNEL}
        error {ztcl::file sync} {wrong # args: should be "ztcl::file sync ?-dir? channel"} {TCL WRONGARGS}
        error {ztcl::file sync -dir . extra} {wrong # args: should be "ztcl::file sync -dir path"} {TCL WRONGARGS}
        error {ztcl::file sync -dir ../..} {couldn't access "../..": permission denied} {POSIX EACCES {permission denied}}
    }
}