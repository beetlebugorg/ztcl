# The command reference: tcl::tm::path. The format is in
# docs/dev/reference-format.md.

command tcl::tm::path {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,file,channels}
    setup {foreach p [tcl::tm::path list] {tcl::tm::path remove $p}}
    synopsis {tcl::tm::path SUBCOMMAND ?PATH ...?}
    synopsis {tcl::tm::roots ROOTS}
    summary {Sets the folders where package require looks for Tcl modules.}
    description {
        The module path: the list of folders where `package require` looks for Tcl modules. A Tcl module is one file `NAME-VERSION.tm`, such as `note-1.2.tm`, that `package require` sources. Each `::` of the package name is a folder below a folder of the path: the module `jot::note` version 1.2 is the file `jot/note-1.2.tm`. The file must call `package provide`.

        The handler of [package unknown](cmd:package unknown), `tcl::tm::UnknownHandler`, looks in each folder of the path first. For each module file of the name, it adds an `ifneeded` script that sources the file with the encoding utf-8. When no file fits the requirements, it calls the handler before it, [tclPkgUnknown](cmd:tclPkgUnknown), which reads the `pkgIndex.tcl` files of `auto_path`. A file whose version is not a valid version is skipped.

        `tcl::tm::roots` adds the folders of Tcl modules below each root of the list ROOTS: `ROOT/tclX/site-tcl` and `ROOT/tclX/X.Y` for each minor version Y from 0 up to the version of Tcl, such as `ROOT/tcl9/9.0` and `ROOT/tcl9/9.1`. With the capability `file`, each root is first a full path. It goes through the checks of `add`.

        The path of the `ztcl` program is empty at the start. The commands exist with the capability `package`, and a search of the folders needs the capability `file` when it runs. A subcommand has no short form, and the errors of the commands have `-errorcode NONE`. The setup of the examples empties the path.
    }
    returns {The result of the subcommand.}
    names {tcl::tm::roots tcl::tm::UnknownHandler}
    see {{package require} {package unknown} tclPkgUnknown}
    example {
        file mkdir mods/jot
        set f [open mods/jot/note-1.2.tm w]
        puts $f {package provide jot::note 1.2}
        close $f
        tcl::tm::path add [file join [pwd] mods]
        package require jot::note
    } 1.2
    example {tcl::tm::path remove {*}[tcl::tm::path list]; tcl::tm::roots /r; lmap p [tcl::tm::path list] {file tail $p}} {site-tcl 9.0 9.1} -tcl 9.1
    example {tcl::tm::path remove {*}[tcl::tm::path list]; tcl::tm::roots /r; lmap p [tcl::tm::path list] {file tail $p}} {site-tcl 8.0 8.1 8.2 8.3 8.4 8.5 8.6} -tcl 8.6
    error {tcl::tm::path bogus} {unknown or ambiguous subcommand "bogus": must be add, list, or remove} NONE
    error {tcl::tm::path l} {unknown or ambiguous subcommand "l": must be add, list, or remove} NONE -note {A subcommand has no short form.}
    error {tcl::tm::roots /r /s} {wrong # args: should be "::tcl::tm::roots paths"} NONE

    subcommand add {
        synopsis {tcl::tm::path add ?PATH ...?}
        summary {Puts folders at the head of the module path.}
        description {
            Puts each PATH at the head of the module path, in the order of the arguments, so the last PATH comes first. A PATH that is in the path already does not move.

            A PATH that is a folder above or below a folder of the path is an error, such as `/a/x` with `/a`, and then no PATH goes in. The folders need not exist. A call with no PATH leaves the path as it is.
        }
        returns {An empty string.}
        see {{tcl::tm::path remove} {tcl::tm::path list}}
        argument PATH {
            type {folder path}
            optional
            repeats
            summary {A folder to add.}
        }
        example {tcl::tm::path add /a /b; tcl::tm::path list} {/b /a}
        example {tcl::tm::path add /c /a; tcl::tm::path list} {/c /b /a} -note {/a is in the path already.}
        example {tcl::tm::path add} {}
        error {tcl::tm::path add /a; tcl::tm::path add /a/x} {/a/x is subdirectory of existing module path /a.} NONE
        error {tcl::tm::path add /p/q; tcl::tm::path add /p} {/p is ancestor of existing module path /p/q.} NONE
    }

    subcommand remove {
        synopsis {tcl::tm::path remove ?PATH ...?}
        summary {Removes folders from the module path.}
        description {
            Removes each PATH from the module path. A PATH that is not in the path is no error. The `ifneeded` scripts of modules that the handler found before stay.
        }
        returns {An empty string.}
        see {{tcl::tm::path add} {tcl::tm::path list}}
        argument PATH {
            type {folder path}
            optional
            repeats
            summary {A folder to remove.}
        }
        example {tcl::tm::path add /a /b; tcl::tm::path remove /a /zz; tcl::tm::path list} /b
        example {tcl::tm::path remove} {}
        noerrors {Each PATH is valid, also one that is not in the path.}
    }

    subcommand list {
        synopsis {tcl::tm::path list}
        summary {Gives the folders of the module path.}
        description {
            Gives the folders of the module path, in the order of the search.
        }
        returns {A list of folder paths, maybe empty.}
        see {{tcl::tm::path add}}
        example {tcl::tm::path list} {}
        example {tcl::tm::path add /a /b; tcl::tm::path list} {/b /a}
        error {tcl::tm::path list x} {wrong # args: should be "::tcl::tm::path list"} NONE
    }
}
