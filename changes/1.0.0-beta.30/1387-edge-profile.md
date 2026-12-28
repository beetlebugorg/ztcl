<!-- area: Tools -->
- **Add the edge runtime** (#1387): `zig build edge-runtimes` builds a small runtime for `ztcl build` on x86-64 Linux, arm64 Linux, and WASI, with the language, `ztcl::json`, `ztcl::tls`, and the capabilities of a server. `-Dprofile=edge` gives one build these parts, and `package require` of a module that a build left out names the feature.
