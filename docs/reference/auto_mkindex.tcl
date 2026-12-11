# The command reference: auto_mkindex. The format is in
# docs/dev/reference-format.md.

command auto_mkindex {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,file,channels}
    setup {
        # Writes a file, and makes its folder.
        proc w {path text} {file mkdir [file dirname $path]; set f [open $path w]; puts -nonewline $f $text; close $f}
        # Gives the lines of a file that set auto_index.
        proc sets {path} {set f [open $path]; set t [read $f]; close $f; lsearch -all -inline [split $t \n] set*}
    }
    synopsis {auto_mkindex DIR ?PATTERN ...?}
    synopsis {auto_mkindex_parser::command NAME ARGS BODY}
    summary {Writes the tclIndex file of a folder for auto_load.}
    description {
        Writes the file `tclIndex` in the folder DIR, for [auto_load](cmd:auto_load). Each file of DIR that matches a glob PATTERN, by default `*.tcl`, is read as text with the encoding utf-8, and no command of it runs. The index has a line `set auto_index(NAME) SCRIPT` for each command that a file defines, where SCRIPT sources the file from the variable `dir`. `auto_load` reads the index of each folder of `auto_path` when a script calls a command that does not exist.

        The parse goes through the commands of each file, and skips the comments:

        - `proc NAME ARGS BODY` defines NAME.
        - `namespace eval NS BODY` parses BODY in the namespace NS, so `proc up` in `namespace eval ::tools` defines `::tools::up`.
        - `namespace ensemble create` defines the command of the namespace, or the name of its option `-command`.
        - Each other command is skipped. A `proc` inside another command, such as `set x [proc p {} {}]`, is not in the index.

        A global name is in the index with no leading `::`, and a name in a namespace with its full name.

        `auto_mkindex_parser::command` adds a handler for the command NAME of the files. The parse then calls the handler, a procedure with ARGS and BODY in the namespace `auto_mkindex_parser`, with the words of each such command. The handler can append lines to the variable `index` of that namespace, and `auto_mkindex_parser::fullname NAME` gives the full name of a `proc NAME` at that place of the parse.

        The commands exist with the capability `package`, and `auto_mkindex` needs `file` and `channels` when it runs. The setup of the examples makes the procs `w`, which writes a file, and `sets`, which gives the lines of a file that start with `set`.
    }
    returns {An empty string.}
    names {auto_mkindex_parser::command auto_mkindex_parser::fullname auto_mkindex_parser::slavehook auto_mkindex_parser::childhook}
    difference {Tcl parses the files in a safe child interpreter. ztcl reads each file as text and runs none of its commands, so the setup commands of `auto_mkindex_parser::slavehook`, or `auto_mkindex_parser::childhook` in Tcl 9.1, are kept and run nowhere.}
    see {auto_load pkg_mkIndex tclPkgUnknown}
    argument DIR {
        type {folder path}
        summary {The folder of the files and of the index.}
    }
    argument PATTERN {
        type {glob pattern}
        optional
        repeats
        default *.tcl
        summary {The files of DIR to read.}
    }
    example {
        w lib/a.tcl "proc greet {n} {return \"hi \$n\"}\n# proc skipped {} {}\n"
        auto_mkindex lib
        sets lib/tclIndex
    } {{set auto_index(greet) [list source -encoding utf-8 [file join $dir a.tcl]]}}
    example {
        lappend auto_path [file join [pwd] lib]
        greet Ann
    } {hi Ann} -note {The call of a missing command loads it through auto_load.}
    example {
        w ns/t.tcl "namespace eval ::tools {\n    namespace export up\n    proc up {s} {string toupper \$s}\n    namespace ensemble create\n}\n"
        auto_mkindex ns *.tcl
        sets ns/tclIndex
    } {{set auto_index(::tools::up) [list source -encoding utf-8 [file join $dir t.tcl]]} {set auto_index(tools) [list source -encoding utf-8 [file join $dir t.tcl]]}}
    example {
        auto_mkindex_parser::command myproc {name args body} {
            variable index
            append index "set auto_index($name) mine\n"
        }
        w my/m.tcl "myproc zap {} {}\n"
        auto_mkindex my
        sets my/tclIndex
    } {{set auto_index(zap) mine}} -note {A handler for the command myproc of the files.}
    error {auto_mkindex} {wrong # args: should be "auto_mkindex dir ?arg ...?"} {TCL WRONGARGS}
    error {auto_mkindex nosuch} {couldn't open "nosuch/tclIndex": no such file or directory} {POSIX ENOENT {no such file or directory}} -note {A folder that does not exist has no file to read, and the write of the index fails.}
    error {auto_mkindex_parser::command x} {wrong # args: should be "auto_mkindex_parser::command name arglist body"} {TCL WRONGARGS}
}
