# The command reference: upvar. The format is in
# docs/dev/reference-format.md.

command upvar {
    area variables
    since 1.0.0-beta.1
    synopsis {upvar ?LEVEL? OTHERVAR MYVAR ?OTHERVAR MYVAR ...?}
    summary {Links a local name to a variable of a caller.}
    description {
        For each pair, makes the local name MYVAR a link to the variable OTHERVAR of the scope at LEVEL. A read, a write, or an unset of MYVAR acts on OTHERVAR. The variable need not exist: a write through the link makes it. This is the way to pass a variable to a proc by its name.

        LEVEL is the count of levels up: `1` (the default) is the caller, and `2` is its caller. `#N` is a level counted from the top: `#0` is the global scope. `0` is the current scope, so `upvar 0` makes a second name for a local variable. With an odd count of words the first word is LEVEL, and with an even count each word is a name and LEVEL is 1.

        OTHERVAR can be an array, an element `name(key)`, or a name with `::` for a variable of a namespace. A local MYVAR that exists already is an error.
    }
    returns {An empty string.}
    see {uplevel global variable {namespace upvar}}
    difference {A MYVAR of the form `name(key)` is not an error. Tcl 8.6 gives the error `bad variable name "name(key)": can't create a scalar variable that looks like an array element`.}
    argument LEVEL {
        type level
        default 1
        optional
        summary {The scope of the variables: N levels up, or `#N` from the top.}
    }
    argument OTHERVAR {
        type {variable name}
        repeats
        summary {The variable of the other scope.}
    }
    argument MYVAR {
        type {variable name}
        repeats
        summary {The local name of the link.}
    }
    example {
        proc bump {name} {upvar 1 $name v; incr v}
        set c 1
        bump c
    } 2
    example {
        proc two {a b} {upvar $a x $b y; list $x $y}
        set p 1; set q 2
        two p q
    } {1 2}
    example {
        proc top0 {} {upvar #0 gx l; set l 9}
        top0
        set gx
    } 9 -note {The write makes the global gx.}
    example {
        proc wa {n} {upvar $n a; array set a {x 1}}
        wa newarr
        set newarr(x)
    } 1
    example {
        proc el {} {upvar ar(k) e; set e 5}
        el
        set ar(k)
    } 5
    example {
        upvar 0 note alias
        set note 3
        set alias
    } 3 -note {upvar 0 gives a second name in the same scope.}
    error {upvar a} {wrong # args: should be "upvar ?level? otherVar localVar ?otherVar localVar ...?"} {TCL WRONGARGS}
    error {upvar 1 a b} {bad level "1"} NONE -note {At the global scope there is no caller.}
    error {upvar a b c} {bad level "a"} NONE
    error {proc u1 {} {upvar 5 a b}; u1} {bad level "5"} NONE
    error {proc u3 {} {set l 1; upvar g l}; u3} {variable "l" already exists} NONE
}
