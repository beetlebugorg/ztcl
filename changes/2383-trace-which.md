<!-- area: Compatibility -->
- **A delete trace finds its command during `namespace delete`:** `namespace which` in a delete trace gives the command of a namespace that a script deletes from outside, as in Tcl. A namespace that deletes itself while it runs still hides its commands.
