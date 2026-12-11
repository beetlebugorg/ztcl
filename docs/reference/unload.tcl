# The command reference: unload. The format is in
# docs/dev/reference-format.md.

command unload {
    area interps
    since 1.0.0-beta.11
    capability package
    flags {--allow package}
    synopsis {unload ?-nocomplain? ?-keeplibrary? ?--? FILE ?PACKAGE? ?INTERP?}
    summary {Checks a request to unload a library, and unloads nothing.}
    description {
        In Tcl, `unload` takes the commands of a library of `load` out of an interpreter, and then the library out of the process. A package of ztcl is a script or a built-in module, and a C package of `load` stays in the process, so ztcl has no library to unload. The command checks its words as Tcl does, and gives the error of Tcl for a library that was never loaded.

        With an empty FILE, PACKAGE names a package that is in the program, and the error says that it cannot be unloaded. With `-nocomplain`, each of these errors gives an empty string. `-keeplibrary` changes nothing. INTERP is the path of a child interpreter, and it must exist.
    }
    returns {An empty string with `-nocomplain`; else an error.}
    difference {ztcl unloads no library. In Tcl, `unload` runs the unload function of a library of `load`.}
    see {package}
    argument FILE {
        type {file name}
        summary {The file of the library, or an empty string.}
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
        summary {The interpreter to unload the library from.}
    }
    example {unload -nocomplain {} Unknown} {}
    error {unload {}} {must specify either file name or package name} {TCL OPERATION UNLOAD NOLIBRARY} -tcl 8.6
    error {unload {}} {must specify either file name or prefix} {TCL OPERATION UNLOAD NOLIBRARY} -tcl 9.1
    error {unload {} Unknown} {package "Unknown" is loaded statically and cannot be unloaded} {TCL OPERATION UNLOAD STATIC} -tcl 8.6
    error {unload {} Unknown} {library with prefix "Unknown" is loaded statically and cannot be unloaded} {TCL OPERATION UNLOAD STATIC} -tcl 9.1
    error {unload lib.so} {file "lib.so" has never been loaded} {TCL OPERATION UNLOAD NEVERLOADED}
    error {unload -bad lib.so} {bad option "-bad": must be -nocomplain, -keeplibrary, or --} {TCL LOOKUP INDEX option -bad}
}
