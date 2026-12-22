# Metrics: the core and the plan (#1299)

This note has the design of the metrics core in `src/metrics/metrics.zig`, the numbers of its benchmark, and the proposal for the interpreter and for `ztcl::metrics`. The core is done, with its unit tests. No command, no capability, and no part of the interpreter uses it. The proposals need the choices of the owner in the last section.

## What exists

| Counts | Where | How it counts | What it is for |
|---|---|---|---|
| Compute units, time, memory, I/O | `meter.zig` | Each interpreter keeps a mark and adds the difference to a `Meter` at a sync point, under the lock of the `Meter` | Billing: budgets, signed records |
| JIT compiles, exits, code bytes | `jit.zig` `Stats` | Plain fields of the JIT state of the interpreter | `--jit-stats`, `observe` |
| Memory, collections | `interp/counting.zig`, `heap.zig` `Heap.Stats` | Plain fields of the interpreter | The memory limit, `--report`, `observe` |
| Stack of procs | `observehook.zig` | The interpreter writes a text in a seqlock at a limit check, when a reader asks | `observe` |

These have one owner thread for each count, and a copy at a sync point. The metrics core has the same shape: each thread writes only its own cells, and a reader adds them.

## The parts of the core

- `Registry`: the table of series, with a fixed limit of series (256 by default) and of cells (8,192 by default).
- `Counter`, `Gauge`, `Histogram`: small handles from a declaration. The declaration checks the name, the unit, and the labels. The same declaration again gives the same handle.
- `Local`: the slot of a thread, a block with one u64 for each cell of the registry.
- `Snapshot` and `diff`: a copy of all series, and the change between two copies.

### The slot of a thread

A thread calls `Registry.join` and gets a `Local`. The owner of the thread keeps the pointer: an interpreter can have it in a field, and a thread with no interpreter keeps it on its stack. `Local.add` and `Local.record` get the pointer as a parameter. The core has no `threadlocal`, for these reasons:

- One thread can use more than one registry (the group and the process), so a `threadlocal` needs a table by registry.
- Zig runs no code of a `threadlocal` when a thread ends, so the end needs an explicit call in each design.
- A JIT can write the address of a cell in the code, because the address of a cell in a `Local` does not change.

The block has all cells of the registry from the start. So a declaration never touches the blocks of other threads, and a record never checks for a missing cell. The price is memory: 8 bytes for each cell and thread, 64 KB with the default limits. A histogram has 497 cells (3,976 bytes for each thread), so the default registry has room for 16 histograms.

A record is a load, an add, and a store. The load and the store are atomic with the order `monotonic`, which is a plain `mov` on x86-64 and a plain `ldr` and `str` on arm64. No locked instruction is necessary, because no other thread writes to the cell. A `Local` used by two threads at the same time loses counts. A `Local` can move to another thread when the two threads synchronize.

### The end of a thread

`Registry.leave` adds the cells of the block to the cells of the ended threads and frees the block, both under the lock of the registry. A snapshot has the same lock, so it sees the counts in the block or in the ended cells, and never in both. The memory of a registry depends on the threads that live, and not on the threads that ended. A thread that ends with no `leave` loses no count: its block stays in the sums until `Registry.deinit`.

### False sharing

Each block starts on a cache line of its own and has a full count of lines. `std.atomic.cache_line` is 128 on x86-64 and arm64, which includes the pair of lines that x86-64 loads at one time. Cells of one block share lines, and they have one writer. A snapshot reads the lines of a block, so the owner has a miss for each of these lines at its next record.

### The gauge

A gauge has a last value, and the last `set` can come from any thread, so it cannot be a sum of slots. It is one shared cell on its own cache line. `set` is one atomic store and `add` is one atomic add. Both work from any thread, and a value stays when the thread ends. The atomic add costs more than a counter, and many threads that change one gauge wait for its cache line. A level with a very hot path uses two counters, one for the ups and one for the downs, and the reader subtracts.

