<!-- area: Core -->
- **One channel layer for C packages** (#2445): the channel slots of a C package no longer have buffers, translations, encodings, and options of their own, native and in the WebAssembly library: each channel of a package is a channel of ztcl with the driver of the package. A channel that a package makes before any interp exists gets its channel of ztcl at its first operation.
