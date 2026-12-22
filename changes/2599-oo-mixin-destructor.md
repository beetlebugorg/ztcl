<!-- area: Compatibility -->
- **The destructor of a class that `oo::objdefine` mixes into one object does not run for that object** (#2599), as in Tcl. A mixin of a class still adds its destructor.
