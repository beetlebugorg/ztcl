# Tier 2 for whole proc bodies

This note is the design of step 1 of the call work of #2469 and #2470.
Tier 2 compiles a whole proc body, keeps its locals in registers, and
calls another such body with machine code only. Nothing in this note
is code yet.

## The problem

Measured on 2026-12-15 at `0483511b`, `ReleaseFast`, x86-64, with the
JIT on. `fib 27` makes 635 621 calls.

| Part of one call of `fib` | Instructions |
|---|---|
| `jit.call.direct`: the checks before any change (site, proc, step, nest, native stack, value stack, free frame) | about 115 |
| The frame: `takeFrame`, `linkLevel`, `setNs`, `bindFast` | about 60 |
| The context and the prologue and epilogue of the callee | about 40 |
| The end: the result, `stackRelease`, the tail check, `popFrame` | about 50 |
| Spills of the Zig code | about 40 |
| The body in tier 1 (8 instructions of checks for each command) | about 90 |
| **Total** | **422** |

A faster Zig helper (step 2a) gave 412. The cost is the work of the
call, not the code of the compiler. A machine-code call from tier 1
(step 2b) removes about 100. The rest needs a body that knows its
callee, keeps its values in registers, and checks its limits once for
each part.

In `awfy_towers`, one move makes about 4 proc calls and costs about
2980 instructions. About 1600 of them are the 4 calls.

## What compiles

Tier 2 compiles a proc body when all of these are true:

- The proc has a compiled body, a fixed count of parameters, and no
  `args`. These are the conditions of `call.direct` now.
- The body reached the threshold of calls (1000, as the loops of tier 2).
- Each instruction of the body is in the set of tier 2, or is a helper
  call that tier 2 already makes for a loop (with the write-back of the
  registers before the call).
- The body has no instruction that reads or changes the frames of the
  callers in a way tier 2 cannot see: `uplevel`, `upvar` to a level
  other than 1 by name, `info level`, `info frame`, `eval` and `subst`
  of a non-literal word, and `namespace eval`. Such an instruction is a
  deopt point (see below), not a reject, when it is not on the hot path.
- The plan of the body gives each slot one kind at each instruction, by
  the method of the loop plan (`tier2.zig`). A parameter gets the kind
  of the arguments of the calls that reached the threshold.

The loops of the body compile as today, inside the code of the body.

A call site in a body of tier 2 is a **known call** when the site
resolves to a proc whose body also has tier 2 code. The call of a
known call is machine code only (see "The call"). Each other site
calls `call_direct` or the helper of `invoke`, as in tier 1.

## The call

The frame stays a real `Frame`, so `info level`, `uplevel`, errors,
and `errorInfo` see what the interpreter shows. The machine code does
only the work of the reuse path of `bindFast`, which a hot call takes:

1. Check the site: the epoch and the namespace of the command, as the
   inline check of `invoke` does now. Check that the command is the
   proc of the plan: one compare with a word of the code.
2. Charge the step of `invoke`, inside the step count of its part.
3. Check the limits: the level against `max_depth`, `nest` against
   `max_nest`, `rsp` against the native limit, and the value stack of
   the callee inside the current chunk.
4. Take the first free frame. Check that `own_code` is the body of the
   callee and `indexed` is 0. Then the interpreter also takes this
   frame and its own cells, and it allocates nothing.
5. Write the fields of the frame and of its level, in the order of
   `takeFrame` and `linkLevel`. Write each argument to its cell. The
   namespace does not change: the plan accepts a known call only when
   the callee has the namespace of the caller.
6. Write a small context on the native stack, and `call` the body
   entry of the callee. The body entry has no prologue: the registers
   of `it` and of the helpers stay, and the call sets the registers of
   the code, the frame, and the stack.
7. On the status "done", take the result, give the frame back as
   `popFrame` does, and continue. Each other status goes to the end
   path of `call.direct` (`vm.runRest` and `leaveProcDirect`), which
   does what the interpreter does.

When a check of steps 1 to 4 fails, the code calls `call_direct`. That
helper does the whole call in the order of the general path, so a
limit fails at the same place, with the same error.

Before step 6, the caller writes each slot register that the callee
can see to its cell. The callee cannot see a slot of its caller unless
it has `upvar` or `uplevel`, which are deopt points in the callee. So
a known call writes back only the slots of the caller that a link can
reach.

## Locals in registers

Each slot of the kind `int` or `double` is in a register, as in a loop
of tier 2. Each other slot stays in its cell. A parameter is in a
register from the entry: the entry checks the tag of the argument and
loads it. The cells keep the values that the interpreter gives them:

