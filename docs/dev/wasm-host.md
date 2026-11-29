# Import families of ztcl::wasm::host

`ztcl::wasm::host` (`src/wasmrt/host.tcl`) gives a WebAssembly module typed imports for a feature of ztcl. [The module page](../modules/wasm-host.md) has the rules and the family `vm`. This page has the design and the candidates for the next families.

## The design

- A family is a Tcl namespace with a proc `gate`, a proc `code`, a proc `release`, and one proc for each import. `::ztcl::wasm::host::Family` adds it to the table. `host.tcl` has the parts that each family uses: the context of an instance, the checks of byte ranges, the lists of words, the buffers of results, the error codes, and `last_error`.
- `gate` checks the capability of the feature and the options of the grant. It runs before the instantiation, so a host with no capability cannot give the family.
- Each import calls the command of the feature in the interpreter of the host. So the capabilities, the root folder, the network policy, and the limits of the interpreter apply to each call, with no second copy of a policy.
- The host side is Tcl. A memory range goes through `ztcl::wasm memory`, which checks it against the size of the memory at each call. Bytes go as byte strings and text through `ztcl::wasm memory string`, so the family needs no `encoding` and no capability `channels`.
- The compute limit stops a module in an import. At the limit, a `catch` in the proc of an import does not see the error (`Interp.uncatchable`), so the call of the module ends.

## A blocking import

The engine calls an import of `-imports` with `Interp.evalWords` on the thread of the interpreter, and waits for its result. During the call, the engine does not run, and the event loop runs only if the Tcl code of the import runs it. `ztcl::vm exec` waits for the agent of the guest in native code (`vmagent.exec`): it uses no compute units while it waits, so the compute limit cannot end the wait. Its `-timeout` is the most milliseconds with no output from the guest, and each output frame starts the time again. The family `vm` makes this the time limit of its `exec`, with a cap from the grant.

`ztcl::vm exec -stdin` sends the input after the request. A program that ends before it reads the input can make the agent close the connection, and the call gives `the connection to the agent of the guest vm1 failed: Closed`. The family gives no `-stdin` for an empty input, so a program with no input does not meet this case. A program that ends before it reads a non-empty input can still meet it.

## Candidates for the next families

The order is the value to a program in another language for the cost of the family.

1. **`tcl`: an interpreter with exact limits.** A child of `interp create` with a compute limit, a memory limit, and a set of capabilities that is never more than the host's: eval, the result or the error, and the units and bytes used. Few languages have an embedded script engine with exact limits and a deterministic result. The cost is small: the child commands exist. The family needs the capability `interp`.
2. **`meter`: budgets and counts.** `ztcl::meter` gives the compute units, the time, the memory, and the I/O of threads. The cost is small. The counts of time depend on the host, so a module with the family is not deterministic.
3. **Isolated workers.** `thread::create -isolation` runs a script at a level (interp, process, vm), with messages. The value is high: a program in another language gets an isolated worker. The cost is medium: a message is a callback into the module, which the engine does not enter two times.
4. **`vt`: a terminal emulator.** `ztcl::vt` needs no capability and has bytes in and cells out. The value is high for a terminal UI. The cost is medium: the cells need a typed result form.
5. **`net`: sockets and TLS with the network policy.** `socket` and `ztcl::tls` check the network policy of the host at each connection, so a family keeps the policy. The value is medium: WASI preview 1 has no sockets. The cost is medium: a read needs a wait with a time limit, and the event loop needs the capability `event`.
6. **`pdf` and `typeset`.** No capability, and the output is bytes. The value is medium and the cost is medium, for the many calls of a page.
7. **`watch`.** `ztcl::watch` needs `file` and the event loop. The value is low: a module has no event loop of its own.
8. **`json`.** No capability. The value is low: each language has a JSON library.

Not a candidate: `ztcl::pty` and `exec`. A process of `exec` is outside the root folder and each limit, so a family cannot keep a sandbox at the import boundary. `sqlite` is a capability of its own: a family is possible, but a module can link SQLite itself, so its value is low.
