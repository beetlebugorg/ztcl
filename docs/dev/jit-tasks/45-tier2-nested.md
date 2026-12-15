# Task 45: nested loops in tier 2

## Goal

Tier 2 compiles an outer loop with its inner loops as one region (#2448). Today `planWith` (`src/jit/tier2.zig`) gives null for a loop with a loop head between its head and its back jump, so the outer loop of `bench/nested.tcl` runs in tier 1 and each of its passes enters the inner loop from tier 1.

## Steps

1. **Plan.** Drop the check of inner heads in `planWith`. The fixed point of the kinds runs to each back jump of the region: at an inner back jump, a slot whose kind differs from the kind at the inner head goes to `any`, as at the outer back jump. A second change gives null, as now.
2. **Parts and steps.** An inner head starts a part, as a branch target does now. Each part keeps its own count of steps, so a pass of the inner loop checks and subtracts its steps, and an exit in the inner loop gives back the steps of the instructions that did not run.
3. **Lowering (x86-64 and arm64).** The inner back jump is a jump to the label of the inner head, with the registers of the region live. The registers stay the same over the region: no slot moves to another register at an inner head.
4. **Exits.** An exit in the inner loop writes the registers and the value stack and resumes at its pc, as each exit does now. The kind keeps the number of the outer loop, so `resumeAt` counts the exit on the region. An exit at an inner head sets the counter of that head to at least 2, as at the outer head.
5. **Entry from tier 1.** `tierUp` of the outer head compiles the region. The inner loop keeps its own record: when the region is in use, the inner loop is entered from the region; when tier 1 runs the outer loop, the inner loop compiles on its own, as now.
6. **Calls.** A region with a call in the inner loop writes its registers to the cells before the call and reads them after, as a loop with calls does now (`plan.calls`).

## Rules

- The JIT and the interpreter give the same output, errors, compute units, and memory count for each script.
- Each exit of the inner loop resumes at the exact instruction and stack of the interpreter.
- The compute limit stops at the same instruction as in the interpreter.

## Acceptance

- A test of `src/jit/tests.zig` with `sameT2` for `for`, `while`, and `foreach` nested 2 and 3 deep, with a guard that fails in the inner loop and in the outer loop, and with a compute limit that ends in the inner loop.
- `lowerCheck` of the outer loop of `bench/nested.tcl` gives an eligible plan on both budgets.
- `tools/jit/jit-diff.tcl`: 0 differ. `./dev suite run -jit`: no file drops below its floor.
- `bench/nested.tcl` on arm64 and x86-64: the time with the change and without it.
