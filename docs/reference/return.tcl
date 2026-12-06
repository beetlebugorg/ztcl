# The command reference: return. The format is in
# docs/dev/reference-format.md.

command return {
    area procs
    since 1.0.0-beta.1
    synopsis {return ?-code CODE? ?-errorcode LIST? ?-errorinfo TEXT? ?-level N? ?-options DICT? ?VALUE?}
    summary {Ends a proc and gives a value, or another return code, to its caller.}
    description {
        Ends the proc, the lambda, or the script of `source` that runs it, and gives VALUE as its result. With no VALUE the result is an empty string.

        The options set the return code that the caller sees. `-code error` makes the call an error with VALUE as its message, and `-errorcode` gives it an error code. `-code break` and `-code continue` act in the caller as `break` and `continue`, so a proc can end a loop of its caller. `-level` says how many levels up the code goes.

        The words are read in pairs of an option and its value. With an odd count of words, the last one is VALUE.

        At the global scope, `return` ends the script with the code 2 (return). `catch {return x}` gives 2.
    }
    returns {Nothing: it ends the proc with the return code.}
    see {proc error catch tailcall break continue}
    argument VALUE {
        type string
        default {an empty string}
        optional
        summary {The result, or the message of an error.}
    }
    example {
        proc check {n} {if {$n < 0} {return -code error -errorcode {NEG} "negative"}; return ok}
        check 1
    } ok
    example {
        proc rr {} {return}
        rr
    } {}
    example {catch {return x}} 2 -note {At the global scope, return gives the code 2.}
    example {return -level 0 hi} hi -note {-level 0 gives VALUE with the code of -code, here ok.}
    error {check -1} negative NEG
    error {return -code bogus} {bad completion code "bogus": must be ok, error, return, break, continue, or an integer} {TCL RESULT ILLEGAL_CODE}
    error {return -level x} {bad -level value: expected non-negative integer but got "x"} NONE

    option -code {
        value CODE
        type {return code}
        default ok
        summary {The code that the caller sees.}
        description {
            CODE is `ok` (0), `error` (1), `return` (2), `break` (3), `continue` (4), or an integer. With `ok`, the call gives VALUE as its result. With `error`, the call is an error with VALUE as its message. With `break` or `continue`, the call acts as `break` or `continue` in the caller. Another integer is the code of the call, and `catch` gives it. The integer is a 32-bit code, read as signed, as in Tcl: `-1` and `4294967295` are the same code.
        }
        choice ok {The call gives VALUE.}
        choice error {The call is an error with VALUE as its message.}
        choice return {The caller of the call returns VALUE too.}
        choice break {The call ends the loop of the caller.}
        choice continue {The call ends the pass of the loop of the caller.}
        example {
            proc rb {} {return -code break}
            set n 0
            foreach x {1 2 3} {incr n; rb}
            set n
        } 1
        example {
            proc r7 {} {return -code 7 hi}
            list [catch r7 m] $m
        } {7 hi}
        example {
            proc rneg {} {return -code 4294967295 hi}
            list [catch rneg m] $m
        } {-1 hi} -note {A code reads as a signed 32-bit integer.}
        example {
            proc rr2 {} {return -code return v}
            proc outer {} {rr2; return no}
            outer
        } v
        error {return -code bogus} {bad completion code "bogus": must be ok, error, return, break, continue, or an integer} {TCL RESULT ILLEGAL_CODE}
    }
    option -errorcode {
        value LIST
        type list
        default NONE
        summary {The error code of an error, for `-code error`.}
        description {LIST is the `-errorcode` of the error, as `catch` and `try` see it. The first word names the kind, such as `POSIX` or a name of the program. With no `-errorcode`, an error has the code `NONE`.}
        example {
            proc ro {} {return -code error -errorcode {MY CODE} bad}
            catch ro m o
            dict get $o -errorcode
        } {MY CODE}
        error {ro} bad {MY CODE}
    }
    option -errorinfo {
        value TEXT
        type string
        summary {The start of the stack trace of an error, for `-code error`.}
        description {TEXT is the first part of the `-errorinfo` of the error. The lines of each level that the error goes through follow it.}
        example {
            proc ri {} {return -code error -errorinfo "custom info" bad}
            catch ri m o
            lindex [split [dict get $o -errorinfo] \n] 0
        } {custom info}
        error {ri} bad NONE
    }
    option -level {
        value N
        type {integer, 0 or more}
        default 1
        summary {The count of levels that the code goes up.}
        description {With 1, the proc that runs `return` ends with CODE. With 2, the proc ends with the code `return`, and its caller ends with CODE: the caller of the caller gets VALUE. With 0, `return` gives CODE at once, in the place of the command: `return -level 0 -code error x` is an error at that place.}
        example {
            proc skip {} {return -level 2 skipped}
            proc outer2 {} {skip; return no}
            outer2
        } skipped
        example {catch {return -level 0 -code error zz} m} 1
        error {return -level -1} {bad -level value: expected non-negative integer but got "-1"} NONE
    }
    option -options {
        value DICT
        type dict
        summary {Gives the options as one dictionary.}
        description {DICT has keys such as `-code`, `-errorcode`, and `-level`, as in the options dictionary of `catch`. The common use is `return -options $opts $msg` to pass on an error that `catch` caught.}
        example {
            proc ro2 {} {return -options {-code error -errorcode {A B}} msg}
            list [catch ro2 m o] $m [dict get $o -errorcode]
        } {1 msg {A B}}
        example {
            proc pass {} {catch {error inner} m o; return -options $o $m}
            catch pass m
            set m
        } inner
        error {ro2} msg {A B}
    }
}