All values are integers, so the sums are exact and do not depend on the order of the threads. A counter and the sum of a histogram wrap at 2^64, and `diff` stays correct through one wrap.

### The histogram

The buckets have base 2 with 8 equal parts in each power of 2 (`sub_bits = 3`). The bucket of a value comes from a count of leading zeros and two shifts. The 496 buckets cover each u64, so no value is out of range and no option for a range is necessary.

- Each value below 16 has its own bucket, so it is exact.
- A quantile gives the middle of the bucket with the nearest rank. Its error is at most 1/16 (6.25%) of the true value. One more bit gives 1/32 with 960 buckets, two times the memory.
- Two histograms with the same buckets add with no loss. This is how the threads and the ended threads add.
- The highest value of a bucket is the `le` bound of the text form of Prometheus. The native histograms of Prometheus and the exponential histogram of OpenTelemetry have logarithmic bounds, so an export to those forms needs a conversion with its own error.

The histogram keeps the sum of the values and no minimum or maximum. A `diff` cannot give the maximum of an interval from two maxima.

### The snapshot

`Registry.snapshot` works at any time and from any thread. It has these guarantees:

1. Each cell is a full value. No read is torn.
2. For each thread, the counts of a later snapshot include the counts of an earlier one.
3. The count of a histogram is the sum of its buckets, so the two always agree.
4. The sum of a histogram includes each value that a bucket has. The writer changes the sum first, and the store of the bucket is a release. The reader reads the bucket first. The sum can also have values that the buckets do not have yet, when a thread records during the snapshot.
5. A snapshot after the writers stop or synchronize with the reader is exact. This includes each snapshot of an interpreter with one thread, so its output is deterministic.

There is no relation between two metrics while threads write: a snapshot can have a later count of one and an earlier count of the other. A full stop of the writers needs a check in each record, or a wait for a safe point of each interpreter. Section "The choices" has it as an option.

The lock is a spin lock, as in the registry of `meter.zig`. Only declarations, `join`, `leave`, and `snapshot` hold it. A record never waits for it.

### A full table

A new series past the limit gives `error.SeriesFull`, and a histogram with no cells left gives `error.CellsFull`. `message` has the text of each error. The series that exist still count. Each text has a limit (128 bytes for a name, a unit, or a label value, and 1,024 for the help), and a metric has at most 8 labels. So the memory of a registry has a bound, also with labels of free text. A series never goes away.

### Builds with no threads, and WebAssembly

In a build with `single_threaded`, a record is a plain load, add, and store. The lock is an uncontended flag. The WebAssembly library is such a build. The WebAssembly build with threads has the atomic loads and stores of 64 bits in its instruction set. The spin lock does not wait on a futex, so it works on the main thread of a page. The core uses no clock: `Histogram` gets a number from the caller, so a build or an interpreter with no `clock` cannot read a time through it.

## The numbers

`zig build metrics-bench` measures them, and `zig build bench` runs the same benchmark after the point procs.

Each number is the CPU time of one record in ReleaseFast, on 2026-12-22, on a virtual machine with 4 cores of an Intel Xeon at 2.1 GHz with x86-64 Linux. A run has 10 million records. The columns are the lowest and the median of 9 runs. With 4 threads, they are of 3 runs of each thread. The times include the loop. No arm64 machine and no browser ran the benchmark.

| Case | Lowest (ns) | Median (ns) | Goal of #1299 |
|---|---|---|---|
| Empty loop | 0.31 | 0.31 | |
| Counter | 2.29 | 2.30 | Under 5 |
| Counter, 8 counters in turn | 0.37 | 0.38 | Under 5 |
| Counter, the `Local` from a `threadlocal` | 2.18 | 2.23 | Under 5 |
| Counter, 4 threads | 2.21 | 2.30 | Under 5 |
| Histogram, 4,096 values in turn | 2.51 | 2.52 | Under 20 |
| Histogram, one value | 2.45 | 2.46 | Under 20 |
| Histogram, 4 threads | 2.39 | 2.49 | Under 20 |
| Gauge `add` | 5.63 | 6.97 | None |
| One shared atomic add, not used | 5.62 | 5.72 | |
| One shared atomic add, 4 threads, not used | 96.05 | 122.77 | |
| One read of the clock | 38.30 | 39.41 | |

