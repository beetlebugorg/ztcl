# The command reference: tcl::LibraryScript. The format is in
# docs/dev/reference-format.md.

command tcl::LibraryScript {
    area interps
    since 1.0.0-beta.20
    capability package
    flags {--allow package}
    synopsis {tcl::LibraryScript}
    summary {Gives the text of the library script of ztcl.}
    description {
        The library script of ztcl defines the procs of the library of Tcl, such as `tclPkgUnknown` and `tcl::IsSafe`. The Safe Base evaluates this text in a safe interpreter, which can read no file, so the safe interpreter gets the same procs as its parent.
    }
    returns {The text of the library script.}
    difference {Tcl has no such command: a safe interpreter of Tcl sources `init.tcl` through the file commands that the Safe Base gives it.}
    see {safe::interpCreate package}
    example {string match *IsSafe* [tcl::LibraryScript]} {1}
    error {tcl::LibraryScript x} {wrong # args: should be "tcl::LibraryScript"} {TCL WRONGARGS}
}
