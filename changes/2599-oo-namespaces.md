<!-- area: Compatibility -->
- **`proc ::oo::define::NAME`, `::oo::objdefine::NAME`, and `::oo::Helpers::NAME` work before the first use of TclOO** (#2599), as in Tcl. At the level of Tcl 8.6, a method finds the commands of `::oo::Helpers` too.
