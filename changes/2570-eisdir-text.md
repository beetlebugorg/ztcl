<!-- area: Compatibility -->
- At the level 9.1, an error of a directory (EISDIR) says "is a
  directory", in the message and in the error code, as Tcl 9.1 does.
  Tcl 8.6 still says "illegal operation on a directory" (#2570).
