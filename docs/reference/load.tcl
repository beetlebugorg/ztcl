# The command reference: load. The format is in
# docs/dev/reference-format.md.

command load {
    area interps
    since 1.0.0-beta.17
    capability package
    flags {--allow package}
    synopsis {load ?-global? ?-lazy? ?--? FILE ?PACKAGE? ?INTERP?}
    summary {Loads a C package into an interpreter, in a build with the loader of C packages.}
    description {
        In Tcl, `load` opens the shared library FILE and runs the init function of PACKAGE in the interpreter. A build of ztcl with `-Dcext` and the capability `cext` has that loader. With no such loader, the command checks its words as Tcl does and gives the errors of Tcl: no package is in the program, so a load by name fails, and a load of a file fails with the reason.

        Options come only before the last word, as in Tcl: `load -global` takes `-global` as the file. With no PACKAGE, the name of the package comes from the tail of FILE, less a `lib` at its start, up to the first character that is not a letter or `_`. INTERP is the path of a child interpreter, and it must exist.
    }
    returns {The result of the init function of the package.}
    difference {With no loader of C packages, ztcl loads no file.}
    see {unload package}
    argument FILE {
        type {file name}
        summary {The file of the library, or an empty string for a package in the program.}
    }
    argument PACKAGE {
        type {package name}
        optional
        summary {The name of the package.}
    }
    argument INTERP {
        type {interp path}
        optional
        default {the current interpreter}
        summary {The interpreter to load the package into.}
    }
    example {catch {load {} Unknown} msg; set msg} {package "Unknown" isn't loaded statically} -tcl 8.6 -note {No package is in the program, so a load by name fails.}
    example {catch {load {} Unknown} msg; set msg} {no library with prefix "Unknown" is loaded statically} -tcl 9.1 -note {No package is in the program, so a load by name fails.}
    error {load} {wrong # args: should be "load ?-global? ?-lazy? ?--? fileName ?packageName? ?interp?"} {TCL WRONGARGS} -tcl 8.6
    error load {wrong # args: should be "load ?-global? ?-lazy? ?--? fileName ?prefix? ?interp?"} {TCL WRONGARGS} -tcl 9.1
    error {load -global {}} {must specify either file name or package name} {TCL OPERATION LOAD NOLIBRARY} -tcl 8.6
    error {load -global {}} {must specify either file name or prefix} {TCL OPERATION LOAD NOLIBRARY} -tcl 9.1
    error {load {} Unknown} {package "Unknown" isn't loaded statically} {TCL OPERATION LOAD NOTSTATIC} -tcl 8.6
    error {load {} Unknown} {no library with prefix "Unknown" is loaded statically} {TCL OPERATION LOAD NOTSTATIC} -tcl 9.1
    error {load -abc foo} {bad option "-abc": must be -global, -lazy, or --} {TCL LOOKUP INDEX option -abc}
    error {load -global} {couldn't figure out package name for -global} {TCL OPERATION LOAD WHATPACKAGE} -tcl 8.6
    error {load -global} {cannot figure out prefix for -global} {TCL OPERATION LOAD WHATLIBRARY} -tcl 9.1
}
