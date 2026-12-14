# The command reference: zipfs. The format is in
# docs/dev/reference-format.md.

command zipfs {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {zipfs SUBCOMMAND ?ARG ...?}
    summary {Mounts zip files as folders under //zipfs:/.}
    description {
        The commands of the zip file systems. `zipfs mount` makes the files of a zip file a folder under the root `//zipfs:/`, and `open`, `source`, `glob`, and `file` read them there as other files. `open` of a file of a mount to write keeps the new data in memory until the unmount, and the zip file does not change. A new file, a new folder, and a delete under `//zipfs:/` are errors. A zip file can have stored and deflated files.

        A program of `ztcl build` has its files at `//zipfs:/app/`.

        A new interpreter has no `zipfs`: the host turns on the capability `file`. The examples of this page write the zip file `t.zip` with one file, `a.txt`, of the text `hi` and a newline, and mount it.
    }
    returns {The result of the subcommand.}
    see {file glob source open}
    difference {In Tcl 8.6 mode ztcl has only the subcommands `exists`, `info`, `list`, `mount`, `root`, and `unmount`. `mkimg` and `lmkimg` give an error, and `zipfs list` has no `-regexp`. `ztcl build` makes a program file with a zip file in it.}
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
    error {zipfs bogus} {unknown or ambiguous subcommand "bogus": must be exists, info, list, mount, root, or unmount} NONE -tcl 8.6
    error {zipfs bogus} {unknown or ambiguous subcommand "bogus": must be canonical, exists, find, info, list, lmkimg, lmkzip, mkimg, mkkey, mkzip, mount, mountdata, root, or unmount} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
    error {open //zipfs:/t/new.txt w} {file "//zipfs:/t/new.txt" not created: operation not supported} {POSIX ENOTSUP {operation not supported}}
    error {zipfs} {wrong # args: should be "zipfs subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand mount {
        synopsis {zipfs mount}
        synopsis {zipfs mount MOUNTPOINT}
        synopsis {zipfs mount ZIPFILE MOUNTPOINT}
        synopsis {zipfs mount ZIPFILE MOUNTPOINT PASSWORD}
        summary {Mounts a zip file at a folder under //zipfs:/, or gives the mounts.}
        description {
            With ZIPFILE and MOUNTPOINT, mounts the zip file: its files are at the path of MOUNTPOINT under `//zipfs:/`. A MOUNTPOINT of `/t`, `t`, or `//zipfs:/t` is `//zipfs:/t`, and it can have more than one level, such as `/a/b`. A mount point that is in use is an error. In Tcl 9.1, PASSWORD reads the files of the traditional encryption of PKWARE: a read of such a file with no password or a bad one is an error.

            With no argument, gives a list of each mount point and its zip file. With one argument, gives the zip file of that mount point, or an empty string when that mount point has no mount.
        }
        returns {The full mount point for a mount, a list of mount points and zip files, or the zip file of one mount point.}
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
        argument PASSWORD {
            type string
            optional
            summary {The password of the encrypted files of the zip file (Tcl 9.1).}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
        } //zipfs:/t
        example {zipfs mount} {//zipfs:/t /t.zip}
        example {zipfs mount /t} /t.zip
        example {zipfs mount /none} {}
        example {zipfs mount t.zip /a/b; file isdirectory //zipfs:/a/b} 1
        error {zipfs mount t.zip /t} {/t.zip is already mounted on //zipfs:/t} NONE
        error {zipfs mount nope.zip /m} {couldn't open "nope.zip": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {set f [open bad.zip w]; puts $f hi; close $f; zipfs mount bad.zip /m} {archive directory end signature not found} {TCL ZIPFS END_SIG}
        error {zipfs mount a b c} {wrong # args: should be "zipfs mount ?zipfile? ?mountpoint?"} {TCL WRONGARGS} -tcl 8.6
        error {zipfs mount a b c d} {wrong # args: should be "zipfs mount ?zipfile? ?mountpoint? ?password?"} {TCL WRONGARGS} -tcl 9.1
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
        synopsis {zipfs list ?-glob|-regexp? ?PATTERN?}
        summary {Gives the paths of the files in the mounts.}
        description {
            Gives a list of the full path of each mount point and each file in each mount, such as `//zipfs:/t` and `//zipfs:/t/a.txt`. With PATTERN, it gives only the paths that match the glob pattern, with the rules of `string match`. `-glob` before the pattern says the same. With `-regexp`, PATTERN is a regular expression, as in `regexp`, that matches a part of the path. An option with no PATTERN after it is the pattern, and a unique prefix of an option is the option.
        }
        returns {A list of paths.}
        see {{zipfs exists} glob}
        argument PATTERN {
            type {glob pattern or regular expression}
            optional
            summary {The pattern that each path must match.}
        }
        example {
            set f [open t.zip wb]
            puts -nonewline $f [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA]
            close $f
            zipfs mount t.zip /t
            zipfs list
        } {//zipfs:/t //zipfs:/t/a.txt}
        example {zipfs list *.txt} //zipfs:/t/a.txt
        example {zipfs list -glob *.tcl} {}
        example {zipfs list -regexp {a\.t}} //zipfs:/t/a.txt
        error {zipfs list -x a} {bad option "-x": must be -glob or -regexp} {TCL LOOKUP INDEX option -x}
        error {zipfs list -regexp (} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
        error {zipfs list -regexp (} {couldn't compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 8.6 -note {The message of `regexp` in Tcl 8.6.}
        error {zipfs list -glob a b} {wrong # args: should be "zipfs list ?(-glob|-regexp)? ?pattern?"} {TCL WRONGARGS}
        option -glob {
            type {flag}
            summary {Matches PATTERN as a glob pattern.}
        }
        option -regexp {
            type {flag}
            summary {Matches PATTERN as a regular expression on a part of the path.}
        }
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
        } {/t.zip 3 3 35}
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
        error {zipfs root x} {wrong # args: should be "zipfs root "} {TCL WRONGARGS}
    }

    subcommand canonical {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs canonical ?MOUNTPOINT? FILENAME}
        summary {Gives the full zipfs path of a file name.}
        description {Joins FILENAME to MOUNTPOINT, or to the root `//zipfs:/`, and removes each empty part, each `.`, and each `..` with the part before it. A FILENAME that starts with `//zipfs:` keeps its own root. No file needs to exist.}
        returns {A path that starts with `//zipfs:/`.}
        see {{zipfs root} {file normalize}}
        argument MOUNTPOINT {
            type path
            optional
            summary {The mount point to join to.}
        }
        argument FILENAME {
            type path
            summary {The file name.}
        }
        example {zipfs canonical a/b} //zipfs:/a/b
        example {zipfs canonical /m x/../y} //zipfs:/m/y
        example {zipfs canonical //zipfs:/a/./b//c} //zipfs:/a/b/c
        error {zipfs canonical} {wrong # args: should be "zipfs canonical ?mountpoint? filename"} {TCL WRONGARGS}
    }

    subcommand find {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs find DIRECTORYNAME}
        summary {Lists the files of the mounts below a folder.}
        description {Gives the full path of each file and folder of the mounts below DIRECTORYNAME. A folder with no mounted file gives an empty list.}
        returns {A list of paths.}
        see {{zipfs list} glob}
        argument DIRECTORYNAME {
            type path
            summary {The folder under `//zipfs:/`.}
        }
        example {zipfs mountdata [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA] /f; zipfs find //zipfs:/f} //zipfs:/f/a.txt
        example {zipfs find //zipfs:/none} {}
        error {zipfs find} {wrong # args: should be "zipfs find directoryName"} {TCL WRONGARGS}
    }

    subcommand mountdata {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs mountdata DATA MOUNTPOINT}
        summary {Mounts a zip archive from bytes in memory.}
        description {Mounts the zip archive in the byte string DATA at MOUNTPOINT, as `zipfs mount` mounts a file. The mount keeps a copy of the bytes.}
        returns {An empty string.}
        see {{zipfs mount} {zipfs unmount}}
        argument DATA {
            type bytes
            summary {The bytes of a zip archive.}
        }
        argument MOUNTPOINT {
            type path
            summary {The mount point.}
        }
        example {zipfs mountdata [binary decode base64 UEsDBBQAAAAAAAAAIVx6em/tAwAAAAMAAAAFAAAAYS50eHRoaQpQSwECFAAUAAAAAAAAACFcenpv7QMAAAADAAAABQAAAAAAAAAAAAAAgAEAAAAAYS50eHRQSwUGAAAAAAEAAQAzAAAAJgAAAAAA] /d; set f [open //zipfs:/d/a.txt]; set t [read $f]; close $f; set t} "hi\n"
        error {zipfs mountdata abc /m} {illegal file size} {TCL ZIPFS FILE_SIZE}
        error {zipfs mountdata} {wrong # args: should be "zipfs mountdata data mountpoint"} {TCL WRONGARGS}
    }

    subcommand mkzip {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs mkzip OUTFILE INDIR ?STRIP? ?PASSWORD?}
        summary {Writes a zip archive of the files of a folder.}
        description {Writes the files below INDIR to the zip archive OUTFILE. The name of a file in the archive is its path, such as `INDIR/a.txt`, with STRIP removed from its start. A file whose path does not start with STRIP is left out.}
        returns {An empty string.}
        difference {ztcl makes no encrypted archive: a PASSWORD that is not empty gives an error.}
        see {{zipfs mount} {zipfs mountdata}}
        argument OUTFILE {
            type path
            summary {The zip file to write.}
        }
        argument INDIR {
            type path
            summary {The folder of the files.}
        }
        argument STRIP {
            type text
            optional
            summary {A prefix to remove from each name.}
        }
        argument PASSWORD {
            type text
            optional
            summary {The password of the archive.}
        }
        example {file mkdir in; set f [open in/b.txt w]; puts $f yo; close $f; zipfs mkzip out.zip in in; zipfs mount out.zip /o; zipfs list //zipfs:/o/*} //zipfs:/o/b.txt -note {With STRIP `in`, the name of in/b.txt is b.txt.}
        example {zipfs mkzip out2.zip in; zipfs mount out2.zip /o2; zipfs exists //zipfs:/o2/in/b.txt} 1
        error {zipfs mkzip} {wrong # args: should be "zipfs mkzip outfile indir ?strip? ?password?"} {TCL WRONGARGS}
    }

    subcommand mkkey {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs mkkey PASSWORD}
        summary {Gives the bytes of a password in the form of a zipfs image.}
        description {Gives the bytes of PASSWORD in reverse order, each with the bits of its high nibble in reverse order, then a byte with the length and the bytes `PKZZ`. An empty PASSWORD gives an empty result.}
        returns {A byte string.}
        see {{zipfs mkzip}}
        argument PASSWORD {
            type text
            summary {The password, up to 255 bytes.}
        }
        example {binary encode hex [zipfs mkkey abc]} 63626103504b5a5a
        example {zipfs mkkey {}} {}
        error {zipfs mkkey} {wrong # args: should be "zipfs mkkey password"} {TCL WRONGARGS}
    }

    subcommand mkimg {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs mkimg OUTFILE INDIR ?STRIP? ?PASSWORD? ?INFILE?}
        summary {Writes a program image with a zip archive of a folder.}
        description {Tcl writes a copy of a program with the files below INDIR in a zip archive at its end.}
        returns {An empty string.}
        difference {ztcl has no program image here: the subcommand gives an error. `ztcl build` makes a program with its files.}
        see {{zipfs mkzip}}
        example {catch {zipfs mkimg a.exe b}} 1 -note {ztcl makes no program image, so the command gives an error.}
        error {zipfs mkimg a b} {empty archive} {TCL ZIPFS EMPTY} -note {The folder b has no file.}
        error {zipfs mkimg} {wrong # args: should be "zipfs mkimg outfile indir ?strip? ?password? ?infile?"} {TCL WRONGARGS}
    }

    subcommand lmkimg {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs lmkimg OUTFILE INLIST ?PASSWORD? ?INFILE?}
        summary {Writes a program image with a zip archive of a list of files.}
        description {Tcl writes a copy of a program with the files of INLIST, a list of pairs of a file and its name in the archive, in a zip archive at its end.}
        returns {An empty string.}
        difference {ztcl has no program image here: the subcommand gives an error. `ztcl build` makes a program with its files.}
        see {{zipfs mkimg}}
        example {catch {zipfs lmkimg a.exe {}}} 1 -note {ztcl makes no program image, so the command gives an error.}
        error {zipfs lmkimg a b} {need even number of elements} {TCL ZIPFS LIST_LENGTH}
        error {zipfs lmkimg} {wrong # args: should be "zipfs lmkimg outfile inlist ?password? ?infile?"} {TCL WRONGARGS}
    }

    subcommand lmkzip {
        since 1.0.0-beta.18
        tcl 9.1
        synopsis {zipfs lmkzip OUTFILE INLIST ?PASSWORD?}
        summary {Writes a zip archive of a list of files.}
        description {Writes the files of INLIST to the zip archive OUTFILE. INLIST has pairs of words: the path of a file, and its name in the archive.}
        returns {An empty string.}
        difference {ztcl makes no encrypted archive: a PASSWORD that is not empty gives an error.}
        see {{zipfs mkzip}}
        argument OUTFILE {
            type path
            summary {The zip file to write.}
        }
        argument INLIST {
            type list
            summary {Pairs of a file and its name in the archive.}
        }
        argument PASSWORD {
            type text
            optional
            summary {The password of the archive.}
        }
        example {set f [open c.txt w]; puts $f hey; close $f; zipfs lmkzip l.zip {c.txt d/c.txt}; zipfs mount l.zip /l; zipfs exists //zipfs:/l/d/c.txt} 1
        error {zipfs lmkzip a b} {need even number of elements} {TCL ZIPFS LIST_LENGTH}
        error {zipfs lmkzip} {wrong # args: should be "zipfs lmkzip outfile inlist ?password?"} {TCL WRONGARGS}
    }
}
