# Allocation sinking in tier 2 (#2486, step 2)

This note is a design. It has no code. It gives the facts of tier 2 and of the memory count, the shapes to sink, the escape test, the rules that keep the JIT equal to the interpreter (rule 10), and the tasks in order. Step 0 of #2486 (the table of allocation sites) decides if the tasks start.

## The facts of today

- Tier 2 compiles loops with no inner loop (`src/jit/tier2.zig`). Each stack place and each slot has a kind: `int`, `double`, or `any`. An integer or a double is in a register, and a `Value` of these kinds has no heap block. So tier 2 allocates no block itself.
- Each heap block of a tier 2 loop comes from a helper call: `invoke` (a command such as `list` or `dict set`), `concat`, `word`, `number_form`, `append`, `lappend`, `lset`, `lsplice`, `lmap_add`, and `dict_update`. The helper runs the same code as the interpreter.
- The memory count is `Counting.used` (`src/interp.zig`): the bytes that the heap holds from the allocator of the embedder. These are spans of pages, not blocks. A block allocation changes `used` only when its size class has no free block and the heap takes a new span. A collection lowers `used` only when it frees a full span.
- `Heap.alloc` takes the lowest free block of the current page of its class. So the order of allocations decides which block each value gets, and when the heap takes a new span.
- The heap frees no block before the next collection (the first comment of #2486). A dead temporary of the interpreter holds its block until then.

## What a sink saves

A temporary that dies in the iteration that made it costs:

1. the allocation, and the work to fill the block (a copy of the text, the items of a list);
2. the mark and the sweep of its block at the next collection, and a larger heap;
3. for a lookup key: the hash of the new string, after the build of the string.

A sink removes 1 and 2. For a key, it can hash the parts and compare them with no build of the string.

## The shapes

| Shape | Example | The consumer reads | What the sink does |
|---|---|---|---|
| K: a lookup key from a concat | `dict get $d key$i`, `info exists a(k$i)`, `$a(k$i)` | the bytes of the key, one time | Hashes the parts in order, and compares each candidate key part by part. No string. |
| L: a short list that a reader takes apart | `lassign [list $a $b] x y`, `lindex [list ...] 1`, `foreach {a b} [list ...]` | the items | Keeps the items in stack places (scalar replacement). No `ListObj` and no item buffer. |
| S: a string that only a compare or a length reads | `[string trim $line] eq ""`, `string length "x$i"` | the bytes, one time | Gives a slice of the input when the command allows it, or a buffer on the native stack. |
| N: the text of a number that only a concat reads | `key$i` with an `int` slot | the digits | Writes the digits into the buffer of the concat. No string for the number. |

In `bench/`, `bench/real/`, and `bench/compare/tcl/`, a search of the text finds shape K in `dictgrow.tcl` (`dict get $d key$i`) and shape S in `markdown.tcl` (`[string trim $line] eq ""`). It finds no shape L. So the gain on the current benchmarks is small until step 0 shows more sites. Shapes K and N together are the first task: a key with a counter is the common shape of a dict or an array in a loop.

## The escape test

The test runs in the pass of the loop plan, one time for each place that a helper of the list above writes. The value of the place does not escape when each of these is true:

- Each read of the place is by a consumer that reads the value and keeps no reference. A table in `tier2.zig` gives each such consumer: `dict get`, `dict exists`, the read of an array element, `lindex` with an integer index, `llength`, `string length`, `eq` and `ne` (`str_eq_jump`), `lassign_drop` (it keeps the items, not the list), and `foreach_next` with a list of shape L.
- No `store` or `store_pop` writes the place to a slot, and no helper gets the place as an argument outside the table.
- The place dies before the jump back to the head and before each exit of the loop.
- The command of each `invoke` in the test is the built-in command. The entry of tier 2 and each call that can run a script already check the epoch, and a change of a command changes the epoch. So the name resolves one time, when tier 2 compiles the loop.

A value that fails one test goes through the helper, as now.

## Rule 10: the same count, units, and limits

The JIT and the interpreter must give the same output, errors, compute units, and memory count. A sink does not allocate, so it must leave the heap in the state that the interpreter leaves.

**The choice: the interpreter frees the same temporary at once.** Item 1 of the first comment of #2486 (an explicit free of a block with no other reference) goes first. The interpreter frees the temporary of each shape at its consumer. The free puts the block back as the lowest free block of its page, so the next allocation of the class takes the same block again. After the allocation and the free, the heap and `used` are as before. The sink then equals the interpreter only on this condition:

- **The fast path of a sink:** the class of the block has a free block in its current page. Then the interpreter takes no span, and `used`, `mem_peak`, and `trip` do not change. The sink reads the free bitmap of the page (one load and one test) and does no allocation.
- **The slow path:** the class has no free block. The interpreter takes a new span, and `used` goes up and can reach the memory limit or the point of a collection. The sink then calls the helper, which allocates and frees as the interpreter does. So a collection and an error of the memory limit come at the same point in both paths.

For a block of variable size (shapes K, S, and N), the sink computes the size of the request as the helper does, and the class from it with `classOf` of `heap.zig`, which the JIT cannot call yet (it is private). Constant sizes (shape L) give the class when tier 2 compiles the loop.

The other rules:

- **Compute units.** The sink charges the steps that the helper charges for the same input, in the same order, with the step check of the part. The units of a command that depend on the size of its input (the bytes of a key, the items of a list) come from the same function as the helper.
- **Errors.** Each error of the helper also comes from the sink, with the same message, or the sink goes to the slow path for each input that can fail. A wrong type of an item (shape L) and a missing key (shape K) go to the helper.
- **Other counts.** Each counter that `Heap.alloc` or the helper changes, such as the allocation counts of `ztcl::meter` and of the observe service, changes in the sink the same way. The first task lists these counters and their effects.

**The other choice, not taken:** the sink allocates the block (one bitmap write) and does not fill it. The heap state then stays equal with no change to the interpreter. It keeps cost 2 (the mark and the sweep of the block), so it saves less. The conservative scan can also mark the block of the interpreter and not the block of the JIT, and the two collections can then free different spans. It stays as the fallback if the explicit free does not land.

## Proofs and tests

- `jit-prove` proves the fast path of each shape against its slow path with the helper as a function with no model. One example: the bitmap test and the branch to the helper.
- `tests/jit/sink_*.tcl` test each shape: a key with a counter, a list of each length up to 4, an empty list, a missing key, and a command that a script renames inside the loop.
- A test of the memory limit runs each shape with a limit near the point where the class needs a new span. The error comes at the same iteration with the JIT on and off.
- `tools/jit/jit-diff.tcl` with `--stress` (the collector at each allocation point), and the `observe` tests of `src/observe_tests.zig`, compare the counts of the two paths.

## The tasks in order

1. Step 0 of #2486: the dynamic count of each shape on `bench/` and `bench/real/`. A shape with less than 1% of the allocations of the corpus has no task. The census tool of the JIT (`tools/jit/jit-census.zig`) can count the static sites, and a counter in the helper of each consumer can count the runs.
2. The explicit free of a temporary in the interpreter for each shape that has a task, with a test of the heap state after an allocation and a free. This is also a gain with the JIT off.
3. The list of each counter that an allocation changes, and the escape test in the loop plan, with tests of the plan. No machine code yet.
4. Shape K with shape N: the lookup with a key in parts, for `dict get` and the read of an array element. Its table goes on #2486.
5. Shape L, then shape S, each with its table.
6. The same in the arm64 back end (`tier2_a64.zig`), after a check on the Pi.

## Open questions

- Does the explicit free of item 1 keep the order of the blocks of a page exactly, so that the next allocation takes the same block? If not, the fast path needs a second condition.
- Must the hash of a key in parts give the same value as the hash of the full string? Yes, for a lookup in an existing dict. This needs a hash that can run over the parts in order. The hash of `src/` must allow it, or the sink builds the key in a buffer on the native stack and hashes the buffer.
- Does a slice of the input for shape S keep the input alive longer than the interpreter does? A slice holds no block of its own, so the count stays equal, but a collection can then keep the input.
