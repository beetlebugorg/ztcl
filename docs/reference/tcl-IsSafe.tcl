# The command reference: tcl::IsSafe. The format is in
# docs/dev/reference-format.md.

command tcl::IsSafe {
    area interps
    since 1.0.0-beta.20
    capability package
    flags {--allow package}
    synopsis {tcl::IsSafe}
    summary {Tells whether the current interpreter is a safe interpreter.}
    description {
        The library scripts of Tcl call `tcl::IsSafe` before they read a file: a safe interpreter reads no file, so they skip that check. The command gives 1 when the interpreter has the command `interp` and `interp issafe` gives 1. Else it gives 0.

        The command is a proc of the library of ztcl, which the capability `package` loads.
    }
    returns {1 in a safe interpreter, else 0.}
    see {interp safe::interpCreate}
    example {tcl::IsSafe} {0}
    error {tcl::IsSafe x} {wrong # args: should be "tcl::IsSafe"} {TCL WRONGARGS}
}
