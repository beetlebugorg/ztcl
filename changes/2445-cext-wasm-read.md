<!-- area: Core -->
- **A read of a channel of a C package in the WebAssembly library flushes the output first** (#2445): when the channel type has a seek procedure, the bytes that `puts` left in the buffer now reach the channel before a `read`, as in Tcl and in the native build. The read gave the old bytes.
