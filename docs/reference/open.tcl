# The command reference: open. The format is in
# docs/dev/reference-format.md.

command open {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file}
    synopsis {open NAME ?ACCESS? ?PERMISSIONS?}
    summary {Opens a file or a command pipeline, and gives the name of its channel.}
    description {
        Opens the file NAME and gives a new channel name, such as `file5`. Read and write the channel with `gets`, `read`, and `puts`, and close it with `close`. A path is relative to the working folder. In a root folder (`ztcl --root DIR`), each path stays inside that folder, and a path that leaves it is an error.

        ACCESS is a mode letter or a list of flags. The mode letters are:

        - `r`: read a file that exists. The default.
        - `r+`: read and write a file that exists, from its start.
        - `w`: write a new file, or empty a file that exists.
        - `w+`: as `w`, and also read.
        - `a`: write at the end of a file, and make it when it does not exist.
        - `a+`: as `a`, and also read.

        A `b` after the letter, such as `rb` or `wb`, opens the channel in binary mode: the encoding `binary` and the translation `lf`. A list of flags has one of `RDONLY`, `WRONLY`, and `RDWR`, and any of `APPEND`, `BINARY`, `CREAT`, `EXCL`, `NOCTTY`, `NONBLOCK`, and `TRUNC`, as in `{WRONLY CREAT EXCL}`.

        PERMISSIONS is the mode of a file that `open` makes, 0666 by default, less the mask of the process.

        A new channel reads and writes UTF-8 on each platform. Its translation is `auto` for reading, and for writing the line end of the platform: `\r\n` on Windows and `\n` elsewhere, as tclsh does. `fconfigure` changes both.

        A NAME that starts with `|` is a command pipeline, as for `exec`: the channel writes to the standard input of the commands and reads their output. A pipeline needs the capability `exec`, and its processes are outside the root folder and outside each limit. The words `-vm VM` at the start of the pipeline run it in a guest of `ztcl::vm`, as `exec -vm` does.

        A new interpreter has no `open`: the host turns on the capability `channels`.
    }
    returns {The name of the new channel.}
    see {close gets read puts fconfigure readFile writeFile exec chan}
    argument NAME {
        type path
        summary {The path of the file, or `|` and a command pipeline.}
    }
    argument ACCESS {
        type {mode or list of flags}
        optional
        default r
        summary {How the channel opens the file: a mode such as `w`, or flags such as `{WRONLY CREAT}`.}
    }
    argument PERMISSIONS {
        type integer
        optional
        default 0666
        summary {The permission bits of a new file, where a leading 0 is octal in each release.}
    }
    example {set f [open notes.txt w]; puts $f "buy milk"; close $f} {}
    example {set f [open notes.txt]; set t [gets $f]; close $f; set t} {buy milk}
    example {set f [open notes.txt a]; puts $f "buy bread"; close $f; set f [open notes.txt]; set t [read $f]; close $f; set t} "buy milk\nbuy bread\n"
    example {set f [open notes.txt r+]; seek $f 0 end; puts $f eggs; seek $f 0; set n [llength [split [read -nonewline $f] \n]]; close $f; set n} 3
    example {set f [open log.txt {WRONLY CREAT}]; close $f; file exists log.txt} 1
    example {set f [open notes.txt rb]; set c [fconfigure $f -encoding]; close $f; set c} binary -tcl 8.6
    example {set f [open notes.txt rb]; set c [fconfigure $f -encoding]; close $f; set c} iso8859-1 -tcl 9.1
    example {string match file* [set f [open notes.txt]]} 1
    error {open nope.txt} {couldn't open "nope.txt": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {open new.txt {WRONLY CREAT EXCL}; open new.txt {WRONLY CREAT EXCL}} {couldn't open "new.txt": file already exists} {POSIX EEXIST {file already exists}} -note {EXCL with CREAT asks for a new file.} -tcl 8.6
    error {open new.txt {WRONLY CREAT EXCL}; open new.txt {WRONLY CREAT EXCL}} {couldn't open "new.txt": file exists} {POSIX EEXIST {file exists}} -note {EXCL with CREAT asks for a new file.} -tcl 9.1
    error {open ../out.txt w} {couldn't open "../out.txt": permission denied} {POSIX EACCES {permission denied}} -note {The path leaves the root folder.}
    error {open notes.txt rw} {illegal access mode "rw"} NONE
    error {open notes.txt {RDONLY BOGUS}} {invalid access mode "BOGUS": must be APPEND, BINARY, CREAT, EXCL, NOCTTY, NONBLOCK, RDONLY, RDWR, TRUNC, or WRONLY} {TCL OPENMODE INVALID} -tcl 9.1
    error {open notes.txt {RDONLY BOGUS}} {invalid access mode "BOGUS": must be RDONLY, WRONLY, RDWR, APPEND, BINARY, CREAT, EXCL, NOCTTY, NONBLOCK, or TRUNC} {TCL LOOKUP INDEX flag} -tcl 8.6
    error {open notes.txt APPEND} {access mode must include either RDONLY, WRONLY, or RDWR} NONE -tcl 8.6
    error {open notes.txt APPEND} {access mode must include either RDONLY, RDWR, or WRONLY} NONE -tcl 9.1
    error {open notes.txt w abc} {expected integer but got "abc"} {TCL VALUE NUMBER} -tcl 9.1
    error {open notes.txt w abc} {expected integer but got "abc"} {TCL VALUE INTEGER} -tcl 8.6
    error {open "|echo hi"} {couldn't open "|echo hi": command pipelines are not available} NONE -note {The `ztcl` program of this page has no capability exec.}
    error {open} {wrong # args: should be "open fileName ?access? ?permissions?"} {TCL WRONGARGS}
}
