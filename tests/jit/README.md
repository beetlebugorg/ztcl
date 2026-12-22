# JIT tests

The JIT turns busy Tcl procs into machine code. A script must not notice: the output, the errors, the count of compute units, and the memory count must be the same with the JIT and without it. Each script here tries a part of the language where the two could differ.

## How it works

`tools/jit/jit-diff.tcl` runs a script such as `array_elem.tcl` three times:

1. With `--no-jit`. This run is the reference. Its output must equal `array_elem.out`, which comes from the original Tcl (tclsh 8.6.16).
2. With the JIT from the first call.
3. With the JIT at its normal threshold, so a proc changes from the interpreter to machine code while it runs.

Runs 2 and 3 must equal run 1. A difference prints the script, the mode, and the two values.

## The folders

| Path | What it has |
|---|---|
| `*.tcl` and `*.out` | The scripts and their expected output. A script with no `.out` is compared only between the modes. |
| `sweep/` | Short scripts that run again for each compute limit from 0 up, so the limit stops them at each possible place. |
| `stack/` | Deep recursion. The JIT must use no more native stack than the interpreter. |
| `corpus/` | Scripts for the fuzzer (`--corpus`), which runs them with random limits. |
| `replay/` | Failures that the fuzzer found and saved, to run again with `--replay`. |

## To add a test

1. Write a script that puts the interesting code in a proc and prints the results.
2. Make the `.out` file with tclsh 8.6. It has the standard output, and then the error output.
3. Run the tool on your script.

The tool finds each new file by itself. A line `# jit-diff-flags: FLAGS` in the script adds options of `ztcl`. Without it, the script runs as Tcl 8.6.

## What to watch out for

- The output must be the same in each run: no times and no unseeded random numbers. The tool turns `clock` off.
- Never copy the output of ztcl into a `.out` file. It then proves only that ztcl equals itself.
- The compute units are part of the contract. Code that prints the right text and counts one unit too few is a failure.
- Other tools read this folder too: the checks of ahead-of-time code (`aot-check`, `aot-build`) and the WebAssembly compiler (`wasm-aot`). A new script runs there as well.

## How to run it

```sh
zig build -Dcext=true
T="zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-diff.tcl"
$T tests/jit/array_elem.tcl    # one script
$T                             # all scripts, the sweep, and the stack test
$T --stress                    # also with the stress modes of the JIT
zig build jit-fuzz -- --corpus tests/jit/corpus
```

## Read more

- [The JIT for users](../../docs/jit.md)
- [The design of the JIT](../../docs/dev/jit.md)
- [The tools](../../tools/jit/README.md)
