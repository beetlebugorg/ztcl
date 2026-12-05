# The command reference: unset. The format is in
# docs/dev/reference-format.md.

command unset {
    area variables
    since 1.0.0-beta.1
    synopsis {unset ?-nocomplain? ?--? ?VARNAME ...?}
    summary {Removes variables.}
    description {
        Removes each VARNAME, in order. A name of the form `name(key)` removes one element of an array, and the name of an array removes the whole array. A variable that does not exist is an error, unless `-nocomplain`. At that error, the variables before it in the call are already gone.

        `-nocomplain` and `--` are options only as the first words. `--` ends the options, for a name that starts with `-`. A word that starts with `-` and is not an option is a VARNAME. With no VARNAME it does nothing.

        An unset trace of the variable runs.
    }
    returns {An empty string.}
    see {set {array unset} {info exists} {trace add}}
    argument VARNAME {
        type {variable name}
        repeats
        optional
        summary {A variable, an element `name(key)`, or an array to remove.}
    }
    example {
        set x 1
        unset x
        info exists x
    } 0
    example {
        set a1 1; set a2 2
        unset a1 a2
        list [info exists a1] [info exists a2]
    } {0 0}
    example {
        set ar(1) a; set ar(2) b
        unset ar(1)
        array names ar
    } 2
    example {unset} {}
    error {unset nope} {can't unset "nope": no such variable} {TCL LOOKUP VARNAME nope}
    error {unset ar(9)} {can't unset "ar(9)": no such element in array} {TCL LOOKUP ELEMENT 9}
    error {set p 1; unset p nope} {can't unset "nope": no such variable} {TCL LOOKUP VARNAME nope} -note {p is gone before the error.}
    error {unset -bogus} {can't unset "-bogus": no such variable} {TCL LOOKUP VARNAME -bogus} -note {A word that is not an option is a name.}

    option -nocomplain {
        type flag
        summary {Gives no error for a variable that does not exist.}
        description {With `-nocomplain`, a name that is not a variable is not an error, and `unset` goes on with the next name. It is an option only as the first word.}
        example {unset -nocomplain nope} {}
        example {
            set ar2(1) a
            unset -nocomplain ar2(9) ar2(1)
            array size ar2
        } 0
        example {
            set -nocomplain 1
            unset -nocomplain
            info exists -nocomplain
        } 1 -note {The only word is the option, so no variable goes.}
        noerrors {With the flag, a missing variable is not an error.}
    }
    option -- {
        type flag
        summary {Ends the options, for a name that starts with -.}
        description {The words after `--` are names, also `-nocomplain`.}
        example {
            set -x 1
            unset -- -x
            info exists -x
        } 0
        error {unset -- nope} {can't unset "nope": no such variable} {TCL LOOKUP VARNAME nope}
    }
}
