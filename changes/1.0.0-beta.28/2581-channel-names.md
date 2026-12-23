- **A channel has one name in a tree of interpreters.** The interpreters of a tree number their channels with one count, so a child and its parent have no two channels with the name `sock0`. Before, `interp transfer` and `interp share` could replace a channel of the target with no error. A share or a transfer onto the name of another channel is now an error.
<!-- area: Core -->
