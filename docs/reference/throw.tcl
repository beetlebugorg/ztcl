# The command reference: throw. The format is in
# docs/dev/reference-format.md.

command throw {
    area errors
    since 1.0.0-beta.1
    synopsis {throw TYPE MESSAGE}
    summary {Stops the script with an error that has an error code and a message.}
    description {
        Stops the running script with an error, as `error MESSAGE "" TYPE` does. TYPE is the error code: the `-errorcode` key of the options of `catch`, and the global variable `errorCode`. A `trap` handler of `try` matches the error when its pattern is a prefix of the words of TYPE. Put the general word first: `{JOT EMPTY}` and `{JOT TOOLONG}` both match the pattern `JOT`.

        TYPE must be a list with one word or more. The stack trace starts with MESSAGE and the `throw` command.
    }
    returns {No result: the command always ends in an error.}
    see {error try catch}
    argument TYPE {
        type list
        summary {The error code: a list of one word or more, the general word first.}
    }
    argument MESSAGE {
        type string
        summary {The message of the error.}
    }
    example {try {throw {JOT EMPTY} "no text"} trap {JOT} {msg} {set msg}} {no text}
    example {catch {throw {JOT EMPTY} "no text"} msg opts; dict get $opts -errorcode} {JOT EMPTY}
    example {
        try {
            throw {JOT TOOLONG 300} "the note is too long"
        } trap {JOT EMPTY} {} {
            set r empty
        } trap {JOT TOOLONG} {msg opts} {
            set r "long: [lindex [dict get $opts -errorcode] 2]"
        }
    } {long: 300}
    error {throw {JOT EMPTY} "no text"} {no text} {JOT EMPTY}
    error {throw {} "no text"} {type must be non-empty list} {TCL OPERATION THROW BADEXCEPTION}
    error "throw \"a \{\" msg" {unmatched open brace in list} {TCL VALUE LIST BRACE}
    error {throw JOT} {wrong # args: should be "throw type message"} {TCL WRONGARGS}
}