- The counter and the histogram meet their goals, and 4 threads do not slow each other down. One cell that 4 threads share costs about 50 times as much.
- One counter in a loop waits for its own last store, which is most of the 2.3 ns. With 8 counters in turn, the CPU overlaps the adds.
- The benchmark is a tight loop with the cells in the cache of the CPU. A record between other work can have a cache miss, which these numbers do not include.
- A timer reads the clock two times, about 77 ns, so the clock is most of its cost.
- A snapshot of 5 threads with all 8,192 cells in use needs 36 microseconds.

## The proposal for the interpreter

Nothing in this section exists.

- **A hot count of the interpreter stays a plain field.** The compute units, the JIT counts, the cache hits, and the allocations have one owner thread now. At the sync points of `meter.sync`, the interpreter adds the difference since the last sync to its `Local`. The hot paths and the code of the JIT do not change, so rule 10 is not at risk, and `tools/bench/jit-perf.tcl --check off` has no new cost to show.
- **An event of 100 ns or more records at once.** Examples are a compile of a body, a turn of the event loop, a message between threads, and a read of a channel. The interpreter has a field `metrics: ?*Local`, and null is off. The cost when off is one load and one branch.
- **`ztcl::meter` stays the source for billing.** A meter has a budget, peaks, sums of 128 bits, and signed records, and it saturates and does not wrap. The metrics have none of these. The metrics read the meter. #1299 has the opposite direction. Two counts of the same units could disagree.
- **`observe` reads a snapshot.** It has a thread of its own, and a snapshot needs no visit of the interpreter.
- **The clock.** `ztcl::metrics time` and `span` exist only in an interpreter with `clock`.

### What a child interpreter can read

A registry is the unit of access. A snapshot has all series of its registry, and there is no filter inside a registry that a bug could pass.

- A root interpreter and the threads of its group have one registry.
- A child interpreter with `ztcl::metrics` gets a new, empty registry. The memory limit of the child counts it, and its limits of series and cells are at most those of the parent. The child reads only its own series.
- The counts that the interpreter makes about a child go to the registry of the parent. The compute units and the memory of a child are visible to the child only when the parent gives them.
- The parent reads the registry of a child by its path. The parent can give the child a snapshot as a value, as with all other data.
- The registry of the process is for the embedder. No script reads it by default.

### The commands

`ztcl::metrics` has the commands of #1299: `counter`, `gauge`, `histogram`, `time`, `span`, `snapshot`, `diff`, and `format`. A snapshot is a dict, and its order is the order of the declarations. A declaration past the limit is an error with the code `ZTCL METRICS FULL`. Spans need a ring for each thread. The ring can be a second part of `Local`, and this step does not have it.

## The choices

1. **The group of a registry.** Proposed: one for each thread group, and a new one for each child. The other form is one for each interpreter, with a merge in the reader.
2. **The capability.** Counters and gauges reach no host. Proposed: a capability `metrics`, off by default, because each registry has memory and a snapshot shows the work of other threads of the group. The other form is on by default, as a plain library.
3. **`ztcl::meter`.** Proposed: the metrics read the meter. #1299 has the opposite direction.
4. **The error of the histogram.** Proposed: 6.25% with 4 KB for each histogram and thread. The other form is 3.13% with 8 KB.
5. **The default limits.** Proposed: 256 series and 8,192 cells, which is 64 KB for each thread that records.
6. **The gauge.** Proposed: integers only, with the last `set` as the value. A gauge of doubles needs a second kind.
7. **A full table.** Proposed: an error. The other form adds the counts to one series "other", as the overflow series of OpenTelemetry does.
8. **An exact snapshot over all metrics while threads run.** Proposed: no. It needs a stop of each interpreter at a safe point.

[References](../references/metrics.md) has the sources.
