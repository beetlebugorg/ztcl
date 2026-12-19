- **A deep recursion of procs reaches its old depth again** (#2487): the call of a proc no longer holds the frame of the JIT preparation on the native stack.
<!-- area: Performance -->
