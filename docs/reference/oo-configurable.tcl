# The command reference: oo::configurable. The format is in
# docs/dev/reference-format.md.

command oo::configurable {
    area objects
    since 1.0.0-beta.19
    tcl 9.1
    synopsis {oo::configurable create NAME ?DEFINITION?}
    synopsis {oo::configurable new ?DEFINITION?}
    summary {Makes a class whose instances have properties and the method `configure`.}
    description {
        Makes a class, as `oo::class` does, whose instances have the method `configure` (TIP 558). The definition of the class has two more words, `property` and `properties`, and `oo::objdefine` of an instance has them too.

        `property NAME ?OPTION VALUE ...? ?NAME ...?` adds the property `-NAME` to the class. The options are `-kind`, with the value `readable`, `writable`, or `readwrite` (the default), `-get BODY`, and `-set BODY`. By default a property reads and writes the variable NAME of the object. `-get BODY` is the body of the method that reads the property, and its result is the value. `-set BODY` is the body of the method that writes it, with the new value in the variable `value`. A NAME must be a simple word, with no `::`, and it must not start with `-`. `properties` is the same word.

        The methods of a property are `<ReadProp-NAME>` and `<WriteProp-NAME>`, which are not exported. `OBJECT configure` gives a dictionary of each readable property, with its dash, and its value, in sorted order. `OBJECT configure -NAME` gives the value of one property. `OBJECT configure -NAME VALUE ?-NAME VALUE ...?` writes each property in turn. A unique prefix of a name is enough.

        The names of the properties are in the slots `readableproperties` and `writableproperties` of `oo::configuresupport`, for a class, and `objreadableproperties` and `objwritableproperties`, for an object. `info class properties CLASS` and `info object properties OBJECT` give them, sorted. A class with the class `oo::configurable` has the mixin `oo::configuresupport::configurable`, whose method `configure` reads and writes the properties.

        The examples of this page run in order in one interpreter.
    }
    returns {The full name of the new class.}
    names {oo::configuresupport::configurable oo::configuresupport::readableproperties oo::configuresupport::writableproperties oo::configuresupport::objreadableproperties oo::configuresupport::objwritableproperties oo::configuresupport::configurableclass::property oo::configuresupport::configurableclass::properties oo::configuresupport::configurableobject::property oo::configuresupport::configurableobject::properties}
    see {oo::class oo::define {info class} {info object}}
    difference {The methods of `oo::configuresupport::configurable` and of the properties are procs in ztcl, so `info class definition` gives their bodies. In Tcl 9.1 they are in C, and `info class definition` gives an error. The method `configure` calls the private method `Match`, so an error of an unknown method in a getter or a setter also lists `Match`.}
    example {
        oo::configurable create Point {
            property x y
            property area -kind readable -get {return 0}
        }
    } ::Point
    example {
        set p [Point new]
        $p configure -x 3 -y 4
        $p configure
    } {-area 0 -x 3 -y 4}
    example {$p configure -x} 3
    example {info class properties Point} {-area -x -y}
    example {info class properties Point -writable} {-x -y}
    error {$p configure -area 1} {property "-area" is read only} {TCL LOOKUP INDEX property -area}
    error {$p configure -zz} {bad property "-zz": must be -area, -x, or -y} {TCL LOOKUP INDEX property -zz}
    error {oo::define Point property -q} {bad property name "-q": must not begin with -} {TCL OO PROPERTY_FORMAT}
    error {oo::define Point property q -kind foo} {bad kind "foo": must be readable, readwrite, or writable} {TCL LOOKUP INDEX kind foo}
}
