- **`ztcl::speech`: the end of an interpreter frees its models and streams** with no `close`. Before, a model that a script did not close kept its memory after `Interp.deinit`. The commands of `ztcl_register` of the C API are freed in the same way (#2583).
<!-- area: Modules -->
