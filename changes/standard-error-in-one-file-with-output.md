<!-- area: Tools -->
- **`ztcl script.tcl > log 2>&1` no longer loses text.** Without the capability `channels`, standard error wrote from the start of the file, over the text of standard output. Standard input that is a file is now also read from its current position, as in tclsh, and not from its start.
