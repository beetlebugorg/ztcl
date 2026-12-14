- **`clock scan` of Tcl 9.1 splits a run of digits:** a numeric field takes fewer digits when the next fields of the format need them, as the look-ahead of Tcl 9.1 does: `clock scan 111 -format %d%m%y` gives January 1, 2001 (#2383).
<!-- area: Compatibility -->
