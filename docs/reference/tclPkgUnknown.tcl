# The command reference: tclPkgUnknown. The format is in
# docs/dev/reference-format.md.

command tclPkgUnknown {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,file,channels}
    synopsis {tclPkgUnknown NAME ?REQUIREMENT ...?}
    synopsis {tclPkgSetup DIR NAME VERSION FILES}
    synopsis {tclLog MESSAGE}
    summary {Reads the pkgIndex.tcl files of auto_path for package require.}
    description {
        The handler of [package unknown](cmd:package unknown) for the `pkgIndex.tcl` files. `package require` calls it, through the handler of Tcl modules, when no `ifneeded` script fits. It reads the folders of `auto_path` from the last one to the first one, as Tcl does. In each folder it sources the file `pkgIndex.tcl` of each folder in it, and then the file of the folder itself. So for a package that two folders have in the same version, the first folder of `auto_path` wins. When a file adds a folder to `auto_path`, the same call reads that folder too. Each call sources each file again. The calls of `package ifneeded` in the files then give `package require` the scripts of the packages.

        A `pkgIndex.tcl` file runs in a procedure, with the variable `dir` set to the path of its folder, so its other variables stay local. A file that fails is no error: `tclLog` writes the message `error reading package index file FILE: MESSAGE`, and the search goes on. NAME and the requirements do not change which files it reads. The result is an empty string.

        `tclPkgSetup` is the script of a lazy index of [pkg_mkIndex](cmd:pkg_mkIndex#-lazy). FILES is a list of items `{FILE TYPE COMMANDS}`, with TYPE `source` or `load`. For each command of an item, it sets `auto_index(COMMAND)` to the script that sources or loads the file in DIR, and then it provides the package. The first call of such a command loads the file through [auto_load](cmd:auto_load).

        `tclLog` writes MESSAGE and a newline on the channel stderr, and a failed write is no error.

        The commands exist with the capability `package`. With no capability `file`, `tclPkgUnknown` reads no file.
    }
    returns {An empty string. `tclPkgSetup` gives an empty string too.}
    names {tclPkgUnknown tclPkgSetup tclLog}
    see {{package unknown} {package ifneeded} pkg_mkIndex tcl::tm::path auto_load}
    argument NAME {
        type {package name}
        summary {The name of the package that package require looks for.}
    }
    argument REQUIREMENT {
        type {version requirement}
        optional
        repeats
        summary {The requirements of the package, which the handler does not use.}
    }
    argument DIR {
        type {folder path}
        summary {For tclPkgSetup, the folder of the files.}
    }
    argument VERSION {
        type version
        summary {For tclPkgSetup, the version that it provides.}
    }
    argument FILES {
        type {list of items FILE TYPE COMMANDS}
        summary {For tclPkgSetup, the files of the package and the commands of each.}
    }
    argument MESSAGE {
        type string
        summary {For tclLog, the text to write.}
    }
    example {
        file mkdir lib/jot
        set f [open lib/jot/pkgIndex.tcl w]
        puts $f {package ifneeded jot 1.2 [list package provide jot 1.2]}
        close $f
        lappend auto_path [file join [pwd] lib]
        package require jot
    } 1.2 -note {The handler finds the file in lib/jot, a folder of a folder of auto_path.}
    example {
        file mkdir idx/n
        set f [open idx/n/pkgIndex.tcl w]
        puts $f {incr ::reads; set ::where $dir}
        close $f
        lappend auto_path [file join [pwd] idx]
        tclPkgUnknown n
        tclPkgUnknown n
        list $::reads [file tail $::where]
    } {2 n} -note {Each call reads the file again, and the variable dir of the file is its folder.}
    example {
        tclPkgSetup lib/z zz 1.0 {{zz.tcl source {zzcmd zzother}}}
        list [package provide zz] $auto_index(zzcmd)
    } {1.0 {source lib/z/zz.tcl}}
    example {tclPkgUnknown nosuch 1.0} {}
    error {tclPkgUnknown} {wrong # args: should be "tclPkgUnknown name ?arg ...?"} {TCL WRONGARGS}
    error {tclPkgSetup lib zz 1.0} {wrong # args: should be "tclPkgSetup dir pkg version files"} {TCL WRONGARGS}
    error {tclLog} {wrong # args: should be "tclLog msg"} {TCL WRONGARGS}
}
