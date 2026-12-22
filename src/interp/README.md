# `src/interp`: the interpreter

This folder has `Interp`, the object that is one Tcl interpreter. It holds the commands, the variables, the call stack, the limits, and the caches, and it runs scripts. The parser, the bytecode, and the commands themselves are in files next to this folder.

`Interp` is one struct with its methods in many files. `interp.zig` has the types, the fields, and one line for each method. The body of the method is in the file of its concern, as a function with `it: *Interp` first. So `it.evalCmd(c)` runs `evalCmd` of `eval.zig`.

## How it works

The path of `greet Ann`, a call of a proc at the top level of a script:

1. `eval` (`eval.zig`) compiles the text to a `Script` with `compile` (`scripts.zig`). `evalTop` sets the state for one entry from the host, then runs the script with `evalScript`.
2. `evalScript` calls `evalCmd` for each command. A script that ran before, or that has a loop at its top, runs as bytecode in place of this (`vm.compileNamed` and `vm.run`).
3. `evalCmd` pays one compute unit, checks the memory, and evaluates each word with `evalWord` (`call.zig`). The words go on the word stack of the interpreter.
4. `resolve` (`resolve.zig`) finds the command. The call site keeps the answer until the command table or the namespace changes.
5. `call` (`call.zig`) runs it. A native command is a Zig function. `greet` is a proc, so `callProcFast` (`procs.zig`) handles it.
6. The first call uses the general path, `runProc`: it makes a frame, puts `Ann` in the first parameter, and compiles the body with `vm.compileProc`. Later calls can use the short path, `runProcFast`.
7. The result, or a Zig error such as `error.TclError`, goes back up. `noteLine` (`errors.zig`) adds the command to the error trace on the way.

## Where to look

| To change | Open |
|---|---|
| Which commands a capability turns on | `allowCommands` in `setup.zig` |
| How a new interpreter or a child starts | `init` and `initChild` in `setup.zig` |
| How a command name is found | `resolve.zig` |
| How arguments bind to parameters | `runProc` and `bindFast` in `procs.zig` |
| How a variable is read or written | `vars.zig`, and `links.zig` for `upvar` and `global` |
| An error message or `errorInfo` | `errors.zig` |
| The compute limit, the memory limit, or a cancel | `limits.zig` |
| The count of the bytes for the memory limit | `counting.zig` |
| A field of the interpreter | `interp.zig`, or a group of fields in `state.zig` |

## What to watch out for

- An `Interp` must not move after `init`.
- A value from `eval` is valid until the next call into the interpreter. Use `hold` and `release` to keep it, or `addRoot` for a range of your own memory.
- The collector runs only at the limit checks between two commands or two bytecode instructions. A native command that runs a script can therefore meet a collection. In a WebAssembly build the collector cannot read the native stack, and the pins of `../gc.zig` keep the values. Read the top of `../gc.zig` before you keep a value across a script.
- Host code that calls `evalCmd`, `callWords`, or `call` directly uses `enterHost` and `leaveHost`. Without them the call works, but no collection runs in it.
- A change of what a command name means must change `it.epoch`. The call sites, the bytecode, and the JIT trust their caches while the epoch is the same. `register` changes it, and `addCommand` has the proof of when it can stay.
- `error.TclError` is a Tcl error with its message in `it.result`. `TclReturn`, `TclBreak`, `TclContinue`, and `TclCustom` are the other return codes of Tcl. Make an error with `it.fail` or `it.failCode`.
- A script cannot catch the end of the compute limit or of the memory limit.
- The JIT must give the same result, error, compute units, and memory count. A change to the call path can need a change in `../jit/`.

## How to test it

```sh
zig build test                        # the unit tests and tests/unit/
zig build test -Dgc-precise=true      # with the collector of the WebAssembly build
./dev suite run                       # the core files of the Tcl 9.1 suite
```

`tests/unit/procs.tcl`, `tests/unit/namespaces.tcl`, and `tests/unit/caps.tcl` have cases for this folder. A build with `-Dcheck-caches` compares each cache hit with a new lookup.

## More

- [design.md](../../docs/dev/design.md): the evaluator, the table of caches, and the rules of safety.
- [limits.md](../../docs/limits.md): the limits as a user sees them.
- [embedding.md](../../docs/embedding.md): the API of an embedder.
