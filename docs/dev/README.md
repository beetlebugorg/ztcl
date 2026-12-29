# Contributor docs

These files are the plans, the task lists, the reviews, and the test results of ztcl. The docs site does not publish them. The user docs are in [docs/](../) and on https://beetlebug.org/ztcl/.

| File | What it has |
|---|---|
| [design.md](design.md) | The design of the interpreter: values, bytecode, the evaluator, and the capabilities. Read it before you change the interpreter. |
| [architecture.md](architecture.md) | The module map of `src/` by area, the target layout by folder, the rules of the layers, file sizes, names, and the folder of a new feature (#537). |
| [generated.md](generated.md) | The files that the build, the docs build, or the release makes, which are not in git, and the files that stay in git with the reason for each (#2365). |
| [testing.md](testing.md) | The test commands, the Tcl suite, the size report, and the benchmark commands. |
| [fast-path-proofs.md](fast-path-proofs.md) | Methods that prove a compiled or fast form cannot differ from its plain form, and their order of work (#1233). |
| [compatibility.md](compatibility.md) | The result of each test file of Tcl 8.6.16. `./dev suite table` writes it. |
| [tcl9.md](tcl9.md) | The Tcl 9.1.0 baseline and the proposed choices. |
| [tips.md](tips.md) | Each TIP of Tcl 8.7, 9.0, and 9.1, and its status in ztcl. |
| [jit.md](jit.md), [jit-review.md](jit-review.md), [jit-tasks/](jit-tasks/README.md) | The JIT plan, its results, the review checklist, and the tasks. |
| [speed-compile.md](speed-compile.md) | The time of a full compile of an app in both JITs, the steps, and the compile-time regression check. |
| [perf-review.md](perf-review.md) | A performance review: the slow paths, with a measure and a proposed change for each one. |
| [perf-ideas.md](perf-ideas.md) | 12 ranked performance ideas with their measures, designs, risks, and checks. The scripts are in `bench/ideas/`. |
| [wasm-size.md](wasm-size.md) | The bytes of `ztcl.wasm` for each group of functions, and 8 ranked changes that make the download smaller. The size of each part of `ztcl-host.wasm` (#1261). |
| [interp-spike.md](interp-spike.md) | The profile of the bytecode loop, and the measures of two superinstruction experiments (#130). |
| [stdlib.md](stdlib.md), [stdlib-tasks/](stdlib-tasks/README.md) | The plan of the built-in modules, and the tasks. |
| [duckdb.md](duckdb.md) | The design of an optional module `ztcl::duckdb`: the build, the sandbox, the interface, and the size (issue 1248). |
| [tensor-gpu.md](tensor-gpu.md) | The design of the GPU backend of `ztcl::tensor`: CUDA through `dlopen`, kernels in PTX, tensors on the device, the agreement with the CPU, and the limits. |
| [init-and-packages.md](init-and-packages.md) | The design of `ztcl init` and `ztk init`, the project file `ztcl.project`, and dependencies from code hosts: paths, versions, the lock, the fetch, and the security rules. |
| [tls-speed.md](tls-speed.md) | The speed of the TLS record layer against OpenSSL, and the plan for the fast paths. |
| [zig-std-findings.md](zig-std-findings.md), [zig-std/](zig-std/) | Two problems in `std.crypto.Certificate` of Zig 0.17.0, the RSA-PSS padding check and the DER reader, with reproducers. |
| [threads-tasks/](threads-tasks/README.md), [threads-notes.md](threads-notes.md) | The tasks of threads, the state of each part, and the decisions. |
| [values.md](values.md), [values-tasks/](values-tasks/README.md) | The plan of faster values, and the tasks. |
| [wasi.md](wasi.md), [wasi-tasks/](wasi-tasks/README.md) | The plan of the WASI target, and the tasks. |
| [wasm-compile.md](wasm-compile.md), [wasm-compile-tasks/](wasm-compile-tasks/README.md) | The plan of point procs compiled to WebAssembly, and the tasks. |
| [wasm-component.md](wasm-component.md) | The plan and the design of components in `ztcl::wasm`: the types, the links, and the limits (#202). |
| [wasm-aot.md](wasm-aot.md) | The design and the state of procs compiled to WebAssembly functions (`ztcl compile --wasm`). |
| [wasm-host-tasks/](wasm-host-tasks/README.md) | The tasks of the WebAssembly host API: point procs from JavaScript, live output, and capabilities of the page (#26). |
| [dom-tasks/](dom-tasks/README.md) | The tasks of the capability `dom`: DOM access for Tcl in the browser (#85). |
| [web-api-tasks/](web-api-tasks/README.md) | The tasks of the bridge to the Web APIs from their Web IDL, and of Web Serial as a channel (#251). |
| [static-build.md](static-build.md) | The plan of static binaries with embedded files, the virtual file system, and cross-compiling (`ztcl build`). |
| [exec-windows.md](exec-windows.md) | The plan of `exec`, `pid`, and pipelines on Windows: the paths of the programs, the command line, the Job Object of each pipeline, and ConPTY. |
| [zones-windows.md](zones-windows.md) | The plan of time zones on Windows (#1104): the IANA data in the build, `TZDIR`, and the local zone from the zone setting of Windows. |
| [enclave.md](enclave.md) | The plan of ztcl in enclaves and confidential VMs (ztcl#180): the Windows part with VBS enclaves, the image, the host calls, `ztcl::enclave`, attestation, and signing. |
| [enclave-spike.md](enclave-spike.md) | The results of the spike of the VBS enclave: the build of `ztcl-enclave.dll` and each step of the host test on the Windows test machine. |
| [vm.md](vm.md) | The plan of microVMs on the native hypervisor (`ztcl::vm`, ztcl#203): the macOS spike with Virtualization.framework, the commands, the `vm` capability, the guest agent, and the KVM and HCS parts. |
| [vm-net.md](vm-net.md) | The plan of NAT networking for `ztcl::vm` (ztcl#461): the virtio-net device, the user-mode NAT in Zig, the policy, the speed design, and the measurements. |
| [metrics.md](metrics.md) | The design of the metrics core (#1299): the cells of a thread, the histogram, the snapshot, the numbers of the benchmark, and the proposal for `ztcl::metrics` with its open choices. |
| [isolation.md](isolation.md) | The plan of the protocol of isolated threads (ztcl#209): one protocol between a parent and a child of each level past `interp` (process, vm, wasm), with the frames, the handshake and the sealing, the messages of the Thread package, `tsv` through a broker, channel transfer, limits, and versions. |
| [ports.md](ports.md) | The plan of the macOS and Windows ports. |
| [linux-tasks/](linux-tasks/README.md) | The tasks of `ztcl::linux`: desktop portals and D-Bus calls (#110). |
| [cext.md](cext.md), [cext-tasks/](cext-tasks/README.md) | The result of the spikes of Tcl packages with C modules, the choice of path, and the tasks (#1). |
| [libztcl.md](libztcl.md) | libztcl, the drop-in library for libtcl8.6: the build, the exports, the tests, and the test subjects (#246). |
| [api-layers.md](api-layers.md) | The audit of the API layers of ztcl and ztk, the target design of comptime wrappers over one core, and the plan of the move (#2294). |
| [roadmap.md](roadmap.md) | The old roadmap. The issues and the milestones on GitHub replace it. |
| [release.md](release.md), [npm.md](npm.md) | The release process and the npm package. |

## The test suites

- ztcl aims to become a complete drop-in replacement for Tcl. It is not one yet. The sandbox stays the default, and host access stays an explicit capability of the embedder.
- The test suite of Tcl 8.6.16 is the measure of compatibility. Of the 46 494 tests in all 152 files, ztcl passes 37 413 on the suite runner (80.5 %), fails 3 044, and 6 037 are blocked. Of the 29 990 tests in the 77 files in scope, it passes 27 182, fails 1 031, and 1 777 are blocked. Of those passes, 1 735 need a test-only command. With the default runner, the pass rate in scope is 84.9 %. [Compatibility](compatibility.md) has the result for each test file.
- On the 37 core test files of Tcl 9.1.0, ztcl passes 9 298 tests, fails 2 799, and skips 529. ztcl follows Tcl 9.1 by default, and the parts of 9.1 that are not done are in [Tcl 9.1 and Tcl 8.6](../tcl91.md). [Tcl 8.6 and Tcl 9](tcl9.md) lists the differences and the proposed choices.

