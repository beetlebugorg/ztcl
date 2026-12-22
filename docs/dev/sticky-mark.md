# Sticky mark bits (#289, step 2)

This note is a study. It has no code, and no build and no test ran for it. It reads the code of `31e116b1` (2026-12-22). It lists the writes to old blocks, the remembered set, the check mode, the cost, and a plan with a stop rule for each stage.

**Conclusion: no-go for the write barrier now, go for stage 0.** The barrier is small, because most blocks need none. The gain is the problem. With the pacing of today, a partial mark saves at most 25 % to 50 % of the mark of a growing structure, and a rule that bounds the garbage of old blocks removes that part too. The gain is in a script with a large live set and much garbage. Stage 0 measures this gain with no barrier and no risk.

Each instruction count and each percentage of this note is an estimate, from the code or from the model below. No number of this note is a measurement.

## The facts of today

- `collectOnce` (`src/heap.zig`) marks from the roots, and `sweep` sets `free = ~mark` for each block and clears the mark bits. The collector moves no block.
- A block has one of four layouts, from the bits `vals` and `vhead` of its span: plain words, values, values after a list head, or a variable cell (`markValues`, `markCell`). A block of a span with `noscan` has no address.
- A collection starts at a safe point (`memPointBody` in `src/interp/limits.zig`). Only the stress mode of a native build also collects inside an allocation (`stressTick`).
- `sweep` sets the next threshold to 4 times the live bytes that a scan reads when more than half of the heap lived, else to 2 times, and to at least 4 MiB (`min_threshold`).
- Step 1 of the issue is not complete: `src/heap.zig` has no `@prefetch` and no `allocSmall`. The threshold of 4 MiB is there.

## The design

An old block is a block that lived through the last collection. Its mark bit stays set after the sweep. A partial mark starts with these bits and scans the roots, the old blocks that can have changed, and each young block that they reach. A full mark clears the bits first.

A barrier at each write to each block needs hundreds of sites: each command keeps lists, maps, and records in the heap through `it.alloc()`. So the design splits the blocks with addresses into two sets, with one more bitmap in the span, `tracked`:

- **Tracked**: the buffers and the heads of lists and dicts. Each write of an address to such a block after its birth has a barrier. A partial mark scans a tracked old block only when its chunk is dirty.
- **Untracked**: each other block with addresses. A partial mark scans each old one. A write needs no barrier.

The default is untracked, so a new kind of block in a new module is safe with no work of its author.

The bits `vals` and `vhead` can not serve as `tracked`. The chunks of the word stack get `vals` too (`stackGrow` in `src/interp/eval.zig`), and the interpreter and the JIT write to them at almost each instruction. They must stay untracked. The other direction fails too: `wrapList` and `sublist` (`src/value.zig`) and `appendPair` (`src/dict.zig`) make the `ListObj` in a plain block of its own. With no mark as tracked, a partial mark scans the head of each dict.

## The writes to old blocks

"Barrier" is a write of an address to a tracked block. "Scan" is an untracked block that each partial mark scans, so the write costs no instruction. "Root" is memory that each mark reads.

### Cells, frames, and arrays

| Place | File and function | Rule |
|---|---|---|
| A value in a cell | `src/interp/vars.zig` `setVar`, `newLocal`; `src/vm.zig` `storeOther`, `foreachAdvance`, `foreachNextLists`, `opLrangeAssign`, `lsetOp`, `lspliceOp`, `opLappend`, `opDictUpdateDrop`; `src/interp/procs.zig` `bindFast`; `src/interp/resolve.zig` `evalFast`; `src/interp/call.zig` `ownList`, `storeGlobal` | Scan |
| A link in a cell | `src/interp/vars.zig` `findVarIn`, `linkGlobalSlot`, `linkVar`; `src/interp/links.zig` `linkFast`, `relink`, `elemCell` | Scan |
| A cell from the free list | `src/interp/vars.zig` `newCell` | Scan |
| The number of a text, in a cell and in the item of the last `foreach` pass | `src/vm.zig` `shimmer`, `shimmerDouble`, `loopItem` | None: the new value has no address |
| The list of a text in a cell | `src/vm.zig` `listShimmer` | Scan |
| The value of a traced cell | `src/trace.zig` `write` | Scan |
| The entries and the index of a frame | `src/interp/vars.zig` `addEntry`, `globalEntry`; `src/interp/interp.zig` `Frame.findIndexed` | Scan |
| The word stack | `src/interp/eval.zig` `stackAlloc`, `stackGrow`, and each instruction of `src/vm.zig` | Scan |
| An element of an array | `src/interp/vars.zig` `setVar`; `src/vm.zig` `opStoreElem`; `src/interp/links.zig` `writeElemLink`; `src/trace.zig` `write`; `src/interp/interp.zig` `ElemPlace.finish` | Scan |

