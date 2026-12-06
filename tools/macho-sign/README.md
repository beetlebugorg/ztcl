# macho-sign

`macho-sign IN OUT IDENT [ENTITLEMENT ...]` writes OUT, a copy of the Mach-O file IN with a new ad hoc signature and the entitlements, each with the value true. `zig build` signs the macOS `ztcl` with it, so `ztcl::vm` runs with no `codesign` step. The code of the signature is in `src/cli/macho.zig`.

It is not a tool to run by hand. `build.zig` builds it and runs it on each macOS build.
