<!-- area: Modules -->
- **`ztcl::agent` and `ztcl::code` read the size of an HTTP chunk as a number.** The size went into `expr` as text, so a model server could run Tcl code in the program that asked it. A reply with chunk extensions (`5;name=value`) works too.