An array map is a `StringArrayHashMap` of the standard library, and its growth writes the keys and the values. As an untracked block, a large array costs a partial mark the scan of all its entries, but not the scan of the old lists in them. Stage 5 can change this.

### Lists and dicts

| Place | File and function | Rule |
|---|---|---|
| An append in place | `src/value.zig` `List.append`. Its callers are `src/vm.zig` `opLappend`, `opLappendItems`, `opLmapAdd`; `src/listcmd.zig` `lappendWith`; `src/more.zig` `lsetOwnedPath` | Barrier on the item |
| `lset` in place | `src/more.zig` `lsetOwned`, `lsetOwnedPath` (the item, the slot of a grown list, and the slot of a copied inner list) | Barrier on the item |
| `linsert`, `lreplace`, and `lrange` in place | `src/vm.zig` `lspliceOp` | Barrier on the range from the first changed item to the new end |
| A new pair of a dict | `src/dict.zig` `appendPair` | Barrier on the two items |
| A new value of a key | `src/dict.zig` `updateOwned`, `setElem`, `setOwnedPath` | Barrier on the item |
| `dict unset` in place | `src/dict.zig` `unsetOwned` | Barrier on the range that moves. An address can move from a dirty chunk to a clean chunk |
| **A read** that keeps the dict form of an inner text | `src/dict.zig` `getInOpt` (it writes the item through `@constCast`) | Barrier on the item |
| **A read** that makes the hash table of a dict | `src/dict.zig` `buildIndex` (`obj.index`) | Barrier on the head |
| **A read** that keeps the string form of a list | `src/interp/convert.zig` `listStr` (`o.str`) | Barrier on the head |
| The growth of a hash table | `src/dict.zig` `indexAdd` (`idx.slots`) | Scan: a `DictIndex` is untracked |
| The start of a buffer that moves | `src/vm.zig` `lspliceOp` (`obj.buf`) | None: the address stays in the same block |
| A list made with `allocList`, then filled | `src/listcmd.zig` `cmdLreverse`, `cmdLrepeat`; `src/tensor/cmd.zig` `nest`, `cmdRowbytes` | `nest` and `cmdRowbytes` allocate between the items, so the stress mode can make the block old before the fill ends. These need the barrier. The other two allocate no block in the loop |
| A buffer that becomes a list | `src/heap.zig` `markValues`, from `wrapList`, `appendPair`, and `src/json/build.zig` | See below |
| The items of a series | `src/value.zig` `Series.expand` (`s.list`) | Scan |

The three reads are the traps of this table. A search for the commands that write does not find them.

`markValues` is a trap too. A command can fill an `ArrayList` across a safe point, for example when it runs a script for each item. The buffer is untracked then, and its writes have no barrier. If a collection made it old, `markValues` must set each chunk of the block dirty at the moment when it becomes tracked. It has the span at that point, so the check is one test of the mark bit.

### Strings and caches

