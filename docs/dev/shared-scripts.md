# Shared compiled scripts (ztcl#2534)

Goal: the interps of one process that source the same script text share
one compiled form, which cannot change. A child costs only its own state,
and a deleted child frees all of its memory. Results, errors, compute
units, the limits of each interp, and the agreement of the JIT and the
interpreter stay as now.

## What a compiled script holds today

A `parse.Script` and its `vm.Code` live on the heap of one interp and
mix three kinds of data:

| Kind | Fields | Shareable |
|---|---|---|
| Text and structure | `Cmd.words`, `Cmd.text`, `Cmd.line`, `Cmd.has_expand`, `Script.cmds`, `Code.ins`, `Code.tables`, `Code.ranges`, `Code.names`, `Code.max_stack`, `Code.params` | yes |
| Literal values | `Code.lits`, the values of `Word` literals | only if a value of one interp can be read by another: today each value is a record of the heap of its interp |
| Caches of one interp | `Cmd.cache`, `Cmd.resolved`, `Cmd.epoch`, `Cmd.ns`, `Cmd.fast`, `Cmd.hint`, `Cmd.dyn*`, `Cmd.sub_fn`, `Script.code`, `Script.runs`, `Code.hints`, `Code.jit*`, `Code.probed`, `Code.dropped` | no |

So the compiled form cannot be shared as it is: the caches of one interp
would be wrong in another, and its literals are records of one heap.

## Plan

1. **Measure first.** A test that makes N children, sources one large
   script in each (`src/library.tcl` and a Tk-sized script), and reports
   the bytes of each child by kind: parse trees, `Code`, literals, and
   caches. The Workshop number (2.3 MB for each child) comes from ztk; the
   split decides which step pays.
2. **Split the caches out.** Each `Cmd` and `Code` gets an index into a
   side table of its interp (`it.sites[k]`, `it.code_state[k]`) in place
   of its cache fields. The hot paths (`resolve`, `opInvoke`, the JIT
   entry) read one more pointer. This step alone changes no memory; it
   must keep the speed (bench/fib, forth) within 1%.
3. **A shared store.** A process-wide table, keyed by the hash and the
   bytes of the script text and the Tcl version, holds the immutable
   parse trees, `Code`, and literals in a region of their own, with a
   count of the interps that use each entry. Literals are frozen values:
   strings, ints, doubles, and lists of them, never shimmered in place
   (a shimmer makes a copy in the heap of the reader).
4. **Limits.** A shared entry counts once against the memory of the
   interp that made it, as now; a child that reuses it does not pay its
   bytes. A compute unit is charged as if the child compiled it, so the
   units stay the same.
5. **The JIT.** Machine code stays for each interp, built from the shared
   `Code`. The JIT keys its state by the side table of step 2.

## Risks

- Steps 2 and 3 touch each hot path of the interpreter and the JIT; rule
  10 and the suite floors gate each part.
- A frozen literal must never be written. A debug check of each write to
  a shared record finds a missed copy.
- Threads: each thread has its own heap today. The store needs a lock
  for its table only; its entries are read-only.

## First numbers

`ztcl::meter` gives the peak bytes of a child. A child that sources
`src/codetools.tcl` (56,825 bytes of text, all procs) in a namespace,
x86-64 Debug, main at 0f2d933d:

| Child | Peak bytes |
|---|---|
| Empty | 598,784 |
| After the source (the procs are defined, the bodies are not compiled) | +280,024 |
| After a call of each proc (compiled bodies, and what the calls made) | +1,208,240 |

So the compiled form of a library is about 25 bytes for each byte of
its text, and an empty child already costs 0.6 MB. Both are targets:
the base of a child may be a cheaper first step than the store.

## Decision needed

Step 1 is small and lands on its own. Steps 2 and 3 are weeks of work.
The owner decides after the numbers of step 1 whether the gain is in the
parse trees and `Code` (this plan) or elsewhere, such as the theme
sheets that ztk#2449 already shares.

## Step 2, revised: a shallow copy in place of a side table

The numbers on main (codetools.tcl, 63 procs, 45 KB of body text): the
procs after the source take 173 KB live; after a compile of each, 1.22 MB
live and 1.69 MB charged.

| Part | Count | Size each | Bytes | Kind |
|---|---|---|---|---|
| `Cmd` | 1,692 | 104 | 176 K | caches of one interp |
| instructions | 10,210 | 16 | 163 K | read-only |
| words | about 5,000 | 40 | about 200 K | read-only, but a `Part` points to a nested `Script` |
| ranges | 1,955 | 16 | 31 K | read-only |
| literals | 1,858 | | | records of one heap |

A side table puts one more load on each call, in the VM and in the JIT.
A shallow copy puts none: each interp keeps its own `Cmd` arrays and its
own `Code` header, with the caches in place as now, and these point to
the read-only parts of one shared copy: the instructions, the ranges,
the tables, the names, and the text. The hot paths do not change.

The cost of a child is then its `Cmd` arrays and `Code` headers, about
a third of the compiled bytes, and #2555 shrinks `Cmd`.

What a shared part must not hold: a pointer to a record of one heap. A
`Word` holds a nested `Script` in a `Part`, and a literal `Value`; a
`Code` holds `lits`. Step 3 freezes the literals in the region of the
store, and the copy of a child copies each nested `Script` with its
`Cmd` arrays.
