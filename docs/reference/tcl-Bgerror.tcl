# The command reference: tcl::Bgerror. The format is in
# docs/dev/reference-format.md.

command tcl::Bgerror {
    area errors
    since 1.0.0-beta.1
    capability event
    flags {--allow event}
    names bgerror
    synopsis {tcl::Bgerror MESSAGE OPTIONS}
    summary {Handles an error of a script that the event loop ran: the default handler of interp bgerror.}
    description {
        The event loop calls the handler of `interp bgerror` when a script of `after` or `fileevent` ends in an error, with the message and the options dict of the error. `tcl::Bgerror` is the handler of a new interpreter. The loop goes on after the handler.

        `tcl::Bgerror` sets the global variables `errorInfo` and `errorCode` from the `-errorinfo` and `-errorcode` of OPTIONS. Then it calls the proc `bgerror` with the message, when a command of that name exists. With no `bgerror`, it writes the stack trace, or the message when OPTIONS has no `-errorinfo`, to the output of the interpreter. When `bgerror` ends in an error, it writes a report of the two errors.

        A `bgerror` that returns with `break` drops the other background errors that wait. The `-code` of OPTIONS can also be 0, which `tcl::Bgerror` ignores, or `break` or `continue` outside of a loop, which `tcl::Bgerror` reports as an error.

        A new interpreter has no `tcl::Bgerror`: the host turns on the capability `event`. `interp bgerror` sets another handler, with the capability `interp`.
    }
    returns {An empty string.}
    see {after fileevent interp error}
    difference {With no `bgerror`, the trace goes to the output of the interpreter, the same output as `puts` to `stdout`. tclsh writes it to `stderr`.}
    argument MESSAGE {
        type string
        summary {The message of the error.}
    }
    argument OPTIONS {
        type dict
        summary {The options dict of the error, as for `catch`: `-code` and `-level` at least.}
    }
    example {
        proc bgerror {msg} { puts "background: $msg"; set ::done 1 }
        after 0 {error boom}
        vwait done
    } {} -output "background: boom\n"
    example {
        catch {rename bgerror {}}
        after 0 {error boom}
        after 5 {set ::done 2}
        vwait done
    } {} -note {With no bgerror, the trace goes to stderr: "boom", then "while executing", "error boom", and ("after" script).}
    example {tcl::Bgerror "a note" {-code 1 -level 0 -errorinfo "a trace"}} {} -note {It writes "a trace" to stderr.}
    example {tcl::Bgerror x {-code 1 -level 0 -errorcode {JOT EMPTY}}; set ::errorCode} {JOT EMPTY} -note {It writes "x" to stderr.}
    example {tcl::Bgerror x {-code 0 -level 0}} {} -note {Code 0 is no error.}
    example {
        proc bgerror {msg} { error inner }
        tcl::Bgerror outer {-code 1 -level 0}
    } {} -note {It writes to stderr: "bgerror failed to handle background error.", "Original error: outer", and "Error in bgerror: inner".}
    error {tcl::Bgerror msg bad} {missing value to go with key} NONE
    error {tcl::Bgerror msg {-level 0}} {missing return option "-code"} NONE
    error {tcl::Bgerror msg {-code 1}} {missing return option "-level"} NONE
    error {tcl::Bgerror msg} {wrong # args: should be "::tcl::Bgerror msg options"} {TCL WRONGARGS}
}
