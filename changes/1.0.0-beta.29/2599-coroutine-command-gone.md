<!-- area: Core -->
- **A coroutine that deletes its own command** (#2599): the coroutine ends at its next `yield`, and the unset traces of its variables run. Before, it waited for the end of the interpreter. `catch` works in an unset trace of a coroutine that ends, and a `yield` there is an error, as in Tcl.
