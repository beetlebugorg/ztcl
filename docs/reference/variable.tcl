# The command reference: variable. The format is in
# docs/dev/reference-format.md.

command variable {
    area variables
    since 1.0.0-beta.1
    synopsis {variable ?NAME VALUE ...? NAME ?VALUE?}
    summary {Makes variables of a namespace, and links them into a proc.}
    description {
        The words are pairs of a NAME and a VALUE, and the last NAME can have no VALUE. Each NAME is a variable of the current namespace: `variable` sets it to its VALUE, and a NAME with no VALUE keeps its value, or stays with no value when it is new. A variable with no value is known to `namespace which -variable` and not to `info exists`.

        In a proc, `variable` also makes each NAME a local link to the variable of the namespace of the proc, as `global` does for the global namespace. A local variable of the same name that exists already is an error. A NAME with `::` is the variable of that namespace, and the local name is the part after the last `::`.

        The common use is at the top of a namespace, to make its variables, and at the top of a proc, to use them.
    }
    returns {An empty string.}
    see {global upvar {namespace eval} {namespace upvar} set}
    difference {With no NAME it is an error. Tcl 8.6 accepts it and does nothing.}
    difference {A NAME of the form `name(key)` is not an error. Tcl 8.6 gives the error `can't define "name(key)": name refers to an element in an array`.}
    argument NAME {
        type {variable name}
        repeats
        summary {A variable of the namespace.}
    }
    argument VALUE {
        type string
        optional
        summary {The value of the NAME before it.}
    }
    example {
        namespace eval cfg {variable size 10}
        set cfg::size
    } 10
    example {
        namespace eval cfg {variable a 1 b 2}
        list $cfg::a $cfg::b
    } {1 2}
    example {
        namespace eval cfg {proc get {} {variable size; return $size}}
        cfg::get
    } 10
    example {
        namespace eval cfg {proc put {} {variable size 20}}
        cfg::put
        set cfg::size
    } 20 -note {The proc sets the variable of the namespace.}
    example {
        namespace eval cfg {variable c}
        list [info exists cfg::c] [namespace which -variable cfg::c]
    } {0 ::cfg::c} -note {A NAME with no VALUE has no value yet.}
    example {
        namespace eval cfg {variable arr; array set arr {k v}}
        set cfg::arr(k)
    } v
    error {variable} {wrong # args: should be "variable ?name value...? name ?value?"} {TCL WRONGARGS}
    error {proc pv2 {} {set l 1; variable l}; pv2} {variable "l" already exists} NONE
}
