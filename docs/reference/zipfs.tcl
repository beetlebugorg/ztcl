# The command reference: zipfs. The format is in
# docs/dev/reference-format.md.

command zipfs {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {zipfs SUBCOMMAND ?ARG ...?}
    summary {Mounts zip files as read-only folders under //zipfs:/.}
    description {
        The commands of the zip file systems. `zipfs mount` makes the files of a zip file a read-only folder under the root `//zipfs:/`, and `open`, `source`, `glob`, and `file` read them there as other files. A write to a path under `//zipfs:/` is an error. A zip file can have stored and deflated files.

        A program of `ztcl build` has its files at `//zipfs:/app/`.

        A new interpreter has no `zipfs`: the host turns on the capability `file`. The examples of this page write the zip file `t.zip` with one file, `a.txt`, of the text `hi` and a newline, and mount it.
    }
    returns {The result of the subcommand.}
    see {file glob source open}
    difference {ztcl has only the subcommands `exists`, `info`, `list`, `mount`, `root`, and `unmount`, and `zipfs list` has no `-regexp`. `ztcl build` makes a program file with a zip file in it.}
    example {
        set f [open t.zip wb]
        puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
        close $f
        zipfs mount t.zip /t
        set f [open //zipfs:/t/a.txt]; set d [read $f]; close $f
        set d
    } "hi\n"
    example {glob -directory //zipfs:/t *} //zipfs:/t/a.txt
    example {file size //zipfs:/t/a.txt} 3
    error {zipfs bogus} {unknown or ambiguous subcommand "bogus": must be exists, info, list, mount, root, or unmount} NONE
    error {open //zipfs:/t/new.txt w} {couldn't open "//zipfs:/t/new.txt": read-only file system} {POSIX EROFS {read-only file system}}
    error {zipfs} {wrong # args: should be "zipfs subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand mount {
        synopsis {zipfs mount}
        synopsis {zipfs mount MOUNTPOINT}
        synopsis {zipfs mount ZIPFILE MOUNTPOINT}
        summary {Mounts a zip file at a folder under //zipfs:/, or gives the mounts.}
        description {
            With ZIPFILE and MOUNTPOINT, mounts the zip file: its files are at the path of MOUNTPOINT under `//zipfs:/`. A MOUNTPOINT of `/t`, `t`, or `//zipfs:/t` is `//zipfs:/t`, and it can have more than one level, such as `/a/b`. A mount point that is in use is an error.

            With no argument, gives a list of each mount point and its zip file. With one argument, gives the zip file of that mount point, or an empty string when that mount point has no mount.
        }
        returns {An empty string for a mount, a list of mount points and zip files, or the zip file of one mount point.}
        see {{zipfs unmount} {zipfs list}}
        argument ZIPFILE {
            type path
            optional
            summary {The path of the zip file.}
        }
        argument MOUNTPOINT {
            type path
            optional
            summary {The folder of the mount, under //zipfs:/.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
        } {}
        example {zipfs mount} {//zipfs:/t t.zip}
        example {zipfs mount /t} t.zip
        example {zipfs mount /none} {}
        example {zipfs mount t.zip /a/b; file isdirectory //zipfs:/a/b} 1
        error {zipfs mount t.zip /t} {/t is already mounted at //zipfs:/t} NONE
        error {zipfs mount nope.zip /m} {couldn't open "nope.zip": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {set f [open bad.zip w]; puts $f hi; close $f; zipfs mount bad.zip /m} {archive "bad.zip" is not a valid zip archive: NotZip} NONE
        error {zipfs mount a b c} {wrong # args: should be "zipfs mount ?zipfile? ?mountpoint?"} {TCL WRONGARGS}
    }

    subcommand unmount {
        synopsis {zipfs unmount MOUNTPOINT}
        summary {Removes the mount of a zip file.}
        description {Removes the mount at MOUNTPOINT, so its files are gone from `//zipfs:/`. The forms of MOUNTPOINT are those of `zipfs mount`. A mount point that has no mount is not an error.}
        returns {An empty string.}
        see {{zipfs mount}}
        argument MOUNTPOINT {
            type path
            summary {The folder of the mount.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
            zipfs unmount /t
            zipfs mount
        } {}
        example {zipfs unmount //zipfs:/none} {}
        error {zipfs unmount} {wrong # args: should be "zipfs unmount mountpoint"} {TCL WRONGARGS}
    }

    subcommand list {
        synopsis {zipfs list ?-glob? ?PATTERN?}
        summary {Gives the paths of the files in the mounts.}
        description {
            Gives a list of the full path of each file in each mount, such as `//zipfs:/t/a.txt`. With PATTERN, it gives only the paths that match the glob pattern, with the rules of `string match`. `-glob` before the pattern says the same.

            The message of a wrong count of arguments names `-regexp`, and `-regexp` with a pattern is an error.
        }
        returns {A list of paths.}
        see {{zipfs exists} glob}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {The pattern that each path must match.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
            zipfs list
        } //zipfs:/t/a.txt
        example {zipfs list *.txt} //zipfs:/t/a.txt
        example {zipfs list -glob *.tcl} {}
        error {zipfs list -regexp {a\.}} {bad option "-regexp": must be -glob} NONE
        error {zipfs list -glob a b} {wrong # args: should be "zipfs list ?(-glob|-regexp)? ?pattern?"} {TCL WRONGARGS}
    }

    subcommand exists {
        synopsis {zipfs exists NAME}
        summary {Tells whether a path is a file in a mount.}
        description {Gives 1 when NAME is the full path of a file in a mount, such as `//zipfs:/t/a.txt`, and 0 else. A path with no `//zipfs:` is not in a mount.}
        returns {1 or 0.}
        see {{zipfs list} {file exists}}
        argument NAME {
            type path
            summary {The full path of the file.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
            zipfs exists //zipfs:/t/a.txt
        } 1
        example {zipfs exists //zipfs:/t/b.txt} 0
        example {zipfs exists /t/a.txt} 0
        error {zipfs exists} {wrong # args: should be "zipfs exists filename"} {TCL WRONGARGS}
    }

    subcommand info {
        synopsis {zipfs info NAME}
        summary {Gives the zip file, the sizes, and the offset of a file in a mount.}
        description {Gives a list of four elements for the file NAME of a mount: the path of its zip file, its size, its packed size in the zip file, and the offset of its data in the zip file. A stored file has the same size and packed size.}
        returns {A list of the zip file, the size, the packed size, and the offset.}
        see {{zipfs exists} {file size}}
        argument NAME {
            type path
            summary {The full path of the file.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
            zipfs info //zipfs:/t/a.txt
        } {t.zip 3 3 35}
        error {zipfs info //zipfs:/t/nope} {path "//zipfs:/t/nope" not found in any zipfs volume} NONE
        error {zipfs info} {wrong # args: should be "zipfs info filename"} {TCL WRONGARGS}
    }

    subcommand root {
        synopsis {zipfs root}
        summary {Gives the root of the zip file systems.}
        description {Gives `//zipfs:/`, the start of the path of each mount.}
        returns {The text `//zipfs:/`.}
        see {{zipfs mount}}
        example {zipfs root} //zipfs:/
        error {zipfs root x} {wrong # args: should be "zipfs root"} {TCL WRONGARGS}
    }
}
