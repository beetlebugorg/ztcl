- **libztcl targets Tcl 9.1 by default:** the kit of 9.1 has the headers of Tcl 9.1, a stub library, and a `tclConfig.sh`, and a TEA extension builds and loads against it. `-Dtcl-api=8.6` builds the library of Tcl 8.6, and the release ships both (#2401).
<!-- area: Embedding -->
