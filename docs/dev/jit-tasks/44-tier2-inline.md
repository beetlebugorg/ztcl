# Task 44: small procs inline in tier 2 loops

The plan of ztcl#2449. No code is written before the owner of the JIT work accepts this plan.

## Goal

A hot tier 2 loop that calls a small pure proc runs the body of the proc in its own machine code, with no write-back of the registers, no frame, and no tier 1 call. The interpreter, tier 1, and tier 2 give the same output, errors, compute units, and memory count (rule 10).

## The idea: inline only bodies that cannot fail visibly

The hard parts of an inline proc are the frame that `info level`, `info frame`, `uplevel`, `upvar`, and the error trace see, and an exit in the middle of the body. This plan removes both:

- A body is eligible only when it has no `invoke`, no helper call, no loop, and no access to a variable outside its own locals. Each command that can see or change a frame (`upvar`, `uplevel`, `info`, `global`, `variable`, `return -level`, `tailcall`, `yield`) is an `invoke` or a helper call in the bytecode, so this one rule keeps them out.
- Such a body writes only its own locals, which end with the call. So it has no effect that the caller can see until it returns.
- Each guard of the inline body exits at the `invoke` of the caller, before the call, with the steps of the call and of the body given back. The interpreter then makes the call itself, with its real frame. An error of the body (an overflow that goes to the helper, a domain error, a wrong type) is made there, with the true error trace.

So an exit never needs a frame of the proc, and tier 2 needs no new exit record.

## Eligible calls

The plan of the loop marks an `invoke` as inline when each of these holds at plan time:

1. The command site of the `invoke` has a cached command that is a `.proc`, and the plan reads its `Proc` and `Code`.
2. The proc has a `Code`, `has_args` is false, the count of words equals the count of parameters, no parameter has a default that the call uses, and `gc.precise` is off. These are the conditions of `callProcFast`.
3. The body is one part or a few parts with only forward jumps (`?:`, `if`), and each instruction is in the set that tier 2 compiles inline with `noCall` true: integer and double arithmetic, compares, `load` and `store` of its locals, `push` of a literal, `guard`, `step`, jumps, and `return` of one value. The kinds of the plan of the body come from the kinds of the arguments at the call site.
4. The body has at most 32 instructions (a first limit; the work measures it).
5. The loop holds at most 2 inline sites, and an inline body holds no inline site.

## The guard at the call site

The inline code starts with the checks that `opInvokeCached` makes, in the same order:

- The epoch and the namespace of the command site, as the inline check of tier 1 (`call_cached`). A renamed, redefined, or deleted proc fails it.
- The `Code` of the proc is the `Code` of the plan.
- `var_traces` is zero, and the proc has no execution trace.
- The level: `it.level() + 1 <= it.max_depth`, and the nesting count, as `takeFrame` and the `invoke` path check. A call that would fail with "too many nested evaluations" exits before the call, and the interpreter gives the error.

A failed check exits at the `invoke` with no step used.

## Compute units and memory

- The interpreter counts the step of the `invoke` and each `guard` and `step` of the body. The inline code joins them in the step check of the part, as task 34 does. An exit gives back all the steps of the call, because the interpreter makes the whole call again.
- The body allocates nothing, so no memory check is needed inside it. The frame of a proc comes from `free_frames` and its cells from `free_vars` after the first call. The loop runs at least 1000 passes in tier 1 before tier 2, so the interpreter has made the frame and the cells, and the memory count is equal at the entry. The work adds a test that shows this with `ztcl::memory`, and the plan rejects a site when the counts differ.

## The registers

The arguments are the stack places of the `invoke`. The locals of the body take registers from `extra_regs` and `extra_xregs` for the length of the inline code, and the result goes to the stack place of the result of the `invoke`. A body that needs more registers than are free is not inline.

## What does not change

- tier 1, the interpreter, and the bytecode.
- A loop with a site that is not eligible: the `invoke` stays a call out, as task 36 made it.
- arm64 and RV64: the first version is x86-64 only. The plan of the loop marks the sites, and the other back ends treat an inline site as a call out until they implement it.

## Files

- `src/jit/tier2.zig`: the eligibility of a site and the kinds of the body.
- `src/jit/tier2_lower.zig`: the steps of an inline part.
- `src/jit/tier2_x64.zig`: the guard and the inline body.
- `docs/dev/jit.md`: "Tier 2" says which procs go inline.

## Tests

- Unit tests of eligibility: a body with `upvar`, `uplevel`, `info level`, `global`, a call, a loop, a default argument, and `args` each is not inline.
- A loop that calls an inline proc, then in the loop renames it, redefines it, adds an execution trace, and adds a variable trace: each output equals the interpreter.
- An overflow and a domain error in the inline body: the error message and `-errorinfo` equal the interpreter.
- The compute limit stops the loop inside an inline body at the same instruction, and the memory count is equal.
- A recursion that reaches the nesting limit through an inline site.

## Acceptance

```sh
CAP zig build test
CAP tools/jit/jit-diff.tcl --tier2 --stress
CAP tools/suite.sh -j2 -a -r zig-out/bin/ztcl-suite -jit      # each file equal
CAP tools/bench/jit-perf.tcl --check jit2
CAP zig build jit-fuzz -- --tier2 --stress 32 --count 1000000
```

The work adds `bench/inline.tcl`, a loop that calls a proc of two lines, with its gate in `bench/jit-gates2.tsv` from the measured count.

## Out of scope

- Procs with a call, a loop, a helper call, or access to an outer variable.
- Methods of TclOO and `apply`.
- Inline sites in tier 1.