- The entry writes each argument to its cell, as `bindFast` does.
- Each exit, each helper call that can run a script, and the return
  write each changed slot register to its cell.

So after a call, the cells of the free frame hold the same values as
after a call in the interpreter. The next call that reuses the frame
sees the same state.

The registers hold only integers and doubles, as now. The collector
sees each pointer in a cell or in the value stack at each call.

## Deopt points

A deopt point exits to the tier 1 code of the same instruction, in the
same frame. The exit writes the registers to the cells and the value
stack, gives back the steps of the part that did not run, and jumps to
tier 1, as an exit of a loop does now. The frame is real, so no frame
needs to be made.

| Deopt point | When |
|---|---|
| The entry | A tag of an argument differs from the kind of the plan. Variable traces or command hooks are on. |
| A known call | A check of steps 1 to 4 fails: the slow call runs, the body stays in tier 2. |
| The return of a known call | The status is not "done", or the frame has a tail call. |
| An operation | An integer overflows. A double result is a NaN. A shift or a division needs the general rule. |
| A helper call that can run a script | After the call, the epoch, a cell, or a tag of a slot in a register changed. |
| A frame instruction | `uplevel`, `upvar` by level, `info level`, `info frame`, and the other instructions of "What compiles". |

A body that exits 8 times in a row drops its code, as a loop of tier 2
does now (`max_exits`, then `retryLater`).

## Compute units and memory (rule 10)

**Compute units.** Each `step`, `guard`, and `invoke` charges one unit,
as in the interpreter. Tier 2 charges the units of a part one time at
its start and gives back the units that did not run at an exit, as for
a loop now. A part ends at each known call and at each helper call. So
the count after each command equals the count of the interpreter. When
fewer units are left than the part needs, the code exits at the start
of the part. Tier 1 then charges one unit at each command, and the
limit error comes at the same command.

**Memory.** A known call allocates nothing: it takes the first free
frame only when that frame has the own cells of the callee. The
interpreter takes the same frame and allocates nothing. Each other
case goes to `call_direct`, which allocates as the interpreter does.
The value stack of the callee must fit in the current chunk, or the
call goes to `call_direct`, which grows the stack as the interpreter
does. The memory check (`trip` against `mem_limit`) runs at the entry of
the body and after each helper call, as for a loop. No other code of a
part allocates.

**The other limits.** The level, `nest`, and the value stack fail on
the slow path with the error of the interpreter. The native stack of a
known call is the frame of the body of tier 2, which is smaller than
the frame of `call.direct` and of tier 1. A deep recursion can reach
`max_native` at another depth than in the interpreter. The table "How
the semantics of Tcl stay exact" of [jit.md](jit.md) already accepts
this for the native stack limit, and the level limit (`max_depth`)
comes first in each test of `tests/jit/stack/`.

## Estimates

**fib.** One call: the site check 3, the proc check 3, the limits 10,
the frame 16, the argument 3, the context 8, `call` and `ret` 2, the
end 12. The body: the compare 2, two subtractions with an overflow
check 6, the add with a check 3, and the step charge of 3 parts, 9.
That is about 80 instructions for each call, from 422. `fib 27` goes
from 268.7 M to about 55 M instructions.

**towers.** The 4 calls of one move go from about 1600 to about 400
instructions. The bodies keep their helper calls (`lindex`, `lappend`,
`lrange`, the array element, `global`). One move goes from about 2980
to about 1800 instructions, about -40 %. If the time follows the
instructions, the ratio to tclsh goes from 1.16 to about 0.7.

**permute.** It is the same kind of program as towers: a recursive
proc with list helpers. The gain is about the same.

## Steps

Each step lands with a before/after table on #2470, `jit-diff`, and
`./dev suite run -jit`.

1. x86-64. Bodies with no helper call on the hot path: `fib`, `tak`,
   `ack`. The known call, the entry, the exits, and the return.
   Tests: `tests/jit/proc_t2_*.tcl` for each deopt point, a step limit
   and a memory limit that trip inside a hot proc body, a recursion to
   `max_depth`, and an error deep in a recursion with its `errorInfo`.
2. x86-64. Bodies with helper calls: `towers`, `permute`, `queens`.
3. arm64: the same code in `tier2_a64.zig`.

## Open items

- The small context of step 6 of the call: which fields of `EnterCtx`
  the body code of tier 2 reads. Fewer fields make the call cheaper.
- The kind of a parameter that gets two kinds at the threshold: the
  plan gives it `any`, and it stays in its cell.
- The precise collector of #2482 (Heapsmith): `call.direct` makes no
  direct call in a build with `gc.precise`. Tier 2 bodies follow the
  same gate until #2482 step 2.
