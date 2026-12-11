# The command reference: try. The format is in
# docs/dev/reference-format.md.

command try {
    area errors
    since 1.0.0-beta.1
    synopsis {try BODY ?HANDLER ...? ?finally SCRIPT?}
    summary {Runs a script, then the first handler that matches its result, then a last script.}
    description {
        Runs BODY, and then the first handler that matches its return code or its error code. The result of `try` is the result of the handler, or the result of BODY when no handler matches. A result that no handler matches, such as an error, goes on to the caller.

        A handler is one of two forms:

        - `on CODE VARS SCRIPT` matches a return code: `ok`, `error`, `return`, `break`, `continue`, or an integer.
        - `trap PATTERN VARS SCRIPT` matches an error whose error code starts with the words of the list PATTERN. An empty PATTERN matches each error.

        VARS is a list of zero, one, or two variable names: the first gets the result or the message, and the second gets the options dict, as for `catch`. A SCRIPT of `-` uses the script of the next handler, so two handlers can share one script. The last handler cannot have `-`.

        `finally SCRIPT` runs at the end in each case: after BODY, and after the handler that ran. Its result is not the result of `try`, except that an error of the `finally` script replaces the result. An error of a handler replaces the error of BODY, and its options have the options of the first error as `-during`.

        The error of the [compute limit](limits/#the-compute-limit) goes through each handler and through `finally`: none of them runs.
    }
    returns {The result of the handler that ran, or of BODY.}
    see {catch throw error return}
    difference {The error of the compute limit goes through each handler and through `finally`, so neither runs after the limit.}
    argument BODY {
        type script
        summary {The script to run first.}
    }
    argument HANDLER {
        type {on CODE VARS SCRIPT, or trap PATTERN VARS SCRIPT}
        optional
        repeats
        summary {A script for one return code or for one kind of error.}
    }
    argument SCRIPT {
        type script
        optional
        summary {The script of `finally`, which runs at the end in each case.}
    }
    example {try {expr {1 / 0}} trap {ARITH DIVZERO} {} {set r "no zero"}} {no zero}
    example {try {set x 1} on ok {v} {set r "got $v"} finally {set f done}} {got 1}
    example {try {error "bad note"} on error {msg opts} {list $msg [dict get $opts -errorcode]}} {{bad note} NONE}
    example {try {throw {JOT EMPTY} "no text"} trap JOT {msg} {set msg}} {no text}
    example {try {throw {JOT EMPTY} "no text"} trap {} {msg} {set msg}} {no text} -note {An empty pattern matches each error.}
    example {try {error a} on break {} - on error {} {set r shared}} shared -note {The script - uses the script of the next handler.}
    example {
        set log {}
        try { lappend log body } finally { lappend log finally }
        set log
    } {body finally}
    example {try {expr {2 + 2}}} 4 -note {With no handler, try gives the result of the body.}
    example {
        catch {try {error first} on error {} {error second}} msg opts
        list $msg [dict get $opts -during -errorinfo]
    } "second {first\n    while executing\n\"error first\"}"
    example {catch {try {throw {A B} hi} trap {A C} {} {set r no}} msg} 1 -note {No handler matches, so the error goes on.}
    example {for {set i 0} {$i < 5} {incr i} { try { break } on break {} { set r stopped } }; set i} 5 -note {The on break handler stops the break, so the loop goes on.}
    error {try {error a} on bogus {m} {}} {bad completion code "bogus": must be ok, error, return, break, continue, or an integer} {TCL RESULT ILLEGAL_CODE}
    error {try {error a} on error} {wrong # args to on clause: must be "... on code variableList script"} NONE
    error {try {error a} trap} {wrong # args to trap clause: must be "... trap pattern variableList script"} NONE
    error {try {error a} on error {a b c} {}} {wrong # args to on clause: must be "... on code variableList script"} NONE -note {VARS has more than two names.} -tcl 8.6
    example {try {error a} on error {a b c} {}} {} -note {Tcl 9.1 does not check the count of names in VARS.} -tcl 9.1
    error {try {error a} on error {} -} {last non-finally clause must not have a body of "-"} NONE
    error {try {error a} finally} {wrong # args to finally clause: must be "... finally script"} NONE
    error {try {error a} foo} {wrong # args: should be "try body ?handler ...? ?finally script?"} {TCL WRONGARGS}
    error {try {error body} finally {error fin}} {fin} NONE -note {An error of finally replaces the result.}
    error {try} {wrong # args: should be "try body ?handler ...? ?finally script?"} {TCL WRONGARGS}
}
