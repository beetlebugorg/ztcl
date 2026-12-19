<!-- area: Compatibility -->
- **A yield in an event handler of `vwait` or `update` in a coroutine:** it is the error "cannot yield: C stack busy", as in Tcl, where the event loop of these commands runs on the C stack. A `yieldto` there no longer resumes a coroutine that is still running (coroutine-7.13, coroutine-7.14).
