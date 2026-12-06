# ThreadSanitizer

`tsan.tcl` builds ztcl with ThreadSanitizer and runs the thread tests with it.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/tsan/tsan.tcl [-n runs]
```

The tool builds two runners for x86_64-linux-gnu: `zig-out/tsan` with ThreadSanitizer, and `zig-out/tsan-plant` with a planted race (`-Dtsan-plant=true`). Then it checks three things:

1. ThreadSanitizer reports the planted race in `tsv.opIncr` for `plant.tcl`.
2. With no suppression, ThreadSanitizer reports `thread.stopWorker` for `stop.tcl`.
3. The thread tests of `tests/thread/` with the suppressions of `tsan.supp` give no report.

Checks 1 and 2 show that the build finds a race in ztcl code. `-n` runs each test file that many times.

| File | What it has |
|---|---|
| `tsan.tcl` | The tool. |
| `plant.tcl` | Two threads that call `tsv::incr` at the same time, for the planted race. |
| `stop.tcl` | A cancel of a thread in a loop, for the known race of the stop flag. |
| `tsan.supp` | The suppressions of ThreadSanitizer for the known races. |

Not run here: the two builds with ThreadSanitizer last several minutes. The tool runs only on x86-64 Linux.
