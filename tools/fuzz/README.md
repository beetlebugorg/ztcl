# Fuzzers

The fuzzers of ztcl. A differential fuzzer runs the same input two ways and compares the results. Each fuzzer has a seed option. The seed of a failure gives the same input again. The Zig fuzzers run through their step of `build.zig`.

## oom-fuzz.zig

Runs each case of `tests/unit/*.tcl` again and again, and refuses its first allocation, then its second, and so on. After each run it checks the counters of the interpreter, the answer of a fixed second script, and that no byte is left after `deinit` (ztcl#2613). Run it after a change of code that allocates and changes a count or a list.

```sh
zig build oom-fuzz -- --max 60 tests/unit/procs.tcl
zig build oom-fuzz -- --script N --at N --once --trace tests/unit/procs.tcl
```

The second line runs one case of a line `FAULT` and prints the stack of each block that is left. The top of the file has the other options. The workflow `compat-nightly.yml` runs the cases of `tests/unit` each night.

## jit-fuzz.zig

The differential fuzzer of the JIT. A seed gives one random Tcl program. The program runs in the interpreter and in each mode of the JIT, and each run must give the same result as the interpreter. A second pass runs it with a random compute limit and a random memory limit.

```sh
zig build jit-fuzz -- [--seed N] [--count N] [--seconds N] [--tier2] [--stress N] [--corpus DIR ...] [--replay FILE] [--out DIR]
```

Not run here: CI runs it for 600 seconds. It prints the count of programs and each difference with its seed.

## proc-fuzz.zig

The differential fuzzer of random procs (ztcl#1603). A seeded generator makes small Tcl programs that always end. Each program runs in the interpreter, the JIT, AOT code, and tclsh, and the results must be equal.

```sh
zig build proc-fuzz -- [--seconds N] [--seed N] [--tclsh PATH] [--no-tclsh] [--no-aot] [--keep-going] [--tcl 8.6|9.1]
```

Not run here: the check `proc-fuzz` of `./dev check` runs it.

## json-fuzz.zig

The fuzzer of the JSON parser. It makes random JSON texts and changes their bytes. The vector form and the scalar form of the parser must give the same result, and the same verdict as `std.json.Scanner`.

```sh
zig build json-fuzz -- [--seconds N] [--count N] [--seed N]
```

```text
json-fuzz: 2000 inputs, 1393 valid, no difference
```

## markdown-fuzz.zig

The fuzzer of the Markdown reader. It makes random Markdown texts from pieces of the syntax and reads each one as CommonMark and as GFM. Each read must not crash or leak, its events must be balanced and in order, and its HTML must match `toHtml`. The patterns are known cases of quadratic time: each one must take linear work.

```sh
zig build markdown-fuzz -- [--count N] [--seed N]
```

```text
2000 inputs, 18 patterns: ok
```

## html-fuzz.zig

The fuzzer of the HTML parser (`src/html/`). It makes random texts from pieces of HTML (text elements, tables, selects, templates, SVG and MathML, formatting elements, forms, and framesets) and random bytes: CR, NUL, controls, bad UTF-8, noncharacters, and lone surrogates. For each text, `prepare` must give the bytes of a scalar form, and the tokens and the errors with the vector scans of runs must equal those with each character through `consume` (`Tokenizer.runs` false). A start tag of a text element switches the state, so the runs of RCDATA, RAWTEXT, script data, and PLAINTEXT get inputs too. Each input also makes a tag of 10 to 60 attributes with names from a few letters: the attributes must be the first of each name, with one error for each other one, past the size at which the tokenizer checks with a hash set. The tree builder parses each text as a document and as a fragment in a context of the seed, with the scripting flag of the seed: the links of the tree must agree (parent, siblings, last child, template content) with no cycle, and the errors must be in order. The debug allocator checks for leaks. Then the time of 2n repeats of each pattern, and of a tag of 2n distinct attributes, must be at most 3 times the time of n, in two measures in a row. The patterns of the tree builder are the walks of the standard that could read the whole stack of open elements, the active formatting elements, the adoption agency, tables, and selects; some have a prefix written once, such as `<p><button>` and then `<div>` n times. A document that makes n² clones of formatting elements from 16n bytes must stop with `error.DocumentTooLarge`, and a document nested 200,000 deep must parse, with links that agree.

```sh
zig build html-fuzz -- [--seconds N] [--count N] [--seed N]
```

```text
html-fuzz: 144384 inputs, 22 patterns: ok
```

## point-wasm-fuzz.zig

The differential fuzzer of compiled point procs. For each case it makes a random proc and random points, runs `Program.run` and `point.runSlow`, and compiles the proc to wasm in the SIMD form or the scalar form. All results must be equal, bit for bit.

```sh
zig build point-wasm-fuzz -- [--count N] [--seed S] [--batch B]
```

Not run here: it needs Node.js and a wasm build. It prints the count of cases and each difference.

## wasm-aot-fuzz.tcl

The differential fuzzer of procs compiled to wasm. It writes programs of the generator of `jit-fuzz.zig` and runs each one with `tests/web/wasm-aot.mjs`: in the interpreter of `ztcl-aot.wasm`, and with its procs compiled to a module.

```sh
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fuzz/wasm-aot-fuzz.tcl [-s SEED] [-n COUNT] [-k SWEEP] [-g GC_STRESS]
```

Not run here: it needs Node.js and the wasm build of the AOT tests.
