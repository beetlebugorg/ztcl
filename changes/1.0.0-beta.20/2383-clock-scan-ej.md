- **`clock scan` of `%EJ` and `%Ej`:** Tcl 9.1 reads a Julian day with a fraction of the day, from midnight with `%EJ` and from noon with `%Ej`. The time of the fraction wins over the other fields of a time (#2383).
<!-- area: Compatibility -->
