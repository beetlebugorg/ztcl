- **The runtime of the mode native in the releases** (#2379): each release has `libztcl-runtime.a` for Linux and macOS as the runtimes `native-TARGET`. `ztcl build` downloads it for the commands in Rust of the mode native as it does a runtime of `--target`, with the signature and the SHA-256 checked, and `ztcl runtime install native-TARGET` gets it in advance.
<!-- area: Tools -->
