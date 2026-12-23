<!-- area: Core -->
- **A running trace blocks only itself** (#2599), as in Tcl. While an `enter` or `leave` trace of a command ran, the other traces of the command did not run. A trace that an earlier trace removed still ran when another one had the same words, or when it was a `rename` or `delete` trace.
