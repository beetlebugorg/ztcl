<!-- area: Core -->
- **`info exists v` gives 0 for a link `v` to an element of an array that was unset** (#2599), as in Tcl, also after a new array with this element. Before, it gave 1, and `set v` failed.
