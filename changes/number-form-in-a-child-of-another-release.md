<!-- area: Compatibility -->
- **A child interpreter of another Tcl release reads its numbers in its own way in an alias and in an event.** After `interp create -tcl 8.6` in a program for Tcl 9.1, `010` was ten in an `after` script of the child, and in a proc of the child that an alias calls. Now it is eight there, as in `interp eval`. The other way around is right too.
