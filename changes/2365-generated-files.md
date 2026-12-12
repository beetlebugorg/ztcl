- **Generated files are out of git** (#2365): the build makes the command table of the shell and the WASI 0.3 bindings, `zig build embed` makes `include/ztcl.h`, the docs build makes `docs/cli.md`, `docs/modules/wasm-device.md`, and the command tables of the module pages, and the tag of a release has the Go and Rust bindings. `docs/dev/generated.md` lists each one.
<!-- area: Tools -->
