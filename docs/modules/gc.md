# Module `ztcl::gc`

`ztcl::gc` gives the counts of the collector of the heap of an interpreter tree: the pauses, the time of the marks and the sweeps, the bytes of the heap, the bytes that the program allocated, and the resident set of the process. It is the dashboard of the work on the collector (ztcl#526), and of a host that reads the memory of its scripts.

```tcl
ztcl::gc reset
run_the_work
set s [ztcl::gc stats]
puts "[dict get $s collections] collections, p99 pause [expr {[dict get $s pause_p99_ns] / 1000}] us"
puts "peak heap [dict get $s heap_peak] bytes, resident set [dict get $s rss] bytes"
```

The command is not a package: it exists when the embedder turns on the capability `meter`, as `ztcl::meter` does, and it is absent otherwise. The counts of time and of the resident set depend on the host, so the capability is off by default, as the clock is.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::gc)

| Command | Description |
|---|---|
| [`ztcl::gc stats`](https://beetlebug.org/ztcl/reference/ztcl-gc/stats/) | Gives a dict of the counts of the collector. |
| [`ztcl::gc collect`](https://beetlebug.org/ztcl/reference/ztcl-gc/collect/) | Runs a collection now. |
| [`ztcl::gc reset`](https://beetlebug.org/ztcl/reference/ztcl-gc/reset/) | Starts the counts again. |

[//]: # (end commands)

## The counts

The times come from a clock that does not go back. The collector reads it only at the start of a collection, at the end of its mark, and at the end of its sweep, so an allocation costs no more. The count of allocated bytes comes from the collections too: the blocks in use before a sweep, less the live bytes after the last one.

The heap counts only its own pages. The resident set also has the memory that the heap gave back and the system still holds, the memory of the rest of the process, and the code.

## The benchmarks

`bench/gc/` has a set of scripts for the collector, and `bench/gc/run.tcl` runs each one in a process of its own and prints a table of its counts. [The benchmarks](../../bench/gc/README.md) tells what each one measures.
