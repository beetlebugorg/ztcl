- **`interp share` and `interp transfer` pass each kind of channel to a child with a heap of its own.** Before, a child of an embedder that calls `ztcl_set_child_heap` could share no channel. The handler of `chan create` or `chan push` runs in the interpreter that made it.
- **A background `fcopy` goes on after `interp transfer` of one of its channels.** Before, it stopped, and the rest of the data was not copied.
<!-- area: Core -->
