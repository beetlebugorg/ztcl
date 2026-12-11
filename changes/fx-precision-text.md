- **Fixed:** a read of `tcl_precision` keeps the text of the last write while its number is the precision, as a linked variable of Tcl: `set tcl_precision " 6"` reads back as ` 6`.
<!-- area: Compatibility -->
