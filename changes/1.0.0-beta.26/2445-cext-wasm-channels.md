<!-- area: Core -->
- **The channels of ztcl in the WebAssembly library of C packages** (#2445): a build with `-Dcext-wasm=true` now has the channel code of ztcl, the first step to make the channels of a package channels of ztcl there. Behavior does not change: a package still writes to the embedder, and the capability `channels` stays off by default.
