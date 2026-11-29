# The command reference: oo::copy. The format is in
# docs/dev/reference-format.md.

command oo::copy {
    area objects
    since 1.0.0-beta.1
    synopsis {oo::copy SOURCE ?TARGET?}
    summary {Makes a new object with the class, the methods, and the variables of an object.}
    description {
        Makes a copy of the object SOURCE with the command TARGET, or with a name such as `::oo::Obj12` when TARGET is missing or empty. The copy has the class, the mixins, the filters, and the methods of SOURCE, and a copy of each variable of the namespace of SOURCE. The two objects are separate after the copy: a change of one does not change the other.

        No constructor runs for the copy. In place of it, the copy runs its private method `<cloned>` with the name of SOURCE as its argument. The `<cloned>` of `oo::object` does the copy of the variables, so a class that defines `<cloned>` and calls `next` in it keeps that copy.

        SOURCE can be a class: the copy is a new class with the same definitions.
    }
    returns {The full name of the copy.}
    see {oo::class oo::objdefine}
    difference {Tcl has a third argument, the namespace of the copy. ztcl accepts it and gives the copy that name in place of TARGET.}
    argument SOURCE {
        type {object name}
        summary {The object to copy.}
    }
    argument TARGET {
        type {command name}
        optional
        summary {The name of the copy, where an empty name is the same as no name.}
    }
    example {
        oo::class create Count {
            variable n
            constructor {} {set n 0}
            method inc {} {incr n}
        }
        Count create a
        a inc
        oo::copy a b
        list [b inc] [b inc] [a inc]
    } {2 3 2}
    example {string match ::oo::Obj* [oo::copy a]} 1
    example {
        oo::objdefine a method hi {} {return hi}
        [oo::copy a c] hi
    } hi
    example {
        oo::class create Pt {method <cloned> {src} {set ::from $src; next $src}}
        Pt create p
        oo::copy p q
        set ::from
    } ::p
    example {
        oo::copy Count Count2
        [Count2 new] inc
    } 1 -note {A copy of a class is a new class.}
    error {oo::copy a b} {can't create object "b": command already exists with that name} {TCL OO OVERWRITE_OBJECT}
    error {oo::copy nope} {nope does not refer to an object} {TCL LOOKUP OBJECT nope}
    error {oo::copy} {wrong # args: should be "oo::copy sourceName ?targetName? ?targetNamespace?"} {TCL WRONGARGS}
}
