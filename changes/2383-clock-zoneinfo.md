<!-- area: clock -->
- `clock` reads a zone `:NAME` that ztcl does not have from the TZif file NAME in a folder of `::tcl::clock::ZoneinfoPaths`, as tclsh does. It reads with `file` and `open`, so an interpreter without them finds no file. The time of a rule of a POSIX zone takes hours up to 167, such as `M3.5.0/100`.
