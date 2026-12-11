# The command reference: tcl::build-info. The format is in
# docs/dev/reference-format.md.

command tcl::build-info {
    area strings
    since 1.0.0-beta.19
    tcl 9.1
    synopsis {tcl::build-info ?FIELD?}
    summary {Gives how the interpreter was built, as Tcl 9 does.}
    description {
        With no FIELD, gives the patch level, a `+`, the commit, and the tags of the build after dots, as in `9.1.0+git-COMMIT.zig-0017.static`. The commit is the one of the build option `-Dcommit`, or `ztcl-` and the version of ztcl.

        With a FIELD, gives its value: `patchlevel` and `version` as `info patchlevel` and `info tclversion`, `commit`, `compiler` (`zig-` and the version of Zig in 4 digits), `ilp32` (1 on a 32-bit target), and `static` (1). Each other name, such as `debug`, `gcc`, `msvc`, `no-deprecate`, or `no-thread`, gives 0, as Tcl does for a field that does not apply. The values agree with `tcl::pkgconfig`.

        The command exists only while the interpreter follows Tcl 9.1. It needs no capability.
    }
    returns {The build string, or the value of one field.}
    see {tcl::pkgconfig info}
    argument FIELD {
        type {field name}
        optional
        summary {The field to give.}
    }
    example {tcl::build-info version} 9.1
    example {tcl::build-info static} 1
    example {tcl::build-info no-deprecate} 0
    example {tcl::build-info nope} 0
    error {tcl::build-info a b} {wrong # args: should be "tcl::build-info ?option?"} {TCL WRONGARGS}
}