| Place | File and function | Rule |
|---|---|---|
| `append` in place | `src/interp/vars.zig` `appendStr` | None: the block has bytes only (`noscan`) |
| The list cache and the `subst` cache | `src/interp/state.zig` `ParseCache.find` | Root: `markInterpWords` reads the two caches. `dropAddressCaches` empties them at each collection |
| The caches of scripts, expressions, lambdas, and command values | `src/gc.zig` `markCache`, `sweepCaches` | The tables are outside the heap. `markCache` visits each entry in each mark, so a new entry with an old text gets its mark |
| The parse cache of a word | `src/parse.zig` `Cache.setItems` | Scan |
| The resolved command of a site, the bytecode of a proc, the command table, the namespaces, and TclOO | `it.alloc()` in each module | Scan |
| The ends of growing strings, the owned element, and the item of a loop | fields of `Interp` | Root |

### Machine code

| Place | File and function | Rule |
|---|---|---|
| Inline `lappend`, tier 1 | `src/jit/tier1_x64.zig` `lappend`, `src/jit/tier1_a64.zig` `lappend` | Barrier |
| Inline `lset` with a dropped result, tier 1 | `src/jit/tier1_x64.zig` `lsetDrop`, `src/jit/tier1_a64.zig` `lsetDrop` | Barrier |
| Inline `lappend`, tier 2 | `src/jit/tier2_x64.zig` `lappend`, `src/jit/tier2_a64.zig` `lappend` | Barrier only in the branch that copies a `Value`. An item of the kind `int` or `double` has no address |
| `lset` and `dict` in tier 2 | a call of the helper (`src/jit/helpers.zig`), the function of `src/vm.zig` | The barrier of the interpreter |
| Stores to cells | tier 1 `store`, `incr`, `foreachNext`, `lassignDrop`; tier 2 `storeCell`, `writeSlotsOf` | Scan |
| Stores to the word stack | both tiers | Scan |
| The stamp of an item of `lindex` | tier 1 `lindex`, tier 2 `listAccess` (`own_stamp`) | None: the stamp is no address |
| AOT code | `src/jit/aot.zig`, with the emitters of tier 1 | As tier 1. `Layout` gets the places of the table, so `record_version` (`src/jit/layout.zig`) goes up, and a runtime then rejects old code |
| Procs compiled to WebAssembly | `src/wasm_aot/gen.zig` `fast` | None: the inline stores go only to cells and the word stack. `lappend` and `lset` call the helper |

### The C API and threads

| Place | File and function | Rule |
|---|---|---|
| `Tcl_Obj` records, C lists, and C dicts of libztcl and of C packages | `src/cext/obj.zig`, `src/cext/lists.zig` | None: the records are in C memory, not in the heap |
| A value of ztcl that C holds | `src/cext/vobj.zig` `link` (`Interp.hold`) | Root: `markInterp` reads the list of the held values |
| A variable that C writes | `src/cext/vars.zig` through `host.setVar`; `src/capi.zig` through `Interp.setVar` | The rule of `setVar` |
| The text of an object of a package | `src/cext/vobj.zig` `sweep`, a weak table | Works on the mark bits. An object of dead old text stays until the next full mark |
| `tsv` and the values that cross between threads | `src/tsv.zig`, `src/thread_share.zig` | None: `Shared` is outside each heap. `unshare` makes new blocks in the heap of the reader |
| The heap of a thread | `src/thread.zig` | Each thread has an interpreter with its own heap, so a heap has one writer. The barrier needs no atomic operation |
| A child interpreter in the heap of its parent | `src/child.zig` | One table for each `Heap`. The barrier reads it through `it.heap`, so parent and child use the same one |

### Other code that reads or clears the bits

- `freeNow` (`src/heap.zig`), the free of the parser (`Heap.eagerAllocator` in `src/heap.zig`, which `src/interp/scripts.zig` uses), returns a block at once. It must clear the `mark` and `tracked` bits. Else the next block at this address is old at birth: no sweep frees it before a full mark, and with an old `tracked` bit no partial mark scans it.
- `markOnly` clears each mark bit at its end. The next collection must then be full. `src/tensor/gpu.zig` `collectNow` uses it to find dead tensors, so it must run a full mark.
- A mark that fails clears each bit. The next collection must be full.
- `codestore.zig` and `proctmpl.zig` give back a use when its block has no mark. A use of a dead old block stays charged until the next full mark.

## The remembered set

