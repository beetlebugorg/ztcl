# The command reference: while. The format is in
# docs/dev/reference-format.md.

command while {
    area control
    since 1.0.0-beta.1
    synopsis {while TEST BODY}
    summary {Runs a script while a condition is true.}
    description {
        Reads TEST as an `expr` expression, and runs BODY while its value is true. TEST is read before each pass, so a TEST that is false at the start runs BODY no time.

        Put TEST in braces. Then `while` reads its variables again before each pass. With no braces, the Tcl parser puts in the values of the variables once, before `while` runs, and the test has the same value on each pass.

        `break` in BODY ends the loop, and `continue` goes on with the next test. An error in BODY or in TEST ends the loop with that error.
    }
    returns {An empty string.}
    see {for foreach if break continue}
    argument TEST {
        type expression
        summary {The condition, read again before each pass.}
    }
    argument BODY {
        type script
        summary {The script of each pass.}
    }
    example {
        set i 0
        while {$i < 3} {incr i}
        set i
    } 3
    example {
        set i 5
        while {$i < 3} {incr i}
        set i
    } 5 -note {The test is false at the start, so BODY does not run.}
    example {
        set n 0
        while 1 {incr n; if {$n >= 3} break}
        set n
    } 3
    example {
        set r {}
        set i 0
        while {$i < 5} {incr i; if {$i == 2} continue; lappend r $i}
        set r
    } {1 3 4 5}
    example {
        set i 0
        set c 0
        while $i<3 {incr i; incr c; if {$c > 5} break}
        set c
    } 6 -note {With no braces the test is the text 0<3 on each pass, so only break ends the loop.}
    example {set i 0; while {$i < 2} {incr i}} {} -note {The result is empty.}
    error {while 1} {wrong # args: should be "while test command"} {TCL WRONGARGS}
    error {while {$nope} {}} {can't read "nope": no such variable} {TCL LOOKUP VARNAME nope}
    error {while abc {}} {invalid bareword "abc"
in expression "abc";
should be "$abc" or "{abc}" or "abc(...)" or ...} {TCL PARSE EXPR BAREWORD}
}
