<!-- area: Core -->
- **`thread::detach` of a shared channel** (#2597): a channel that another interpreter also holds after `interp share` went to the other thread, and the interpreter kept a closed channel. `thread::detach` and `thread::transfer` now give the error `channel is shared`, as in Tcl.
