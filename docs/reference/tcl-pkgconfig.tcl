# The command reference: tcl::pkgconfig. The format is in
# docs/dev/reference-format.md.

command tcl::pkgconfig {
    area strings
    since 1.0.0-beta.17
    synopsis {tcl::pkgconfig list}
    synopsis {tcl::pkgconfig get KEY}
    summary {Gives the build keys of the interpreter, as Tcl does.}
    description {
        `tcl::pkgconfig list` gives the keys of the build. `tcl::pkgconfig get KEY` gives the value of one key. A subcommand takes a unique prefix. The paths of an install are empty, because ztcl is one program. The command needs no capability.
    }
    returns {The list of keys, or the value of one key.}
    see {zlib::pkgconfig}
    example {tcl::pkgconfig get threaded} 1
    error {tcl::pkgconfig get nope} {key not known} {TCL LOOKUP CONFIG nope}
}
