- **In Tcl 9.1, a safe interpreter reads `~` in a path as a plain name**, as `file join`, `file split`, `file pathtype`, and `file tail` do in Tcl 9.1, where it gave the home folder of Tcl 8.6 (#2383).
<!-- area: Core -->
