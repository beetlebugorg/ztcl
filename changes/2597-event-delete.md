<!-- area: Core -->
- **An event that deletes its interpreter** (#2597): a script of the event loop, the callback of `fcopy`, or a channel handler that deleted its own child interpreter could stop the program, or gave a background error of the deleted interpreter. The loop now goes on, as in Tcl.
