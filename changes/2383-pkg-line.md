<!-- area: Compatibility -->
- **The line of an error after a `catch` at the global level:** an `error msg info` in a later script of the global level, such as an `ifneeded` script, a body of `uplevel #0` or `eval`, or a handler of `after`, has the line of its own error, as in Tcl (package-3.26).
