# tools/spec

The tools of the spec of the bytecode (`spec/vm.zs`). [docs/dev/spec.md](../../docs/dev/spec.md) has the design, the language, and the results.

| File | What it does |
|---|---|
| `zs.tcl` | Reads and checks a file of the spec: `ztcl --allow file,channels --tclsh tools/spec/zs.tcl check spec/vm.zs src/vm.zig`. |
| `gen.tcl` | Makes the validator procs and the step procs from the spec. `validate.tcl` and `step.tcl` load it. |
| `validate.tcl` | The validator of the spec. `dump DIR...` compares it with the verifier of the JIT on the records of `ztcl --spec-dump DIR`. `mutate DIR... -n N` compares the two on changed code. `gen OUT` writes the generated validator. Use `--allow file,channels,package`. |
| `step.tcl` | Runs the cases of each instruction in the interpreter, in the JIT (tier 1 and tier 2), and in the step rules of the spec, and prints each difference. Use `--allow file,channels,exec,package`. |

Make the records of a dump:

```sh
zig-out/bin/ztcl --spec-dump DIR script.tcl
```

For the Tcl test suite, give `./dev suite run -plain -runner WRAPPER` a script that runs `zig-out/bin/ztcl --spec-dump DIR "$@"`.