One bit for each span has two problems. The barrier has the address of an item, so it must find the span first (`findCached`). And a large list is one span: one `lappend` to a list with a buffer of 8 MB makes the partial mark read the 8 MB.

The table here has one byte for each 4 KiB chunk, the unit of `chunk_shift`, with 2^16 bytes in a native build. The place of a byte is `(address >> 12) & 0xffff`. The barrier is a store of 1 with no lookup and no branch. Two chunks that are 256 MiB apart share a byte, and an extra scan is the only effect. WebAssembly can use 2^12 bytes, so that the table is no large part of a small memory.

The byte is the one of the first word of the record, since a record of 24 bytes can cross a chunk. A dirty chunk makes the mark scan each tracked old block that touches the chunk. In a large block it scans only the records that start in the chunk. A collection clears the table at its end.

The table is outside the memory count, as the records of the page pool are (`usePool`), so `memUsed` does not change. It exists from `Heap.init` on, because the barrier has no test for a null address.

### Why an extra scan is safe for the memory count

The live bytes must not depend on addresses (ztcl#2132), but the bytes that share a place do. The rule that keeps the count exact: a tracked old block with no write since the last collection has only addresses of old blocks. These have their mark, so an extra scan of the block marks no new block.

One case breaks the rule today. A string of length 0 can point to the end of its block, and this address is the start of the next block. `scanValues` and `scanCell` do not read the length. An extra scan can then mark a young neighbor. `scanValues` must skip a string of length 0 before the first partial mark. Stage 2 checks the rule: two table sizes must give the same live bytes.

### The cost of the barrier

Estimates, counted from the emitters and from the source. The fast path is a plain cell with no link.

| Write | Instructions of today | Barrier |
|---|---|---|
| Tier 1 `lappend`, x86-64 | 28 | 5 |
| Tier 1 `lappend`, aarch64 | 38 | 5 |
| Tier 1 `lsetDrop`, x86-64 | 22 | 5 |
| Tier 1 `lsetDrop`, aarch64 | 28 | 5 |
| Tier 2 `lappend` of a `Value` with a dropped result, x86-64 | 22 | 5 |
| Tier 2 `lappend` of a `Value` with a dropped result, aarch64 | 32 | 5 |
| Tier 2 `lappend` of an `int` or a `double` | not counted | 0 |
| `List.append`, with an `Allocator` in place of the interpreter | not counted | 8: the 5, and a test that the allocator is a heap |
| One item in `src/more.zig` or `src/dict.zig` | not counted | 5 |
| A head (`buildIndex`, `listStr`) | not counted, a small part of the hash or the string | 5 |
| A range (`lspliceOp`, `unsetOwned`) | the move of the items | about 6, and 2 for each 4 KiB |
| Each store of the table above in WebAssembly | not counted | 10 |
| Cells, frames, arrays, and the word stack | | 0 |

On x86-64 the 5 are: load `it.heap`, load the table, shift, `movzx` of 16 bits, and the store of the byte. `lappend` has the address of the item in `rax`, and `rcx` is free after the copy. On aarch64 they are two loads, `ubfx`, `mov`, and `strb`. So an inline `lappend` gets 13 % to 23 % more instructions. The share of a whole script is not known, and stage 3 measures it.

## The roots

**Conservative roots (native).** `markStack` reads each word of the native stack, with a margin. A word that is no pointer can keep a block, as today. With sticky bits, that block and all it reaches stay until the next full mark, and not only until the next collection. Native frames need no barrier: each mark reads all of them. The stack of a suspended coroutine is a large untracked block, so each partial mark scans it as a stack.

A native frame can also hold the address of an item across an allocation, such as `slot` in `lsetOwnedPath`. The barrier goes next to the store, with no allocation and no safe point between the two.

**Precise roots (WebAssembly and `-Dgc-precise`).** The mark reads the pins, the interpreters, and the levels, and no stack. It runs only at a clean point (`isClean`). The word stack and the cells are untracked, so a partial mark sees each value that a clean frame has there. No rule of the pins changes. The live bytes have no noise from a stack, so this build gives the strictest check. A precise build can wait long for a clean point. A full mark that is due must stay due until then. The code must fit in the size budget of the WebAssembly library, 504 KB gzip in the issue.

**The parallel marker.** The thread of the interpreter puts the old untracked blocks and the dirty ranges on the work list before `drain`. The workers of `par` then scan ranges as today. The mark bits go in with the same atomic OR, and the workers only read `tracked`. They do not read the table of dirty chunks. The test that starts the workers must change: `live_bytes >= par_min_live` is true for a large heap with a small partial mark, and the wake then costs more than the mark. The test must use the bytes on the work list.

**`compact`.** `run` in `src/compact.zig` copies the state to a new `Heap` and frees the old one. No collection runs in the copy, so `Copier` needs no barrier. Each block of the new heap is young, so the first collection after it is full by definition. The new heap gets a table of its own, and `it.own_heap.?.* = next` moves it with the other fields. `compact` runs with no script, no coroutine, and no child, so no machine code has the old address: the barrier loads it again at each write.

## When a mark must be full

- The first collection of a heap, and the first one after `markOnly` or a failed mark.
- `ztcl::gc collect` and `Interp.collect`, since a caller expects that dead blocks go.
- A collection that `giveBack` starts after the delete of a child.
- A counter above the memory limit. The error "the script used too much memory" must come only after a full mark.
- After 8 partial marks, or when the live bytes are 2 times those of the last full mark. The two numbers are proposals.

Each test reads counts of the heap and no clock or address, so the trigger stays a function of the allocation history.

## The gain

The model: `L` is the live bytes after a collection, the next one starts at `4L`, and a share `s` of the new bytes lives. The live bytes grow by the factor `r = 1 + 3s`. A partial mark saves the old part, `1/r` of a full mark. The model has no cost for the untracked blocks, the barrier, and the full marks, so the first three rows are an upper bound. Under a share of 1/3 the next collection starts at `2L` after some collections, which makes `r` smaller, so the fourth row is a range.

| Share of new bytes that lives | Growth `r` | Most of the mark that a partial mark saves (estimate) |
|---|---|---|
| all | 4.0 | 25 % |
| 1/2 | 2.5 | 40 % |
| 1/3 | 2.0 | 50 % |
| 1/10 | 1.1 to 1.3 | 77 % to 91 % |
| none, a steady live set | 1.0 | 100 %, or 87 % with one full mark in 8 |

The issue expects that step 2 removes most of the mark of a growing structure. The pacing already does this work: the sum of all marks of a structure that only grows is at most 4/3 of its last mark. In the first three rows the live bytes double at each collection, so the rule above makes each mark full, and the gain is 0. A weaker rule keeps more dead blocks.

The sweep does not get faster. It visits each span and each bitmap word as today. The shares of the collector in the issue (10 % to 30 %) include the sweep, and they are from a build with a first threshold of 16 MiB. So they are no base for a decision now.

## The check mode

The check needs two tests, because the first one alone misses errors.

1. **Compare with a full mark.** After a partial mark and before `sweepCaches`, save the mark bitmaps, clear them, and run a full mark from the same roots in the same native frame. Abort when a block has its bit in the full mark and not in the partial mark. The two bitmaps are not equal in general: a partial mark also keeps old blocks that died. So the test is `full & ~partial == 0`, and a test for equality aborts on correct code. Then put the partial bitmaps back, so that the sweep is the one of a run with no check.
2. **Check each clean block.** After a partial mark, read each tracked old block in clean chunks, and abort when a record has an address in a block with no mark. This finds a missed barrier also when another root still reaches the child, where the first test sees no difference. It gives the block and the item of the write, so the report names the parent.

The report has the address, the size, the layout, and the number of the collection. A sharing of bytes in the table can hide a missed barrier, so the second test must use a table with one byte for each chunk of the heap.

The mode is a flag of the `ztcl` program, `--gc-check`, that works in `ReleaseSafe`, with `--gc-stress N`. In the stress mode each collection is partial but one in 8. With `N` of 1, a block is old after the next allocation, so almost each write in place is a write to an old block.

A plant proves that the check works, as `-Djit_bug` does for the fuzzer of the JIT: a build option that leaves out one barrier. The check must abort for each barrier of the tables above.

### The fuzzer of the collector

`tools/gc-fuzz.py` is not in the tree. Commit `1ac04e19` deleted it on 2026-12-05. `tools/fuzz/` has no fuzzer of the collector, and `jit-fuzz.zig` runs its programs with the collector off. So the first work of stage 1 is to restore it from `1ac04e19^`, in `tools/fuzz/`.

The old tool made a random program from a seed, ran it with `--gc off` and with `--gc-stress N`, and compared the exit code, the output, and the compute units. It drives the check in this way:

- Each stress run gets `--gc-check`. An abort is a failure with its seed, also when the output is equal.
- The runs: no JIT, `-j` (tier 1 at threshold 0), and `-j -T` (tier 2 at a loop count of 2), each with `N` of 1, 7, and 64. A larger `N` lets blocks grow old in other groups.
- The grammar gets each row of the list table: `lset` and `dict set` with a path, `dict unset`, `linsert` and `lreplace` on the own variable, `lappend` in a loop, a dict with more keys than `index_min`, `dict get` with a path into text, and a list that is read as a string and kept. Each target must live through a collection before the write.
- A `-Dgc-precise=true` build runs the same seeds. `tools/fuzz/wasm-aot-fuzz.tcl -g N` covers the WebAssembly code.
- `tools/jit/jit-diff.tcl -x "--gc-stress 1 --gc-check"` runs the scripts of `tests/jit/` and `tests/mem/`.

## The plan

Each stage lands alone. A stage that meets its stop rule ends the work, and the result goes in this note.

| Stage | Work | Stop rule |
|---|---|---|
| 0. Measure | Step 1 of the issue first. Then a counter in a branch: keep the mark bitmap of the last collection, and count the bytes of each mark in old tracked blocks, old untracked blocks, and young blocks. Take `mark_ns` and `sweep_ns` from `ztcl::gc stats` for the scripts of the issue and of `bench/gc/`. No barrier, and no change of a result | Stop when the time of the old tracked part, less one mark in 8, is under 8 % of the wall time in each script but `bench/gc/live.tcl`, which was made for this case. Two or more scripts must pass |
| 1. The bits and the check | The fuzzer, `--gc-check`, the sticky bits, the full rules, and `freeNow`, with no tracked block. Each partial mark scans each old block | Stop when 10,000 programs of the fuzzer show a difference that is not fixed in 3 days, or when the time of the collector goes up by more than 2 % |
| 2. Lists and dicts, no JIT | The `tracked` bitmap, the table, the barriers of the list table, the skip of an empty string, and the plants. The JIT turns `tracked` off | Stop when a plant is not found, when the live bytes differ between two table sizes, when `tools/bench/jit-perf.tcl --check off` shows a slowdown above 1 %, or when the gain is under half of the estimate of stage 0 |
| 3. Machine code | The barrier in the six emitters, `record_version`, AOT, and the WebAssembly builds | Stop when a script of `bench/` with the JIT gets more than 2 % slower, when `memUsed` differs with the JIT on and off, or when the wasm library is above its budget |
| 4. Pacing and threads | The two numbers of the full rule, and the start test of the workers | Stop, and keep the numbers of stage 1, when the peak of the heap goes up by more than 10 % in a script of `bench/gc/` |
| 5. Arrays | Track the entries of an array map, with a barrier at each write of an element | Start only when stage 0 shows an old array part above 8 % of the wall time in two scripts |

The mode is on by default only after stage 3, with 24 hours of the fuzzer and no abort in each of the three JIT modes and in the precise build. The limits of the stop rules are proposals of this note.

## Go or no-go

- **Go** for step 1 of the issue and for stage 0. They change no result, and stage 0 decides the rest.
- **No-go** for stages 1 to 5 until stage 0 passes. A missed write is a use after free. The three reads that write and the change of a buffer to a list show that such a write is easy to miss.
- If stage 0 fails, close step 2.
