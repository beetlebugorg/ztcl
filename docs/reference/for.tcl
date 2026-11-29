# The command reference: for. The format is in
# docs/dev/reference-format.md.

command for {
    area control
    since 1.0.0-beta.1
    synopsis {for START TEST NEXT BODY}
    summary {Runs a loop with a start script, a test, and a step script, as the for loop of C.}
    description {
        Runs START once. Then, while TEST is true, runs BODY and then NEXT. TEST is an `expr` expression, read before each pass. A TEST that is false after START runs BODY no time.

        Put TEST in braces, so that `for` reads its variables again before each pass.

        `break` in BODY ends the loop with no run of NEXT. `continue` in BODY ends the pass: NEXT runs, and then the test. `break` in NEXT also ends the loop. An error in any of the four scripts ends the loop with that error. The variables keep their values after the loop.
    }
    returns {An empty string.}
    see {while foreach lmap break continue}
    argument START {
        type script
        summary {The script that runs once, before the first test.}
    }
    argument TEST {
        type expression
        summary {The condition, read before each pass.}
    }
    argument NEXT {
        type script
        summary {The script that runs after each pass of BODY.}
    }
    argument BODY {
        type script
        summary {The script of each pass.}
    }
    example {
        set s 0
        for {set i 1} {$i <= 4} {incr i} {incr s $i}
        set s
    } 10
    example {
        for {set i 0} {$i < 10} {incr i} {if {$i == 3} break}
        set i
    } 3 -note {break ends the loop before NEXT runs.}
    example {
        set r {}
        for {set i 0} {$i < 4} {incr i} {if {$i == 1} continue; lappend r $i}
        set r
    } {0 2 3}
    example {
        set n 0
        for {set i 5} {$i < 3} {incr i} {incr n}
        list $i $n
    } {5 0}
    example {for {set i 0} {$i < 3} {incr i} {set x $i}} {} -note {The result is empty.}
    error {for {set i 0} {$i < 2} {incr i}} {wrong # args: should be "for start test next command"} {TCL WRONGARGS}
    error {for {set i 0} {abc} {incr i} {}} {invalid bareword "abc"
in expression "abc";
should be "$abc" or "{abc}" or "abc(...)" or ...} {TCL PARSE EXPR BAREWORD}
    error {for {set i 0} {$i < 2} {incr i} {error boom}} boom NONE
}
