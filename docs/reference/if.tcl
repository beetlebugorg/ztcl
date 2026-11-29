# The command reference: if. The format is in
# docs/dev/reference-format.md.

command if {
    area control
    since 1.0.0-beta.1
    synopsis {if EXPR ?then? BODY ?elseif EXPR ?then? BODY ...? ?else? ?BODY?}
    summary {Runs the body of the first condition that is true.}
    description {
        Reads each EXPR as an `expr` expression, in order, and runs the BODY of the first one that is true. The conditions after it are not read. A true value is a nonzero number or a boolean word such as `true`, `yes`, or `on`. A false value is 0 or a word such as `false`, `no`, or `off`. Each other value is an error.

        The words `then` and `else` can be left out. A word after a BODY that is not `elseif` or `else` is the last BODY: the one that runs when no condition is true. A word after that last BODY is an error.

        Put each EXPR in braces. Then `if` reads the variables and the commands of the expression itself, once, and the value of a variable cannot change the form of the expression.

        `break`, `continue`, `return`, and an error in a BODY go on to the code around `if`.
    }
    returns {The result of the BODY that ran, or an empty string when no BODY ran.}
    see {switch expr while for}
    argument EXPR {
        type expression
        repeats
        summary {A condition, read as by `expr`.}
    }
    argument BODY {
        type script
        repeats
        summary {The script to run when its condition is true, or when no condition is true for the last BODY.}
    }
    example {
        set n 7
        if {$n > 5} {set r big} else {set r small}
    } big
    example {
        set n 3
        if {$n > 5} {set r big} elseif {$n > 1} {set r mid} else {set r small}
    } mid
    example {if 0 {set r yes}} {} -note {No condition is true and there is no else BODY, so the result is empty.}
    example {if 1 then {set r ok}} ok
    example {if no {set r a} {set r b}} b -note {The word after the first BODY is the else BODY.}
    example {if yes {set r on}} on
    error {if} {wrong # args: no expression after "if" argument} NONE
    error {if 1} {wrong # args: no script following "1" argument} NONE
    error {if 0 {} else} {wrong # args: no script following "else" argument} NONE
    error {if 0 {} elseif} {wrong # args: no expression after "elseif" argument} NONE
    error {if 1 {} else {} extra} {wrong # args: extra words after "else" clause in "if" command} NONE
    error {if {abc} {}} {invalid bareword "abc"
in expression "abc";
should be "$abc" or "{abc}" or "abc(...)" or ...} {TCL PARSE EXPR BAREWORD}
    error {if {$nope} {}} {can't read "nope": no such variable} {TCL LOOKUP VARNAME nope}
}
