# The command reference: auto_load. The format is in
# docs/dev/reference-format.md.

command auto_load {
    area interps
    since 1.0.0-beta.1
    capability package
    flags {--allow package,file,channels}
    synopsis {auto_load COMMAND ?NAMESPACE?}
    synopsis {auto_load_index}
    synopsis {auto_reset}
    synopsis {auto_qualify COMMAND NAMESPACE}
    summary {Defines a missing command from the scripts of the array auto_index.}
    description {
        Looks up COMMAND in the global array `auto_index` and runs the script of its element at the global level, such as `source lib/a.tcl`. The result is 1 when the command exists after the script, and else 0. The names that it looks up are the names of `auto_qualify COMMAND NAMESPACE`, in order, each also with and without a leading `::`, and then COMMAND as it is given. When no element fits, it reads the `tclIndex` files of `auto_path` with `auto_load_index`, and looks again.

        The command `unknown` calls `auto_load` for each command that does not exist, with the namespace of the call. A missing command with an element in `auto_index` then loads at its first call, and the call goes on. A command that `auto_load` cannot define gives the error `invalid command name`.

        The elements of `auto_index` come from the `tclIndex` files of [auto_mkindex](cmd:auto_mkindex), from `tclPkgSetup` in the lazy `pkgIndex.tcl` files of [pkg_mkIndex](cmd:pkg_mkIndex#-lazy), and from a script that sets them itself. At the start, the commands of the safe package, such as `safe::interpCreate`, and `parray` are in it.

        The other commands:

        - `auto_load_index` sources the file `tclIndex` of each folder of `auto_path`, with the variable `dir` set to the folder. It reads the files once for each value of `auto_path`, and gives 1 when it read a file, and else 0.
        - `auto_reset` empties `auto_index` and puts back the commands of the library. The next search reads the `tclIndex` and `pkgIndex.tcl` files again. Commands that the scripts defined stay.
        - `auto_qualify COMMAND NAMESPACE` gives the names to look up for COMMAND in NAMESPACE, in order. A run of three or more colons is `::`. A name that starts with `::` is the global name. Each other name is first the name in NAMESPACE, and then the global name.
        - `auto_import PATTERN` defines the commands of `auto_index` that PATTERN of `namespace import` names, such as `lib::*`, in the namespace of the pattern, as in Tcl. `namespace import` calls it first. A PATTERN with no namespace loads nothing.

        The commands exist with the capability `package`. A search of the `tclIndex` files needs the capability `file` when it runs.
    }
    returns {1 when the command exists after the call, and else 0. `auto_qualify` gives a list of names.}
    names {auto_load auto_load_index auto_reset auto_qualify auto_import}
    see {auto_mkindex pkg_mkIndex tclPkgUnknown}
    argument COMMAND {
        type {command name}
        summary {The command to define.}
    }
    argument NAMESPACE {
        type {namespace name}
        optional
        default {the global namespace}
        summary {The namespace of the call, for a name that is not global.}
    }
    example {set auto_index(hello) {proc hello {} {return hi}}; auto_load hello} 1
    example {hello} hi
    example {auto_load nosuch} 0
    example {set auto_index(late) {proc late {} {return loaded}}; late} loaded -note {The call of the missing command loads it.}
    example {set auto_index(::ns::f) {namespace eval ns {proc f {} {return f}}}; auto_load f ::ns} 1
    example {set auto_index(::lib::pub) {namespace eval lib {namespace export pub; proc pub {} {return pub}}}; namespace import lib::*; pub} pub -note {`namespace import` loads the commands of the pattern from `auto_index`.}
    example {auto_qualify foo ::bar} {::bar::foo foo}
    example {auto_qualify a::foo ::bar} {::bar::a::foo ::a::foo}
    example {auto_qualify ::foo ::bar} foo
    example {auto_reset; info exists auto_index(hello)} 0
    example {expr {[info exists auto_index(::safe::interpCreate)] && [info exists auto_index(parray)]}} 1
    example {auto_load_index} 0 -note {auto_path has no folder with a tclIndex file.}
    error {auto_load} {wrong # args: should be "auto_load cmd ?namespace?"} {TCL WRONGARGS}
    error {auto_qualify foo} {wrong # args: should be "auto_qualify cmd namespace"} {TCL WRONGARGS}
    error {auto_load_index x} {wrong # args: should be "auto_load_index"} {TCL WRONGARGS}
    error {nosuchcmd} {invalid command name "nosuchcmd"} {TCL LOOKUP COMMAND nosuchcmd}
}
