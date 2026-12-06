# The command reference: exit. The format is in
# docs/dev/reference-format.md.

command exit {
    area system
    since 1.0.0-beta.1
    flags {--tclsh}
    synopsis {exit ?CODE?}
    summary {Ends the program with an exit code.}
    description {
        Ends the program with CODE, or 0 with no CODE. The output of `puts` goes out first. The code that the host gets is the low 8 bits of CODE, so `exit 256` is 0, `exit 300` is 44, and `exit -1` is 255. `catch` does not stop `exit`, and no code after it runs.

        The interpreter of a library has no `exit`: an embedder that wants it registers its own command, and the host gets the code from it. The `ztcl` program has `exit` with `--tclsh`, for a program that `ztcl build` makes, and with the name `tclsh`, `tclsh9.1`, or `tclsh8.6`. A `ztcl` program with no `--tclsh` has no `exit`, and a child interp of `interp create` has none either. libztcl, the library with the C API of Tcl, gives `exit` to each interp of `Tcl_CreateInterp`.

        The examples run with `--tclsh`, and no example calls `exit` with a valid code, since that ends the run of the examples.
    }
    returns {No result, since the program ends.}
    see {error interp}
    difference {A child interp of Tcl has `exit`, and it ends the whole process. A child interp of ztcl has no `exit`.}
    difference {The `-errorcode` of a CODE that is not an integer is `NONE`, where Tcl has `TCL VALUE NUMBER`.}
    argument CODE {
        type integer
        default 0
        optional
        summary {The exit code of the program.}
    }
    example {info commands exit} exit
    example {list [catch {exit x} m] $m} {1 {expected integer but got "x"}}
    error {exit x} {expected integer but got "x"} NONE
    error {exit 1.5} {expected integer but got "1.5"} NONE
    error {exit 1 2} {wrong # args: should be "exit ?returnCode?"} {TCL WRONGARGS}
}
