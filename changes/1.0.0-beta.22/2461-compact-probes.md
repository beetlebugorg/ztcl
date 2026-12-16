- **`compact` keeps the probes and the records of `ztcl::probe`** (#2461): a compact used to drop every probe and record. Now each probe moves to the new arena with its proc, command, and variable, and the records stay. A probed proc compiles again with its probes.
<!-- area: Debugging -->
