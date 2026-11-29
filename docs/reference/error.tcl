# The command reference: error. The format is in
# docs/dev/reference-format.md.

command error {
    area errors
    since 1.0.0-beta.1
    synopsis {error MESSAGE ?INFO? ?CODE?}
    summary {Stops the script with an error that has a message.}
    description {
        Stops the running script with an error. MESSAGE is the result of the error: `catch` puts it in its result variable, and the `on error` handler of `try` gets it. The error goes up through each caller until a `catch` or a `try` stops it. At the top level of the `ztcl` program, the program prints MESSAGE and ends.

        INFO is the start of the stack trace of the error: the `-errorinfo` key of the options of `catch`, and the global variable `errorInfo`. With no INFO or an empty INFO, the trace starts with MESSAGE and the command that made the error. With an INFO, the trace starts with INFO, and each caller adds its lines after it.

        CODE goes to the `-errorcode` key of the options and to the global variable `errorCode`. It is a list for code to match, such as `{JOT EMPTY}`, and the `trap` handlers of `try` match its first words. With no CODE it is `NONE`. `throw` is the short form for an error with a code.
    }
    returns {No result: the command always ends in an error.}
    see {throw catch try return}
    argument MESSAGE {
        type string
        summary {The message of the error.}
    }
    argument INFO {
        type string
        optional
        summary {The start of the stack trace, in place of the command that made the error.}
    }
    argument CODE {
        type list
        optional
        default NONE
        summary {The error code, for `trap` and for the `-errorcode` of `catch`.}
    }
    example {catch {error "a note needs text"} msg; set msg} {a note needs text}
    example {catch {error "no text" "" {JOT EMPTY}} msg opts; dict get $opts -errorcode} {JOT EMPTY}
    example {catch {error "no text"} msg opts; dict get $opts -errorcode} NONE
    example {catch {error "no text" "from the parser"} msg opts; dict get $opts -errorinfo} {from the parser}
    example {
        proc add {text} {
            if {$text eq ""} { error "a note needs text" "" {JOT EMPTY} }
            return ok
        }
        try { add "" } trap {JOT EMPTY} {msg} { set r "trapped: $msg" }
    } {trapped: a note needs text}
    example {catch {error x "" {A B}}; set ::errorCode} {A B} -note {The code also goes to the global variable errorCode.}
    error {error "a note needs text"} {a note needs text} NONE
    error {error "no text" "" {JOT EMPTY}} {no text} {JOT EMPTY}
    error {error} {wrong # args: should be "error message ?errorInfo? ?errorCode?"} {TCL WRONGARGS}
    error {error a b c d} {wrong # args: should be "error message ?errorInfo? ?errorCode?"} {TCL WRONGARGS}
}
