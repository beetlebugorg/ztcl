<!-- area: Fixes -->
- **An interpreter that cannot start for lack of memory frees all that it had** (#2597, #2613): in the WebAssembly build the pin list of the collector stayed, 136 bytes each time.
