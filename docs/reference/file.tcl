# The command reference: file. The format is in
# docs/dev/reference-format.md.

command file {
    area files
    since 1.0.0-beta.1
    capability file
    flags {--root . --allow channels,file}
    synopsis {file SUBCOMMAND ?ARG ...?}
    summary {The commands for paths and files: names, tests, facts, and changes.}
    description {
        The commands for paths and files. The name commands `join`, `split`, `dirname`, `tail`, `extension`, `rootname`, and `pathtype` work on the text of a path and read no file. The other subcommands read or change the file system.

        A new interpreter has no `file`: the host turns on the capability `file`. In the root folder of the interpreter (`ztcl --root DIR`, or an embedder with `fsroot.setRoot`), each path is inside that folder: `/` is the root folder, a relative path starts at the working folder, and a path that leaves the root folder is an error. The `ztcl` program uses the paths of the host by default, as tclsh does.

        The separator of a path is `/` in the root folder and on Linux and macOS. In host mode on Windows, `separator` gives `\`, `nativename` gives the path with `\`, `volumes` gives the drives, and `system` gives the type of the volume, as tclsh does. A unique prefix of a subcommand is the subcommand. The examples of this page run in an empty root folder.
    }
    returns {The result of the subcommand.}
    see {open glob cd pwd {file channels} chan}
    difference {Many errors have `-errorcode NONE` or a shorter code, where Tcl 8.6.16 and 9.0.4 give a code such as `TCL WRONGARGS` or `TCL LOOKUP SUBCOMMAND` ([issue 730](https://github.com/beetlebugorg/ztcl/issues/730)).}
    example {file join notes 2026 a.json} notes/2026/a.json
    example {file extension notes.json} .json
    example {
        file mkdir data
        file isdirectory data
    } 1
    example {file normalize a/../b/./c} /b/c -note {In the root folder, / is the root folder.}
    error {file bogus} {unknown or ambiguous subcommand "bogus": must be atime, attributes, channels, copy, delete, dirname, executable, exists, extension, isdirectory, isfile, join, link, lstat, mkdir, mtime, nativename, normalize, owned, pathtype, readable, readlink, rename, rootname, separator, size, split, stat, system, tail, tempfile, type, volumes, or writable} {TCL LOOKUP INDEX subcommand} -tcl 8.6
    error {file bogus} {unknown or ambiguous subcommand "bogus": must be atime, attributes, channels, copy, delete, dirname, executable, exists, extension, home, isdirectory, isfile, join, link, lstat, mkdir, mtime, nativename, normalize, owned, pathtype, readable, readlink, rename, rootname, separator, size, split, stat, system, tail, tempdir, tempfile, tildeexpand, type, volumes, or writable} {TCL LOOKUP INDEX subcommand} -tcl 9.1
    error {file normalize ../../x} {couldn't access "../../x": permission denied} {POSIX EACCES {permission denied}} -note {A path that leaves the root folder.}

    subcommand join {
        synopsis {file join NAME ?NAME ...?}
        summary {Joins parts into one path.}
        description {Joins each NAME with `/`. A NAME that is an absolute path, such as `/b`, starts the path again and drops the parts before it. A `/` at the end of a part does not double. The result is text: `..` and `.` stay as they are.}
        returns {The path.}
        see {{file split} {file normalize}}
        argument NAME {
            type path
            repeats
            summary {A part of the path, at least one.}
        }
        example {file join notes 2026 a.json} notes/2026/a.json
        example {file join a /b c} /b/c
        example {file join a b/ c} a/b/c
        example {file join a ../b} a/../b
        error {file join} {wrong # args: should be "file join name ?name ...?"} {TCL WRONGARGS}
    }

    subcommand sync {
        ztcl 1.0.0-beta.17
        synopsis {file sync CHANNEL}
        synopsis {file sync -dir PATH}
        summary {Flushes a channel and syncs its file, or syncs a folder.}
        description {
            This subcommand is not in Tcl. It is the same command as `ztcl::file sync`, which stays. With CHANNEL, it flushes the buffer of the channel and syncs its file to the disk. The channel stays open, and the result is empty. A channel that is not a file of the disk, such as a socket or a pipe, is an error.

            With `-dir`, it syncs the folder PATH, for use after a rename into the folder. On Windows it checks the path, then does nothing and gives no error.

            Only the whole word `sync` is the subcommand: a prefix of it is no abbreviation. The subcommand is not in the list of the error "bad subcommand", so that error is the same as in Tcl.
        }
        returns {An empty string.}
        see {ztcl::file flush}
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
            description {With `-dir`, the argument is a folder path. The command syncs the folder, for use after a rename.}
            example {
                file mkdir d
                set f [open d/a.txt w]
                puts $f x
                close $f
                file rename d/a.txt d/b.txt
                file sync -dir d
            } {}
            error {file sync -dir} {wrong # args: should be "file sync -dir path"} {TCL WRONGARGS}
        }
        example {
            set f [open data.txt w]
            puts -nonewline $f hello
            file sync $f
            close $f
            file size data.txt
        } 5
        error {file sync nosuch} {can not find channel named "nosuch"} {TCL LOOKUP CHANNEL nosuch}
        error {file sync} {wrong # args: should be "file sync ?-dir? channel"} {TCL WRONGARGS}
        error {file sync -dir . extra} {wrong # args: should be "file sync -dir path"} {TCL WRONGARGS}
    }

    subcommand split {
        synopsis {file split NAME}
        summary {Gives the parts of a path as a list.}
        description {Gives the parts of NAME between the separators. An absolute path starts with the part `/`. Repeated separators and a separator at the end add no part. An empty NAME gives an empty list.}
        returns {The list of the parts.}
        see {{file join} {file dirname} {file tail}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file split notes/2026/a.json} {notes 2026 a.json}
        example {file split /a/b} {/ a b}
        example {file split a//b/} {a b}
        error {file split} {wrong # args: should be "file split name"} {TCL WRONGARGS}
    }

    subcommand dirname {
        synopsis {file dirname NAME}
        summary {Gives a path with no last part.}
        description {Gives NAME with its last part removed. A name of one relative part gives `.`, and `/a` and `/` give `/`.}
        returns {The path of the folder.}
        see {{file tail} {file split}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file dirname notes/2026/a.json} notes/2026
        example {file dirname a.json} .
        example {file dirname /a} /
        error {file dirname} {wrong # args: should be "file dirname name"} {TCL WRONGARGS}
    }

    subcommand tail {
        synopsis {file tail NAME}
        summary {Gives the last part of a path.}
        description {Gives the last part of NAME. A separator at the end does not count, so `notes/` gives `notes`.}
        returns {The last part.}
        see {{file dirname} {file rootname}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file tail notes/2026/a.json} a.json
        example {file tail notes/} notes
        error {file tail} {wrong # args: should be "file tail name"} {TCL WRONGARGS}
    }

    subcommand extension {
        synopsis {file extension NAME}
        summary {Gives the extension of the last part of a path, with its dot.}
        description {Gives the text from the last dot of the last part of NAME to its end, such as `.json`. A last part with no dot gives an empty string, and so does a dot in a folder name only. A last part that starts with its only dot, such as `.hidden`, is all extension.}
        returns {The extension with its dot, or an empty string.}
        see {{file rootname} {file tail}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file extension notes.json} .json
        example {file extension notes.tar.gz} .gz
        example {file extension a.b/c} {}
        example {file extension .hidden} .hidden
        error {file extension} {wrong # args: should be "file extension name"} {TCL WRONGARGS}
    }

    subcommand rootname {
        synopsis {file rootname NAME}
        summary {Gives a path with no extension.}
        description {Gives NAME with the extension of `file extension` removed. A name with no extension stays as it is.}
        returns {The path with no extension.}
        see {{file extension} {file tail}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file rootname notes.tar.gz} notes.tar
        example {file rootname a.b/c} a.b/c
        example {file rootname .hidden} {}
        error {file rootname} {wrong # args: should be "file rootname name"} {TCL WRONGARGS}
    }

    subcommand pathtype {
        synopsis {file pathtype NAME}
        summary {Gives the kind of a path: absolute, relative, or volumerelative.}
        description {Gives `absolute` for a path that starts with `/`, and `relative` for the others. With `--tcl 8.6`, a path that starts with `~` is `absolute`, since Tcl 8.6 expands `~` to a home folder. With `--tcl 9.1`, a `~` has no meaning, and `~` is relative. In host mode on Windows, a path with a drive such as `C:/a` is `absolute`, and `/a` is `volumerelative`, as in tclsh.}
        returns {absolute, relative, or volumerelative.}
        see {{file normalize} {file join}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file pathtype a/b} relative
        example {file pathtype /a} absolute
        example {file pathtype ~} absolute -tcl 8.6
        example {file pathtype ~} relative -tcl 9.1
        error {file pathtype} {wrong # args: should be "file pathtype name"} {TCL WRONGARGS}
    }

    subcommand normalize {
        synopsis {file normalize NAME}
        summary {Gives the full path with each . and .. removed.}
        description {Gives the absolute form of NAME: a relative path starts at the working folder, and each `.` and `..` part goes away. In the root folder the result starts at its `/`, and a path that leaves the root folder is an error. The file does not need to exist.

        With the paths of the host, as in tclsh, each symbolic link of the path is resolved except a link at the last name: with `link` a link to the folder `real`, `file normalize link/sub` gives the path of `real/sub`, and `file normalize link` keeps `link`. A `..` after a link goes up from the folder that the link names. From a name that does not exist, or a loop of links, the rest of the path stays as text. In the root folder no link is followed, so the result is the text form.}
        returns {The full path.}
        see {{file join} pwd {file pathtype}}
        difference {When a `..` follows a link whose target starts with `..`, from a folder that a link names, tclsh 8.6 and 9.1 can keep a `..` in the result, such as `/top/real/..`. ztcl gives the folder that the path names, `/top`.}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file normalize a/../b/./c} /b/c
        example {file normalize /x/y} /x/y
        error {file normalize ../../x} {couldn't access "../../x": permission denied} {POSIX EACCES {permission denied}}
        error {file normalize} {wrong # args: should be "file normalize name"} {TCL WRONGARGS}
    }

    subcommand nativename {
        synopsis {file nativename NAME}
        summary {Gives a path in the form of the platform.}
        description {Gives NAME with the separator of the platform. In the root folder and on Linux and macOS the separator is `/`, so NAME stays as it is. In host mode on Windows, `C:/a/b` gives `C:\a\b`.}
        returns {The path.}
        see {{file separator}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file nativename a/b} a/b
        error {file nativename} {wrong # args: should be "file nativename name"} {TCL WRONGARGS}
    }

    subcommand separator {
        synopsis {file separator ?NAME?}
        summary {Gives the separator of paths.}
        description {Gives the separator of paths: `\` in host mode on Windows, and `/` in the root folder and on Linux and macOS. With NAME it gives the same separator.}
        returns {The separator.}
        see {{file nativename} {file join}}
        argument NAME {
            type path
            optional
            summary {A path of the file system to ask about.}
        }
        example {file separator} /
        example {file separator a/b} /
        error {file separator a b} {wrong # args: should be "file separator ?name?"} {TCL WRONGARGS}
        error {file separator ""} {unrecognised path} {TCL LOOKUP FILESYSTEM {}} -note {The empty path is in no file system.}
    }

    subcommand mkdir {
        synopsis {file mkdir ?DIR ...?}
        summary {Makes folders, with each missing parent folder.}
        description {Makes each DIR, and each missing folder on its path, as `mkdir -p` does. A DIR that is already a folder is no error. A DIR, or a folder of its path, that is a file is an error. With no DIR it gives an empty string and makes no folder.}
        returns {An empty string.}
        see {{file delete} {file isdirectory}}
        argument DIR {
            type path
            optional
            repeats
            summary {A folder to make.}
        }
        example {
            file mkdir d1/d2/d3
            file isdirectory d1/d2/d3
        } 1
        example {
            file mkdir a/b
            file mkdir a/b
        } {} -note {A folder that exists is no error.}
        error {
            set f [open x w]; close $f
            file mkdir x
        } {can't create directory "x": file already exists} {POSIX EEXIST {file already exists}} -tcl 8.6
        error {
            set f [open x w]; close $f
            file mkdir x
        } {can't create directory "x": file exists} {POSIX EEXIST {file exists}} -tcl 9.1
    }

    subcommand exists {
        synopsis {file exists NAME}
        summary {Tests whether a file or a folder exists.}
        description {Gives 1 when NAME is a file, a folder, or another entry of the file system, else 0. A path that leaves the root folder gives 0.}
        returns {1 or 0.}
        see {{file isfile} {file isdirectory}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file exists n.txt
        } 1
        example {file exists nope.txt} 0
        error {file exists} {wrong # args: should be "file exists name"} {TCL WRONGARGS}
    }

    subcommand isfile {
        synopsis {file isfile NAME}
        summary {Tests whether a path is a file.}
        description {Gives 1 when NAME is a regular file, else 0, also when NAME does not exist.}
        returns {1 or 0.}
        see {{file isdirectory} {file type}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file isfile n.txt
        } 1
        example {
            file mkdir data
            file isfile data
        } 0
        error {file isfile} {wrong # args: should be "file isfile name"} {TCL WRONGARGS}
    }

    subcommand isdirectory {
        synopsis {file isdirectory NAME}
        summary {Tests whether a path is a folder.}
        description {Gives 1 when NAME is a folder, else 0, also when NAME does not exist.}
        returns {1 or 0.}
        see {{file isfile} {file mkdir}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            file mkdir data
            file isdirectory data
        } 1
        example {file isdirectory nope} 0
        error {file isdirectory} {wrong # args: should be "file isdirectory name"} {TCL WRONGARGS}
    }

    subcommand readable {
        synopsis {file readable NAME}
        summary {Tests whether a file can be read.}
        description {Gives 1 when NAME exists and its permissions let a process read it, else 0.}
        returns {1 or 0.}
        see {{file writable} {file executable}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file readable n.txt
        } 1
        example {file readable nope.txt} 0
        error {file readable} {wrong # args: should be "file readable name"} {TCL WRONGARGS}
    }

    subcommand writable {
        synopsis {file writable NAME}
        summary {Tests whether a file can be written.}
        description {Gives 1 when NAME exists and its permissions let a process write it, else 0.}
        returns {1 or 0.}
        see {{file readable}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file writable n.txt
        } 1
        example {file writable nope.txt} 0
        error {file writable} {wrong # args: should be "file writable name"} {TCL WRONGARGS}
    }

    subcommand executable {
        synopsis {file executable NAME}
        summary {Tests whether a file has a permission to run.}
        description {Gives 1 when NAME exists and has a permission to run, else 0. A new file of `open` has none. Windows has no such permission: there, a file with the extension `.exe`, `.com`, `.cmd`, or `.bat` gives 1.}
        returns {1 or 0.}
        see {{file readable} exec}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file executable n.txt
        } 0
        error {file executable} {wrong # args: should be "file executable name"} {TCL WRONGARGS}
    }

    subcommand owned {
        synopsis {file owned NAME}
        summary {Tests whether a file exists and is of the user.}
        description {Gives 1 when NAME exists and belongs to the user of the process, else 0.}
        returns {1 or 0.}
        see {{file stat}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file owned n.txt
        } 1
        example {file owned nope.txt} 0
        error {file owned} {wrong # args: should be "file owned name"} {TCL WRONGARGS}
    }

    subcommand size {
        synopsis {file size NAME}
        summary {Gives the size of a file in bytes.}
        description {Gives the count of bytes of the file NAME. A missing file is an error.}
        returns {A non-negative integer.}
        see {{file stat} {string length}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; puts -nonewline $f hello; close $f
            file size n.txt
        } 5
        error {file size nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    }

    subcommand type {
        synopsis {file type NAME}
        summary {Gives the kind of an entry of the file system: file, directory, link, and others.}
        description {Gives `file`, `directory`, `link`, `characterSpecial`, `blockSpecial`, `fifo`, or `socket` for NAME. On Windows in host mode a junction and a symbolic link are `link`, as in tclsh. A missing file is an error.}
        returns {The kind of the entry.}
        see {{file isfile} {file stat}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file type n.txt
        } file
        example {
            file mkdir data
            file type data
        } directory
        error {file type nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    }

    subcommand mtime {
        synopsis {file mtime NAME ?TIME?}
        summary {Gives the time of the last change of a file, in seconds.}
        description {Gives the time of the last change of the content of NAME, in seconds since 1970-01-01 UTC. With TIME, in seconds, it sets that time first and gives it, and the other time of the file stays. A missing file is an error. In the root folder a new time of a symbolic link goes to the link itself.}
        returns {An integer of seconds.}
        see {{file atime} {file stat} clock}
        argument NAME {
            type path
            summary {The path.}
        }
        argument TIME {
            type integer
            optional
            summary {The new time, in seconds since 1970-01-01 UTC.}
        }
        example {
            set f [open n.txt w]; close $f
            expr {[file mtime n.txt] > 0}
        } 1
        error {file mtime nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        example {
            set f [open n.txt w]; close $f
            list [file mtime n.txt 1700000000] [file mtime n.txt]
        } {1700000000 1700000000}
        error {file mtime n.txt x} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {file mtime} {wrong # args: should be "file mtime name ?time?"} {TCL WRONGARGS}
    }

    subcommand atime {
        synopsis {file atime NAME ?TIME?}
        summary {Gives the time of the last read of a file, in seconds.}
        description {Gives the time of the last access to NAME, in seconds since 1970-01-01 UTC. With TIME, in seconds, it sets that time first and gives it, and the other time of the file stays. A missing file is an error. In the root folder a new time of a symbolic link goes to the link itself.}
        returns {An integer of seconds.}
        see {{file mtime} {file stat}}
        argument NAME {
            type path
            summary {The path.}
        }
        argument TIME {
            type integer
            optional
            summary {The new time, in seconds since 1970-01-01 UTC.}
        }
        example {
            set f [open n.txt w]; close $f
            expr {[file atime n.txt] > 0}
        } 1
        error {file atime nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        example {
            set f [open n.txt w]; close $f
            list [file atime n.txt 1700000000] [file atime n.txt]
        } {1700000000 1700000000}
        error {file atime n.txt x} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {file atime} {wrong # args: should be "file atime name ?time?"} {TCL WRONGARGS}
    }

    subcommand stat {
        synopsis {file stat NAME VAR}
        summary {Puts the facts of a file in an array.}
        description {Sets the elements of the array VAR to the facts of NAME: `atime`, `ctime`, `dev`, `gid`, `ino`, `mode`, `mtime`, `nlink`, `size`, `type`, and `uid`. A missing file is an error.}
        returns {An empty string.}
        release {In Tcl 9.1 VAR is optional: with no VAR the result is a dictionary of the facts, with the keys in the order `dev`, `ino`, `nlink`, `uid`, `gid`, `size`, `atime`, `mtime`, `ctime`, `mode`, and `type`. `chan configure CHAN -stat` gives the same dictionary for an open file.}
        see {{file lstat} {file size} {file type}}
        argument NAME {
            type path
            summary {The path.}
        }
        argument VAR {
            type {array name}
            summary {The array for the facts.}
        }
        example {
            set f [open n.txt w]; puts -nonewline $f hello; close $f
            file stat n.txt st
            list $st(size) $st(type)
        } {5 file}
        example {
            set f [open q w]; close $f
            file stat q s
            lsort [array names s]
        } {atime ctime dev gid ino mode mtime nlink size type uid}
        error {file stat nope.txt st} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {file stat nope.txt} {wrong # args: should be "file stat name varName"} {TCL WRONGARGS} -tcl 8.6
        error {file stat nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}} -tcl 9.1
    }

    subcommand lstat {
        synopsis {file lstat NAME VAR}
        summary {Puts the facts of a file in an array, for a link itself.}
        description {Sets the elements of VAR as `file stat` does. For a link it gives the facts of the link, and not of its target.}
        returns {An empty string.}
        release {In Tcl 9.1 VAR is optional: with no VAR the result is a dictionary of the facts.}
        see {{file stat}}
        argument NAME {
            type path
            summary {The path.}
        }
        argument VAR {
            type {array name}
            summary {The array for the facts.}
        }
        example {
            set f [open n.txt w]; close $f
            file lstat n.txt st
            set st(type)
        } file
        error {file lstat nope.txt} {wrong # args: should be "file lstat name varName"} {TCL WRONGARGS} -tcl 8.6
        error {file lstat nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}} -tcl 9.1
    }

    subcommand attributes {
        synopsis {file attributes NAME ?OPTION ?VALUE ...??}
        summary {Gives or sets the attributes of a file: the owner, the group, and the permissions, or the flags of Windows.}
        description {
            With NAME only, gives a list of the options and their values. With one OPTION, gives its value. With pairs of OPTION and VALUE, sets each one. A unique prefix of an option is enough.

            On Windows the options are those of Tcl on Windows: the flags `-archive`, `-hidden`, `-readonly`, and `-system`, each 0 or 1 and set with a boolean, and the names `-longname` and `-shortname`, which a change gives an error for (`attribute is readonly`, `POSIX EINVAL`). `-longname` gives NAME. `-shortname` gives NAME with the 8.3 name of its last part in host mode, when the volume keeps one. The root folder has no 8.3 names, so there it gives NAME too. A reparse point in the root folder, such as a junction, is an error, as for each other command of `file` there.

            On Linux and macOS:

            `-permissions` is the mode in octal with a leading 0, such as `00644`; a folder keeps its type bit, as in Tcl: `040755`. A new value is an integer, nine characters such as `rw-r-----`, or changes such as `u+x,go-w`. An integer with a leading 0 is octal, as in Tcl 8.6, and another integer is the mode itself: `0o644`, `0x1a4`, and `420` are all 0644. `-owner` and `-group` are names from `/etc/passwd` and `/etc/group` of the host on Linux, and from Directory Services on macOS, in host mode and in the root folder, as in Tcl. A user or a group with no name is its number.

            On macOS the options of tclsh there follow: `-readonly` (the flag UF_IMMUTABLE), `-creator` and `-type` (the codes of 4 bytes of the Finder: a shorter value ends with zero bytes, and a longer one is an error, `expected Macintosh OS type but got "TEXT": `), `-hidden` (the flag UF_HIDDEN and the invisible bit of the Finder), and `-rsrclength` (the size of the resource fork, which a change can only set to 0). A folder has `-readonly` and `-hidden` only, and the others are an error for it: `invalid attribute: is a directory`. `file copy` keeps the type, the creator, `-hidden`, and the resource fork, and the root folder opens the fork of a file as `NAME/..namedfork/rsrc`. A bad option is an error that lists the options of the host. In the root folder a change of a symbolic link is an error. On Windows the options are the flags and the names of the paragraph above, so the examples of this page run on Linux and macOS.
        }
        returns {The list of the attributes, the value of one, or an empty string.}
        see {{file stat}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {
            set f [open n.txt w]; close $f
            file attributes n.txt -permissions 0640
            list mode [file attributes n.txt -perm]
        } {mode 00640} -tcl 8.6 -platform unix
        example {
            set f [open n.txt w]; close $f
            file attributes n.txt -permissions 0640
            list mode [file attributes n.txt -perm]
        } {mode 0o640} -tcl 9.1 -platform unix
        example {
            set f [open n.txt w]; close $f
            file attributes n.txt -permissions rw-------
            file attributes n.txt -permissions u+x,g+r
            list mode [file attributes n.txt -permissions]
        } {mode 00740} -tcl 8.6 -platform unix
        example {
            set f [open n.txt w]; close $f
            file attributes n.txt -permissions rw-------
            file attributes n.txt -permissions u+x,g+r
            list mode [file attributes n.txt -permissions]
        } {mode 0o740} -tcl 9.1 -platform unix
        error {file attributes nope.txt} {could not read "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {
            set f [open n.txt w]; close $f
            file attributes n.txt -permissions zz
        } {unknown permission string format "zz"} {TCL VALUE PERMISSION} -platform unix
    }

    subcommand copy {
        synopsis {file copy ?-force? ?--? SOURCE TARGET}
        synopsis {file copy ?-force? ?--? SOURCE ?SOURCE ...? DIR}
        summary {Copies files and folders.}
        description {
            Copies SOURCE to TARGET. When TARGET is a folder, the copy goes into it with the name of SOURCE, and with more than one SOURCE the last argument must be a folder. A folder copies with all its content.

            In host mode a symbolic link copies as a link to the same target, in a folder and as SOURCE, and the copy does not go into the target of the link, as in tclsh. On Windows a junction copies as a junction, and a symbolic link to a file given as SOURCE copies the file that it names, as tclsh does there. In the root folder each name is a file that is not a link.

            A TARGET that exists is an error, unless `-force` is there. `--` ends the options, for a SOURCE that starts with `-`.
        }
        returns {An empty string.}
        see {{file rename} {file delete}}
        difference {Tcl 9.1 says `file exists` for a target that exists, with `-errorcode POSIX EEXIST {file exists}`. Tcl 8.6.16 says `file already exists`. ztcl follows the Tcl version of the interpreter.}
        argument SOURCE {
            type path
            repeats
            summary {A file or a folder to copy.}
        }
        argument TARGET {
            type path
            summary {The new path, or a folder for the copies.}
        }
        example {
            set f [open n.txt w]; close $f
            file copy n.txt m.txt
            file exists m.txt
        } 1
        example {
            set f [open a.txt w]; close $f
            file mkdir dd
            file copy a.txt dd
            file exists dd/a.txt
        } 1
        example {
            file mkdir src/sub; set f [open src/sub/f w]; close $f
            file copy src dst
            file exists dst/sub/f
        } 1
        error {file copy nope.txt x.txt} {error copying "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {
            set f [open n2.txt w]; close $f
            file copy n2.txt m2.txt
            file copy n2.txt m2.txt
        } {error copying "n2.txt" to "m2.txt": file already exists} {POSIX EEXIST {file already exists}} -tcl 8.6
        error {
            set f [open n2.txt w]; close $f
            file copy n2.txt m2.txt
            file copy n2.txt m2.txt
        } {error copying "n2.txt" to "m2.txt": file exists} {POSIX EEXIST {file exists}} -tcl 9.1
        error {file copy} {wrong # args: should be "file copy ?-option value ...? source ?source ...? target"} NONE
        option -force {
            type flag
            summary {Replaces a target that exists.}
            description {With `-force` a TARGET that exists is replaced by the copy.}
            example {
                set f [open p.txt w]; puts -nonewline $f hello; close $f
                set f [open q.txt w]; close $f
                file copy -force p.txt q.txt
                file size q.txt
            } 5
            error {file copy -bogus a b} {bad option "-bogus": must be -force or --} NONE
        }
        option -- {
            type flag
            summary {Ends the options.}
            description {The next argument is a SOURCE, also when it starts with `-`.}
            example {
                set f [open -x w]; close $f
                file copy -- -x y
                file exists y
            } 1
            noerrors {A flag has no value to check.}
        }
    }

    subcommand rename {
        synopsis {file rename ?-force? ?--? SOURCE TARGET}
        synopsis {file rename ?-force? ?--? SOURCE ?SOURCE ...? DIR}
        summary {Moves or renames files and folders.}
        description {Moves SOURCE to TARGET, with the rules of `file copy` for a folder as TARGET, more than one SOURCE, `-force`, and `--`. The SOURCE is gone after the move.}
        returns {An empty string.}
        see {{file copy} {file delete}}
        argument SOURCE {
            type path
            repeats
            summary {A file or a folder to move.}
        }
        argument TARGET {
            type path
            summary {The new path, or a folder for the moved files.}
        }
        example {
            set f [open m.txt w]; close $f
            file rename m.txt k.txt
            list [file exists m.txt] [file exists k.txt]
        } {0 1}
        example {
            set f [open s1 w]; close $f
            file mkdir dd
            file rename s1 dd
            file exists dd/s1
        } 1
        error {file rename nope.txt z.txt} {error renaming "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
        error {file rename a} {wrong # args: should be "file rename ?-option value ...? source ?source ...? target"} NONE
        option -force {
            type flag
            summary {Replaces a target that exists.}
            description {With `-force` a TARGET that exists is replaced.}
            example {
                set f [open r1 w]; close $f
                set f [open r2 w]; close $f
                file rename -force r1 r2
                file exists r1
            } 0
            error {file rename -force} {wrong # args: should be "file rename ?-option value ...? source ?source ...? target"} NONE
        }
        option -- {
            type flag
            summary {Ends the options.}
            description {The next argument is a SOURCE, also when it starts with `-`.}
            example {
                set f [open -r w]; close $f
                file rename -- -r r
                file exists r
            } 1
            noerrors {A flag has no value to check.}
        }
    }

    subcommand delete {
        synopsis {file delete ?-force? ?--? ?NAME ...?}
        summary {Removes files and folders.}
        description {Removes each NAME. A NAME that does not exist is no error. A folder with content is an error, unless `-force` is there: then the folder goes away with all its content. A symbolic link, and on Windows a junction, goes away itself, and its target stays. With no NAME it removes no file.}
        returns {An empty string.}
        see {{file mkdir} {file rename}}
        argument NAME {
            type path
            optional
            repeats
            summary {A file or a folder to remove.}
        }
        example {
            set f [open n.txt w]; close $f
            file delete n.txt
            file exists n.txt
        } 0
        example {file delete nope.txt} {}
        error {
            file mkdir data/sub
            file delete data
        } {error deleting "data": directory not empty} {POSIX EEXIST {file already exists}} -tcl 8.6
        error {
            file mkdir data/sub
            file delete data
        } {error deleting "data": directory not empty} {POSIX EEXIST {file exists}} -tcl 9.1
        option -force {
            type flag
            summary {Removes a folder with all its content.}
            description {With `-force` a folder that has files goes away with each of them.}
            example {
                file mkdir data2/sub
                file delete -force data2
                file exists data2
            } 0
            noerrors {A flag has no value to check.}
        }
        option -- {
            type flag
            summary {Ends the options.}
            description {The next argument is a NAME, also when it starts with `-`.}
            example {file delete -- -x} {}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand link {
        synopsis {file link ?-symbolic|-hard? LINK ?TARGET?}
        summary {Makes a link, or gives the target of a link.}
        description {
            With TARGET, makes LINK point at TARGET and gives TARGET: a symbolic link with `-symbolic`, a hard link with `-hard`, and else a symbolic link, or a hard link when the system makes no symbolic one. LINK must not exist, and TARGET must. With no TARGET, gives the target of the symbolic link LINK, as `file readlink` does.

            Host mode makes links. The root folder makes none: each open there refuses a symbolic link, so a link has no use there. It checks LINK and TARGET first, as host mode does, and then refuses the link.

            On Windows the links are those of tclsh there. A TARGET that is a folder gets a junction, also with `-symbolic`, and `-hard` is `illegal operation on a directory` (`POSIX EISDIR`). A TARGET that is a file gets a hard link, or a symbolic link with `-symbolic`. Both links hold the absolute path of TARGET. A junction needs no privilege, and a symbolic link needs the privilege to make one or the developer mode of Windows.
        }
        returns {TARGET, or the target of LINK.}
        see {{file readlink}}
        argument LINK {
            type path
            summary {The path of the link.}
        }
        argument TARGET {
            type path
            optional
            summary {The path that the link points at.}
        }
        example {catch {file link -symbolic lnk n.txt}} 1
        error {file link -symbolic lnk n.txt} {could not create new link "lnk": target "n.txt" doesn't exist} {POSIX ENOENT {no such file or directory}}
        error {close [open t.txt w]; file link -symbolic lnk t.txt} {could not create new link "lnk": links are not available in the root folder} {POSIX EACCES {permission denied}} -note {In the root folder.}
        error {file link -bogus a b} {bad option "-bogus": must be -symbolic or -hard} {TCL LOOKUP INDEX option -bogus}
        error {file link} {wrong # args: should be "file link ?-linktype? linkname ?target?"} {TCL WRONGARGS}
        option -symbolic {
            type {flag}
            summary {Makes a symbolic link.}
        }
        option -hard {
            type {flag}
            summary {Makes a hard link.}
        }
    }

    subcommand readlink {
        synopsis {file readlink NAME}
        summary {Gives the target of a symbolic link.}
        description {
            Gives the path that the symbolic link NAME points at, in host mode. A file that is not a link is an error. In the root folder each name is a file that is not a link, so the text of a link of the host stays hidden.

            On Windows, as in tclsh there, `file readlink` gives the target of a junction, such as `C:\data\target`. A folder that is no junction, also a symbolic link to a folder, is `invalid argument`, and a file, also a symbolic link to a file, is `not a directory` (`POSIX ENOTDIR`).
        }
        returns {The target of the link.}
        see {{file link}}
        argument NAME {
            type path
            summary {The path of the link.}
        }
        example {
            set f [open n.txt w]; close $f
            catch {file readlink n.txt}
        } 1
        error {
            set f [open n.txt w]; close $f
            file readlink n.txt
        } {could not read link "n.txt": invalid argument} {POSIX EINVAL {invalid argument}}
        error {file readlink nope.txt} {could not read link "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    }

    subcommand home {
        synopsis {file home ?USER?}
        summary {Gives the home folder of the current user or of USER.}
        description {
            Gives the home folder of the current user, or of the user USER. In host mode the current user has the folder of `$env(HOME)`, and on Linux the folder of the user ID in `/etc/passwd` when `env(HOME)` is not set. Another user has the folder of `/etc/passwd`. In the root folder the home folder of the current user is `/`, and no other user has one.
        }
        returns {The path of the folder.}
        tcl 9.1
        see {{file tildeexpand} {file tempdir}}
        argument USER {
            type string
            optional
            summary {The name of a user.}
        }
        example {file pathtype [file home]} absolute
        error {file home nosuchuserx} {user "nosuchuserx" doesn't exist} {TCL VALUE PATH NOUSER}
        error {file home a b} {wrong # args: should be "file home ?user?"} {TCL WRONGARGS}
    }

    subcommand tildeexpand {
        synopsis {file tildeexpand NAME}
        summary {Replaces a leading ~ of a path with a home folder.}
        description {
            Gives NAME with a leading `~` replaced by the home folder of the current user, and a leading `~USER` by the home folder of USER, as `file home` gives them. A path with no leading `~` stays as it is.
        }
        returns {The path.}
        tcl 9.1
        see {{file home} {file normalize}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {expr {[file tildeexpand ~/notes] eq [file join [file home] notes]}} 1
        example {file tildeexpand a/~} a/~
        error {file tildeexpand ~nosuchuserx/a} {user "nosuchuserx" doesn't exist} {TCL VALUE PATH NOUSER}
        error {file tildeexpand} {wrong # args: should be "file tildeexpand path"} {TCL WRONGARGS}
    }

    subcommand tempdir {
        synopsis {file tempdir ?TEMPLATE?}
        summary {Makes a new temporary folder and gives its path.}
        description {
            Makes a new empty folder with mode 0700 and gives its absolute path. The name is the base name of TEMPLATE, or `tcl`, with `_` and 6 random letters and digits, such as `tcl_Q3SEM5`. A TEMPLATE with a `/` names the folder of the new folder, and a TEMPLATE that ends with `/` is only that folder. With no folder in TEMPLATE, the new folder goes in `$env(TMPDIR)` or `/tmp` in host mode (`$env(TEMP)` or `$env(TMP)` on Windows), and in `/tmp` of the root folder, which `file tempdir` makes when it is not there. The folder stays: delete it with `file delete`.
        }
        returns {The path of the new folder.}
        tcl 9.1
        see {{file tempfile} {file mkdir} {file delete}}
        argument TEMPLATE {
            type path
            optional
            summary {The base name, the folder, or both, of the new folder.}
        }
        example {
            set d [file tempdir]
            set r [list [file isdirectory $d] [string match tcl_?????? [file tail $d]]]
            file delete $d
            set r
        } {1 1}
        example {
            set d [file tempdir work]
            set r [string match work_?????? [file tail $d]]
            file delete $d
            set r
        } 1
        error {file tempdir a b} {wrong # args: should be "file tempdir ?template?"} {TCL WRONGARGS}
    }

    subcommand tempfile {
        synopsis {file tempfile ?VAR? ?TEMPLATE?}
        summary {Opens a new temporary file and gives its channel.}
        description {Makes a new empty file, opens it for reading and writing, and gives its channel. With VAR it sets VAR to the path of the file. The file goes in the folder of TEMPLATE, else in the temp folder: `$env(TMPDIR)` in host mode, `/tmp` in the root folder. Its name is the tail of TEMPLATE, or `tcl`, then `_` and six random characters, then the extension of TEMPLATE. The file stays after `close`: delete it with `file delete`.}
        returns {The name of the channel.}
        see {open close {file delete}}
        argument VAR {
            type {variable name}
            optional
            summary {A variable for the path of the file.}
        }
        argument TEMPLATE {
            type path
            optional
            summary {The folder, the start of the name, and the extension of the file, such as `out/log.txt`.}
        }
        example {
            set f [file tempfile p]
            close $f
            list [file exists $p] [file pathtype $p]
        } {1 absolute}
        example {
            file mkdir out
            set f [file tempfile p out/log.txt]
            close $f
            list [file dirname $p] [string match log_??????.txt [file tail $p]]
        } {out 1}
        example {
            set f [file tempfile]
            set r [string match file* $f]
            close $f
            set r
        } 1
        error {file tempfile a b c} {wrong # args: should be "file tempfile ?nameVar? ?template?"} {TCL WRONGARGS}
    }

    subcommand channels {
        synopsis {file channels ?PATTERN?}
        summary {Gives the names of the open channels.}
        description {Gives the names of the channels of the interpreter, or the names that match the glob PATTERN. The same command is `chan names`.}
        returns {A list of channel names.}
        see {{chan names} open close}
        argument PATTERN {
            type {glob pattern}
            optional
            summary {A pattern for the names.}
        }
        example {lsort [file channels std*]} {stderr stdin stdout}
        error {file channels a b} {wrong # args: should be "file channels ?pattern?"} {TCL WRONGARGS}
    }

    subcommand system {
        synopsis {file system NAME}
        summary {Gives the file system of a path.}
        description {Gives a list of the kind of the file system and its name. In the root folder it is `native root` for each path. In host mode on Windows the name is the type of the volume, such as `native NTFS`.}
        returns {A list of two words.}
        see {{file volumes}}
        argument NAME {
            type path
            summary {The path.}
        }
        example {file system n.txt} {native root}
        error {file system a b} {wrong # args: should be "file system name"} {TCL WRONGARGS}
        error {file system ""} {unrecognised path} {TCL LOOKUP FILESYSTEM {}} -note {The empty path is in no file system.}
    }

    subcommand volumes {
        synopsis {file volumes}
        summary {Gives the volumes of the file system.}
        description {Gives the list of the volumes: the drives, such as `C:/ D:/`, in host mode on Windows, and `/` in the root folder and on Linux and macOS.}
        returns {A list of volumes.}
        see {{file system}}
        example {file volumes} / -tcl 8.6
        example {file volumes} {//zipfs:/ /} -tcl 9.1
        error {file volumes a} {wrong # args: should be "file volumes"} {TCL WRONGARGS}
    }
}
