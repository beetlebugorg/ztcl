# The command reference: oo::Slot. The format is in
# docs/dev/reference-format.md.

command oo::Slot {
    area objects
    since 1.0.0-beta.12
    synopsis {oo::Slot create NAME}
    summary {The class of the slots of a definition, such as the superclasses of a class.}
    description {
        A slot is an object that holds one list of a definition. The commands `superclass`, `mixin`, `filter`, and `variable` of `oo::define`, and `mixin`, `filter`, and `variable` of `oo::objdefine`, are objects of the class `oo::Slot` (TIP 380). A call of a slot runs a method of the slot on the list of the class or the object that the definition changes:

        - `-append ?ITEM ...?` adds the items to the end of the list.
        - `-clear` makes the list empty.
        - `-set ?ITEM ...?` puts the items in place of the list.

        A call with a first word that is no option runs the default operation. The default operation of `superclass` and `mixin` is `-set`, and the default operation of `filter` and `variable` is `-append`. Each slot has the private methods `Get` and `Set`, which read and write the list. A subclass of `oo::Slot` defines them to make a new slot.

        A slot method runs only in a script of `oo::define` or `oo::objdefine`.
    }
    returns {The full name of the new slot object.}
    see {oo::define oo::objdefine oo::class}
    argument NAME {
        type {command name}
        summary {The name of the new slot object.}
    }
    example {
        oo::class create A
        oo::class create B
        oo::class create C
        oo::define C superclass A
        oo::define C superclass -append B
        info class superclasses C
    } {::A ::B}
    example {
        oo::class create V
        oo::define V variable x
        oo::define V variable -append y
        info class variables V
    } {x y} -note {The default operation of `variable` is `-append`.}
    example {
        oo::class create W
        oo::define W variable a b
        oo::define W variable -set p q
        info class variables W
    } {p q}
    example {info object class oo::define::superclass} ::oo::Slot
    error {oo::class create D; oo::define D superclass -bogus} {unknown method "-bogus": must be -append, -clear or -set} {TCL LOOKUP METHOD -bogus} -tcl 8.6
    error {oo::class create D; oo::define D superclass -bogus} {unknown method "-bogus": must be -append, -appendifnew, -clear, -prepend, -remove or -set} {TCL LOOKUP METHOD -bogus} -tcl 9.1
}
