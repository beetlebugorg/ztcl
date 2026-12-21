# The command reference: auto_execok. The format is in
# docs/dev/reference-format.md.

command auto_execok {
    area system
    since 1.0.0-beta.2
    capability exec
    flags {--allow exec,file}
    setup {
        # A shell of the host: /bin/sh, or cmd.exe on Windows. In host mode the separator of Windows is a backslash.
        set shell [expr {[file separator] eq "/" ? "/bin/sh" : "cmd.exe"}]
    }
    synopsis {auto_execok NAME}
    summary {Gives the full path of the program that exec runs for a program word.}
    description {
        Gives a list with one element, the full host path of the program that `exec` runs for the word NAME, or an empty string when `exec` gives an error for NAME. The lookup is the lookup of `exec`: a word with a path separator must be a full path, and a bare name goes through the `PATH` of the environment of `exec`, or `/usr/bin:/bin` when it has none. When that environment came from the host, it is the array `env` as it is at the call, so after `set env(PATH) ...` both `exec` and `auto_execok` search the new folders. The allowlist of the embedder (`--exec-allow`) applies, so a program that the list does not have gives an empty string. On Windows a bare name gets each extension of `PATHEXT`, or `.COM` and `.EXE`, and the system folder is the `PATH` when the environment has none. The path has `/` at the level 8.6 and `\` at the level 9.1 there. An empty NAME gives an empty string.

        Each call does the lookup again, and no `auto_execs` array exists. With the capability `package` and no `exec`, `auto_execok` is the proc of the Tcl library, which looks in the folders of `env(PATH)` with `file executable`.

        The setup of the examples picks `/bin/sh`, or `cmd.exe` on Windows, as `shell`.
    }
    returns {A list with one full path, or an empty string.}
    see {exec auto_load}
    difference {Tcl keeps each result in the array `auto_execs` until `auto_reset`. On Windows, Tcl also gives the command line of `cmd.exe` for a command of the shell, such as `dir`, and looks in the current folder.}
    argument NAME {
        type {program word}
        summary {The first word of a program of `exec`: a bare name or a full path.}
    }
    example {llength [auto_execok $shell]} 1
    example {file exists [lindex [auto_execok $shell] 0]} 1
    example {auto_execok nosuchprogram_zz} {}
    example {auto_execok bin/prog} {} -note {A relative path is an error of exec, so the result is empty.}
    example {auto_execok ""} {}
    error {auto_execok} {wrong # args: should be "auto_execok name"} {TCL WRONGARGS}
    error {auto_execok a b} {wrong # args: should be "auto_execok name"} {TCL WRONGARGS}
}
