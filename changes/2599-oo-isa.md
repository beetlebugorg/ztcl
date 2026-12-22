<!-- area: Compatibility -->
- **`info object isa typeof` does not count the mixins of the object itself, and `isa mixin` counts their superclasses** (#2599), as in Tcl. `info object class OBJECT CLASS` counts both.
