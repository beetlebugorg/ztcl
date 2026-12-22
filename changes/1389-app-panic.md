<!-- area: Tools -->
- **A smaller runtime for `ztcl build --strip` (#1389):** a panic prints its message and its address with no stack trace, and the runtime has no unwind tables, except on Windows.
