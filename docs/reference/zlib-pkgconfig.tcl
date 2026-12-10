# The command reference: zlib::pkgconfig. The format is in
# docs/dev/reference-format.md.

command zlib::pkgconfig {
    area strings
    since 1.0.0-beta.17
    synopsis {zlib::pkgconfig list}
    summary {Gives the build keys of the zlib code.}
    description {
        `zlib::pkgconfig list` gives the keys of the build. The only key is `zlibVersion`. `zlib::pkgconfig get zlibVersion` gives its value. The command needs no capability. The package `zlib` has the version 2.0.1.
    }
    returns {The list of keys, or the value of one key.}
    see {zlib}
    example {zlib::pkgconfig list} zlibVersion
    error {zlib::pkgconfig} {wrong # args: should be "zlib::pkgconfig subcommand ?arg?"} {TCL WRONGARGS}
}
