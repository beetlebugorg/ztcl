# The command reference: exec. The format is in
# docs/dev/reference-format.md.

command exec {
    area system
    since 1.0.0-beta.1
    capability exec
    flags {--allow exec,file,channels}
    setup {
        # A shell of the host: /bin/sh, or cmd.exe on Windows. In host mode the separator of Windows is a backslash.
        set sh [expr {[file separator] eq "/" ? {/bin/sh -c} : {cmd.exe /c}}]
        # A program that reads one line and writes "got LINE".
        set echo [expr {[file separator] eq "/" ? {/bin/sh -c {read v; echo "got $v"}} : {cmd.exe /c {set /p v=& call echo got %v%}}}]
    }
    synopsis {exec ?-ignorestderr? ?-keepnewline? ?--? ARG ?ARG ...?}
    synopsis {exec ?-vm VM | -isolation LEVEL ?VM OPTION ...?? ?--? ARG ?ARG ...?}
    summary {Runs a pipeline of programs of the host and gives the output of the last one.}
    description {
        Runs a pipeline of host programs and gives the standard output of the last program, with its last newline removed. The words of ARG are the programs, their arguments, and the words of redirection. Each program runs directly from its words, with no shell, so a word such as `*` or `$HOME` goes to the program as it is.

        `exec` is not sandboxed. A program runs outside the root folder and outside the compute, memory, and nesting limits of the interpreter, with the full power of the user that runs the embedder. The command exists only with the capability `exec`. Turn it on only for scripts that you trust. `file` does not turn on `exec`. The embedder can give a list of the programs that a script can run (`--exec-allow`), the environment of each program (`--exec-env`, or the key `exec_env` of a project), and a time limit for each pipeline (`--exec-timeout`, or the key `exec_timeout` of a project). [Run programs](processes/) is the guide.

        These words of ARG are not arguments of a program:

        - `|` sends the output of a program to the input of the next one, and `|&` sends the error output too.
        - `< FILE`, `<< TEXT`, and `<@ CHANNEL` give the input of the first program: a file, a text, or a channel.
        - `> FILE`, `>> FILE`, and `>@ CHANNEL` get the output of the last program: a file, the end of a file, or a channel. `2>`, `2>>`, and `2>@` do the same for the error output, and `>&`, `>>&`, and `>&@` for both.
        - `2>@1` as the last word sends the error output with the output.
        - `&` as the last word runs the pipeline in the background and gives the list of the ids of its processes.

        A file of a redirection goes through the file policy of the interpreter, so it needs the capabilities `file` and `channels`.

        The first word of each program becomes one full host path before any process starts. A word with a path separator must be a full path. A bare name goes through the `PATH` of the environment of `exec`, or `/usr/bin:/bin` when it has none. On Windows a bare name gets each extension of `PATHEXT`, or `.COM` and `.EXE`, the system folder is the `PATH` when the environment has none, and a `.bat` or `.cmd` file is an error: run it with `cmd.exe /c`.

        The pipeline fails when a program ends with a code other than 0, when a signal or the time limit ends it, or when a program writes to its error output. The message of the error is the output and the error output, or `child process exited abnormally` when they are empty. The `-errorcode` is `CHILDSTATUS PID CODE` for a code, `CHILDKILLED PID SIGNAL MESSAGE` for a signal, and `NONE` for text on the error output.

        On Linux and macOS, `-vm VM` runs the pipeline in the running guest VM of `ztcl::vm`, through its agent. Each program of the pipeline runs in that one guest, and a bare name goes through the `PATH` of the guest. A redirection to a file opens the file on the host under the file policy of the interpreter, and the host copies the bytes. With no file capability, a redirection to a file is an error. `&` gives the process ids of the guest. `-isolation none` (the default) runs host programs, and `-isolation vm` runs the pipeline in a new guest for this call only and deletes the guest after it. With `-isolation vm`, the options `-image`, `-snapshot`, `-memory`, `-cpus`, `-net`, `-allow`, `-deny`, `-dns`, `-share`, `-kernel`, `-initrd`, and `-cmdline` go to `ztcl::vm create`. With no `-image`, `-snapshot`, or `-kernel`, the guest is of the image `ztcl-guest`. A guest of an image comes from the pool of booted guests when the embedder has one. Each `-share {HOST GUEST ?rw?}` goes at its folder `GUEST` of the guest. Both options need the capability `vm`: see [Linux guests](vm/). Windows has no `-vm` and no `-isolation`, so there the message of a bad option names only `-ignorestderr`, `-keepnewline`, and `--`.

        `exec` does not exist on WebAssembly or on arm64 Windows. The setup of the examples picks `/bin/sh -c`, or `cmd.exe /c` on Windows, as `sh`, and a program that reads one line as `echo`.
    }
    returns {The standard output of the last program, with the last newline removed, or the list of the process ids with `&`.}
    see {open pid auto_execok ztcl::pty}
    difference {ztcl gives an error for a relative program path such as `./configure`, because the path depends on the current folder. A runner with the name `tclsh`, `tclsh8.6`, or `tclsh9.1`, which a user picks to run a script of tclsh, runs the path from the current folder on Linux and macOS, as tclsh does. It does so only with no root folder and no list of allowed programs: a sandbox still gives the error.}
    difference {On Windows, Tcl looks for a program in the current folder and runs a `.bat` file. ztcl gives an error for a relative path and for a `.bat` or `.cmd` file.}
    difference {The options `-vm` and `-isolation` are from ztcl.}
    difference {The `-errorcode` of a bad option is `TCL LOOKUP INDEX option`, with no name of the option after it.}
    argument ARG {
        type {program, argument, or redirection}
        repeats
        summary {A word of the pipeline: a program, an argument of it, `|`, a redirection, or `&`.}
    }
    example {exec {*}$sh "echo hi"} hi
    example {exec {*}$sh "echo hi" | {*}$echo} {got hi}
    example {exec << milk {*}$echo} {got milk}
    example {exec {*}$sh "echo oops>&2" 2>@1} oops
    example {exec {*}$sh "echo oops>&2" |& {*}$echo} {got oops}
    example {
        exec {*}$sh "echo hi" > out.txt
        set f [open out.txt]
        set text [read $f]
        close $f
        set text
    } "hi\n"
    example {llength [exec {*}$sh "exit 0" &]} 1 -note {A background pipeline gives one process id for each program.}
    example {list [catch {exec {*}$sh "exit 3"} m o] $m [lindex [dict get $o -errorcode] 0] [lindex [dict get $o -errorcode] 2]} {1 {child process exited abnormally} CHILDSTATUS 3} -note {The second element of the -errorcode is the process id.}
    error {exec} {wrong # args: should be "exec ?-option ...? arg ?arg ...?"} {TCL WRONGARGS}
    error {exec nosuchprogram_zz} {couldn't execute "nosuchprogram_zz": no such file or directory} {POSIX ENOENT {no such file or directory}}
    error {exec bin/prog} {couldn't execute "bin/prog": a program path must be a full path or a bare name} {ZTCL EXEC DENIED}
    error {exec {*}$sh "echo oops>&2"} oops NONE -note {Text on the error output is an error.}
    error {exec {*}$sh "echo hi" |} {illegal use of | or |& in command} {TCL OPERATION EXEC PIPESYNTAX}
    error {exec {*}$sh "echo hi" >} {can't specify ">" as last word in command} {TCL OPERATION EXEC SYNTAX}

    option -ignorestderr {
        type flag
        summary {Makes text on the error output of a program no error.}
        description {With no option, text on the error output of a program makes the pipeline fail, and the text is the message of the error. With `-ignorestderr`, the pipeline drops that text and the result is the output. A code other than 0 is still an error.}
        example {exec -ignorestderr {*}$sh "echo oops>&2"} {}
        example {exec -ignorestderr {*}$sh "echo hi& echo oops>&2"} hi
        error {exec {*}$sh "echo oops>&2"} oops NONE -note {With no -ignorestderr.}
    }
    option -keepnewline {
        type flag
        summary {Keeps the last newline of the output.}
        description {With no option, `exec` removes one newline at the end of the output. With `-keepnewline` the output is as the program wrote it. On Windows each CR LF of the output becomes LF in both cases.}
        example {exec -keepnewline {*}$sh "echo hi"} "hi\n"
        example {exec {*}$sh "echo hi"} hi
        noerrors {A flag has no value to check.}
    }
    option -- {
        type flag
        summary {Ends the options, so the next word is the first program.}
        description {The words after `--` are the pipeline, also a word that starts with `-`. With no `--`, the first word that does not start with `-` ends the options.}
        example {exec -- {*}$sh "echo hi"} hi
        error {exec -- -prog} {couldn't execute "-prog": no such file or directory} {POSIX ENOENT {no such file or directory}}
    }
}
