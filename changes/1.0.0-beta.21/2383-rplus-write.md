- **A write after a read on a file of `r+` goes to the place of the read:** after `gets`, `puts` wrote at the end of the bytes that the channel had read ahead. It now writes after the line, as in Tcl (#2383).
<!-- area: Compatibility -->
