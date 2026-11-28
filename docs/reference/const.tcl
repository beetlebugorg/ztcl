# The command reference: const. The format is in
# docs/dev/reference-format.md.

command const {
    area variables
    since 1.0.0-beta.1
    tcl 9.1
    synopsis {const VAR VALUE}
    summary {Sets a variable and makes it a constant.}
    description {
        Sets the variable VAR to VALUE and makes it a constant. A later write to VAR is the error `can't set "VAR": variable is a constant`, and `unset VAR` is an error too. `unset -nocomplain VAR` gives no error and keeps the constant. A `const` of a variable that is a constant changes no value and gives no error, so `const` can run in a loop.

        VAR is a scalar variable: an array and an element of an array give an error. The write runs the write traces of VAR. When a trace fails, VAR is no constant. A constant that is a local variable ends with its proc, and a constant of a namespace ends with the namespace.

        `info constant VAR` gives 1 for a constant, and `info consts` gives the names of the constants.
    }
    returns {An empty string.}
    see {set unset info variable}
    argument VAR {
        type {variable name}
        summary {The variable that becomes a constant.}
    }
    argument VALUE {
        type string
        summary {The value of the constant.}
    }
    example {
        const pi 3.14159
        catch {set pi 3} msg
        list $pi $msg
    } {3.14159 {can't set "pi": variable is a constant}}
    example {
        const a 1
        const a 2
        list $a [info constant a] [info consts a]
    } {1 1 a}
    error {const} {wrong # args: should be "const varName value"} {TCL WRONGARGS}
}
