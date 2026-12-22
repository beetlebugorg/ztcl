- **A value of `ztcl.project` cannot have a line end or a NUL.** Before, a line end in `read_only` or `write` added a line to the manifest of the program, and that line could turn on a capability with no question of `ztcl run`. The writer of the manifest checks for it too. A line end between the elements of a list stays valid.
<!-- area: Tools -->
