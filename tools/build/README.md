# Build programs

Zig programs that `build.zig` compiles, and the module map of `src/`. Move or rename a file here only with its path in `build.zig`.

## test_runner.zig

The test runner of `zig build test`: the default runner of Zig with one more argument, `--shard=K/N`. `zig build test` runs one copy of the test binary for each shard, so the tests use all the cores. `-Dtest-shards=N` sets the count of shards.

```sh
zig build test
```

The last lines of a run:

```text
tcl-tests: 1529 pass, 0 fail, 0 skip, 14 files
```

`--list=ROOT` prints the names of the tests and runs none.

## dead-tests.tcl and dead-tests.tsv

The check for a test of `src/` that `zig build test` never runs, and the files with a reason, such as a test for Windows. [Testing](../../docs/dev/testing.md#a-test-that-never-runs) has the rule.

```sh
zig build test-names
tclsh tools/build/dead-tests.tcl
```

## tcl_tests.zig

The program of the Tcl unit tests. It calls the test host of `src/testhost.zig`, which runs the files of `tests/unit/`. `zig build test` runs it and prints the line `tcl-tests:` above.

## print_size.zig

Prints the size of each file that a build gives it. `zig build edge-runtimes` runs it on its runtimes.

```sh
zig build edge-runtimes
```

## suite_cmds.zig

The suite runner: the ztcl runner with stand-ins for some `test*` commands of the Tcl test binary. Only `zig build suite-runner` builds it. The library, the default runner, and the wasm build do not have these commands.

```sh
zig build -Doptimize=ReleaseSafe -Dtcl-api=8.6 suite-runner
./dev suite run -runner zig-out/bin/ztcl-suite
```

Not run here: a run of the suite lasts several minutes. See [../suite/README.md](../suite/README.md).

## modmap.zig and modmap.areas

The module map of a Zig source tree: the imports, the importers, and the tests of each file, the cycles, and the breaks of the layers of [docs/dev/architecture.md](../../docs/dev/architecture.md). `modmap.areas` gives the area of each file of `src/`. Give a new file of `src/` an area there.

```sh
zig run tools/build/modmap.zig -- --only summary
zig run tools/build/modmap.zig -- --only summary,areas,cycles,layers
zig test tools/build/modmap.zig
```

The start of `--only summary`:

```text
# Module map of `src/`

## Summary

| Item | Count |
|---|---|
| Files | 465 |
| Lines | 258132 |
| Test blocks | 1264 |
| Imports between files (test imports too) | 1891 |
| Cycles (components of 2 or more files) | 7 |
| Imports in a cycle | 1081 |
| Layering breaks | 117 |
| Files that no build root reaches | 0 |
```

## image-sample.zig

Writes a sample boot disk with the image writers of `src/image/`: an MBR with one FAT32 partition, the partition alone, its files, and a squashfs image. The check `image-writers` of `./dev check` compares them with the readers of the system.

```sh
zig build image-sample -- OUT
```

Not run here: the check needs the readers of FAT and squashfs of the system. Run `./dev check run image-writers`.

## split-check.tcl

Proves that a split of Zig files moves code and changes nothing: each function, constant, and test is there the same number of times, with the same text and the same comments. A test that is gone and a file that the list of the tests does not name are errors. So is a name in moved code that means another declaration in the new file: the compiler does not find it when the two have the same type.

```sh
ztcl --allow file,channels,exec,env --tclsh tools/build/split-check.tcl origin/main
```

```text
split-check: 24 files, 526 declarations, 0 differences, 97 more imports and names
```

The text says nothing about a helper that only Windows or macOS uses. Compile the tests for them too: `zig build test-bin -Dtarget=x86_64-windows` and `-Dtarget=aarch64-macos`.
