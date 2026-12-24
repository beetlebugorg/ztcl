<!-- area: Core -->
- **`yield` through a child interpreter** (#2597): a coroutine that yielded inside a call into another interpreter, such as `interp eval` of a child that calls an alias to `yield`, stopped the program. The `yield` now gives the error `cannot yield: C stack busy`, as in Tcl.
