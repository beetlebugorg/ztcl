# The command reference: continue. The format is in
# docs/dev/reference-format.md.

command continue {
    area control
    since 1.0.0-beta.1
    synopsis {continue}
    summary {Ends the current pass of the innermost loop and goes on with the next pass.}
    description {
        Ends the current pass of the innermost loop around it: `while`, `for`, `foreach`, `lmap`, `lfilter`, or `dict for`. The rest of the body does not run. The loop goes on with its next pass: `for` runs its NEXT script and then its test, and `while` runs its test.

        `continue` gives the return code 4 (continue). A loop catches that code. `catch {continue}` gives 4. A proc or a lambda whose body ends with the continue code gives an error, `invoked "continue" outside of a loop`.

        In `lmap`, a pass that ends with `continue` adds no element to the result.
    }
    returns {Nothing: it ends the pass with the continue code.}
    see {break while for foreach lmap catch}
    example {
        set s {}
        foreach x {1 2 3} {if {$x == 2} continue; append s $x}
        set s
    } 13
    example {
        set r {}
        dict for {k v} {a 1 b 2 c 3} {if {$k eq "b"} continue; lappend r $k}
        set r
    } {a c}
    example {lmap x {1 2 3 4} {if {$x % 2} continue; set x}} {2 4}
    example {catch continue} 4
    error {continue 1} {wrong # args: should be "continue"} {TCL WRONGARGS}
    error {proc q {} {continue}; q} {invoked "continue" outside of a loop} {TCL RESULT UNEXPECTED}
}
