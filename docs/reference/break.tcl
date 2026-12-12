# The command reference: break. The format is in
# docs/dev/reference-format.md.

command break {
    area control
    since 1.0.0-beta.1
    synopsis {break}
    summary {Ends the innermost loop that runs it.}
    description {
        Ends the innermost loop around it: `while`, `for`, `foreach`, `lmap`, `lfilter`, or `dict for`. The command after the loop runs next. In nested loops, `break` ends only the inner one.

        `break` gives the return code 3 (break). A loop catches that code. `catch {break}` gives 3. A proc or a lambda whose body ends with the break code gives an error, `invoked "break" outside of a loop`.

        In `lmap`, the list of the passes before `break` is the result.
    }
    returns {Nothing: it ends the loop with the break code.}
    see {continue while for foreach lmap return catch}
    example {
        set last {}
        foreach x {1 2 3} {if {$x == 2} break; set last $x}
        set last
    } 1
    example {
        set r {}
        foreach x {1 2} {foreach y {a b} {if {$y eq "b"} break; lappend r $x$y}}
        set r
    } {1a 2a} -note {break ends the inner loop only.}
    example {lmap x {1 2 3 4} {if {$x == 3} break; set x}} {1 2}
    example {catch break} 3
    error {break 1} {wrong # args: should be "break"} {TCL WRONGARGS}
    error {proc p {} {break}; p} {invoked "break" outside of a loop} {TCL RESULT UNEXPECTED}
    error {apply {{} break}} {invoked "break" outside of a loop} {TCL RESULT UNEXPECTED}
}
