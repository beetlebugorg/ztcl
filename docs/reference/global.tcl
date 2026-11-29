# The command reference: global. The format is in
# docs/dev/reference-format.md.

command global {
    area variables
    since 1.0.0-beta.1
    synopsis {global ?VARNAME ...?}
    summary {Links local names in a proc to the global variables of the same names.}
    description {
        In a proc, makes each VARNAME a local link to the global variable of the same name. A read or a write of the name reads or writes the global variable. The global variable need not exist: a write through the link makes it.

        A VARNAME with `::`, such as `::total` or `ns::x`, links to that variable, and the local name is the part after the last `::`. A local variable of the same name that exists already is an error.

        Outside a proc, `global` does nothing. With no VARNAME it does nothing.
    }
    returns {An empty string.}
    see {upvar variable {namespace upvar} set}
    difference {A VARNAME of the form `name(key)`, or with a namespace that does not exist, is not an error. Tcl 8.6 gives an error for both.}
    argument VARNAME {
        type {variable name}
        repeats
        optional
        summary {The name of a global variable.}
    }
    example {
        set total 5
        proc show {} {global total; return $total}
        show
    } 5
    example {
        proc mk {} {global made; set made yes}
        mk
        set made
    } yes -note {A write through the link makes the global variable.}
    example {
        proc g2 {} {global a b; list [info exists a] [info exists b]}
        set a 1
        g2
    } {1 0}
    example {
        namespace eval gn {variable z 7}
        proc g5 {} {global gn::z; set z}
        g5
    } 7
    example {global total} {} -note {Outside a proc it does nothing.}
    error {proc g6 {} {set q 1; global q}; g6} {variable "q" already exists} NONE
}
