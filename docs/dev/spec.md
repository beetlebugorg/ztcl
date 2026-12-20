# A spec of the bytecode

This page is the design of the spec of the ztcl bytecode (ztcl#2557). The spec is one source for three uses:

- a validator that proves that a compiled `Code` is well formed, so the interpreter, the JIT, and the AOT code can rely on the facts that it proves;
- a list of the runtime checks that these facts make redundant;
- a reference step for each instruction, which the tools compare with the interpreter and the JIT on generated cases.

The spec is in `spec/vm.zs`, in a small language of our own. The tools are in `tools/spec/`, in Tcl. The design follows the ideas of Wasm SpecTec, from its documentation only: syntax, relations, rules with premises, and hints for the back ends. The language and the tools are our own.

## The files

| File | What it has |
|---|---|
| `spec/vm.zs` | The spec: the limits and tables of a `Code`, one `instr` for each instruction of `Op`, the functions of the rules, and the rules of a whole code. |
| `tools/spec/zs.tcl` | The reader and the checker of the language. |
| `tools/spec/gen.tcl` | The back ends that make code: the validator procs and the step procs. |
| `tools/spec/validate.tcl` | The validator: the generated procs, the algorithms `flow` and `cycles`, and the compare with the verifier of the JIT on dumps and on changed code. |
| `tools/spec/step.tcl` | The reference stepper, the test generator of each instruction, and the compare of the interpreter, the JIT, and the step rules. |

The `ztcl` program and the module `ztcl::disasm` have three parts for the tools:

- `ztcl::disasm raw proc|lambda|script ARG` gives each field of a `Code` as a dict.
- `ztcl::disasm verify RAW` makes a `Code` from a raw form and runs `jit/verify.zig` on it.
- `ztcl --spec-dump DIR` writes the raw form of each new `Code`, with the result of `jit/verify.zig` on it, to a file of DIR. A record that the process wrote before makes no new file. `vm.compile_hook` calls it. The hook is null in each other run.

## The language

A file is a list of declarations. A comment starts with `;;`. Each declaration can have hints: `hint(KEY "TEXT")`. The keys are `prose` (the text of the rule for a person), `source` (the function of ztcl that the rule follows), `new` (a rule that `jit/verify.zig` does not check), `algorithm` (a rule that a back end gives as an algorithm), and `case`.

| Declaration | Meaning |
|---|---|
| `const NAME = N` | A limit, such as `max_ins`. |
| `table NAME : TYPE` | A table of a `Code`, such as `lits` or `tables`. |
| `field NAME : TYPE` | A field of a `Code`, such as `named`. |
| `builtin $F(TYPE, ...) : TYPE` | A function that each back end gives. Its `prose` hint says what it gives. |
| `def $F(NAME, ...) : TYPE = EXPR` | A function of the spec. It can call itself. |
| `instr NAME` | The rules of one instruction: a `valid` section and a `step` section. |
| `rule NAME` | A rule of a whole code: premises (`-- EXPR`), or an algorithm hint. |

An expression has numbers, strings, names, calls `$F(...)`, `and`, `or`, `not`, the compares `== != < <= > >=`, `in` (a member of a list or a set `{...}`), `+ - * / %`, `++` (the join of two lists), the length `|E|`, the item `E[K]`, the field `E.NAME`, the list `[E, ...]`, the range `A .. B` (A to B - 1), and the quantifiers `all V in E : E` and `any V in E : E`. The body of a quantifier goes to the end of the expression, so a quantifier in the middle of a chain is in parentheses.

### The section `valid`

The section gives the validation rule of an instruction, in the manner of the validation of Wasm. The names `a`, `b`, `c`, `x` are the operands, `pc` is the place of the instruction, `d` is the stack depth before it, and `marks` is the list of the marks of `foreach` (below).

| Statement | Meaning |
|---|---|
| `-- E` | A premise: E must be true. |
| `when E { ... }` | The statements apply when E is true. |
| `stack N -> M` | The instruction reads N values and leaves M values. The depth after it is `d - N + M`. |
| `keeps` | The instruction leaves the values that it reads in their places. |
| `target E` | The second successor: a jump target. |
| `end` | No fall to `pc + 1`. |
| `mark reads A, L` | The top mark must be at place A with L lists. |
| `mark makes A, L` | A new mark at place A with L lists. |
| `mark check E` | E must be true; E reads `marks`. |
| `mark keep` | The marks stay as they are. |

With no `keeps`, `mark makes`, or `mark keep`, the marks above the values that the instruction reads go away.

### The section `step`

The section gives the effect of one step on the stack, the slots, the next place, the result, and the compute units. The reference stepper runs it.

| Statement | Meaning |
|---|---|
| `pop [V, ...]` | Takes the top values. The last name is the top. |
| `peek [V, ...]` | As `pop`, and the values stay. |
| `popn N, V` | Takes the top N values as the list V. |
| `push E, ...` | Puts the values on the stack, the last on top. |
| `replace_top E` | Writes the top of the stack. |
| `let V = E` | Gives a name to a value. |
| `write S, E` | Writes slot S. `write_elem S, K, E` writes an element of the array of slot S. |
| `assign T, L` | Writes the items of list L to the slots of table T, and the empty string after the end of L. `assign_from` and `assign_pass` are the forms of `foreach`. |
| `goto E` | The next place. With no `goto`, the next place is `pc + 1`. |
| `if E { ... } else { ... }` | A branch. |
| `units E` | The instruction uses E compute units. |
| `return E` | The code ends with the result E. |
| `general "TEXT"` | The instruction runs a general path of the interpreter, such as a command. The stepper stops there. |

A builtin of a step, such as `$binop`, can end the step with an error. A builtin that works on a value also uses the units of the size of the value: an operation on a big integer uses units for its limbs (`bigint.charge`). The stepper gets these units from the same operation of the host under `info cmdcount`, above the units of the same operation on 1. This is the one oracle point of the step rules: the spec does not state the units of a value of each size, and the host gives them. A bug in `bigint.charge` thus gives the same units in all three runs, and the translation check does not find it.

## The checker

`zig-out/bin/ztcl --allow file,channels --tclsh tools/spec/zs.tcl check spec/vm.zs src/vm.zig` checks the spec:

- each name of an expression is a local name, an operand, a limit, a table, or a result of `flow`;
- each function exists and gets the count of arguments of its declaration;
- each field is a field of a record, and each opcode in a compare with `.op` is an instruction;
- each instruction has a `prose` hint, a `valid` section with a `stack` form, and a `step` section with `units` or `general` on each path;
- the instructions of the spec are the members of `Op` in `src/vm.zig`, no more and no less.

## The validator

`validate.tcl` makes the validator from the spec: one proc for each `valid` section, one proc for each code rule with premises, and one proc for each quantifier. The proc of an instruction gives `fail` and the text of the premise that failed, or the effect of the instruction. Two algorithms of the code rules are in `validate.tcl`:

- `flow` (rule `code/flow`): a work list starts at 0 with depth 0 and no marks. For each instruction that a path reaches, the rule of the instruction holds, the depth is at least its need, the depth after it is below the stack size, and each successor is an instruction. Two paths to one instruction give the same depth and the same marks.
- `cycles` (rule `code/units`): each cycle of reached instructions goes through an instruction whose step uses a compute unit on a path. The back end reads this set from the step sections: `step`, `guard`, `guard_n`, `invoke`, `eval_cmd`, `foreach_next`, and `foreach_next_lists`.

`gen OUT` writes the generated validator to a file.

### What the validator proves

For a `Code` that passes:

1. Each opcode is a member of `Op`, also where no path goes.
2. Each reached instruction has its operands in range: each slot is below the count of names, each literal, site, word, node, and table index is below the count of its table, each jump target is an instruction, and each operator, function, and read form is a member of its enum.
3. The stack depth before each reached instruction is one number for all paths, at least the need of the instruction, and below the stack size. So no instruction reads below the bottom of the stack or writes above its top, and machine code needs no stack pointer.
4. No path falls off the end: the last instruction of each path is `ret` or a jump.
5. The list and the index of each `foreach` loop are the values that `foreach_init` made, at the places that `foreach_next` reads.
6. The targets of `break` and `continue` are reached at the depth of their loop.
7. Each loop uses a compute unit on each pass, so the compute limit stops it.
8. Named code (a script outside a proc) has no instruction that reads a frame slot.

The interpreter does not run the verifier: it trusts the compiler. The JIT runs `jit/verify.zig` before it compiles a `Code`, and the facts above are the facts that its code relies on.

### Results

`--spec-dump` on the 120 scripts of `tests/jit/` and on all 176 files of the Tcl 9.1 suite (`./dev suite run -plain -all`) gave 20,030 distinct codes, 5,940 of them named, with 55 of the 56 instructions (no `probe`). The validator of the spec and `jit/verify.zig` gave the same result and the same depth at each instruction for each code. The run of the validator takes 76 seconds.

`validate.tcl mutate` changes one field of a code to a value at the edge of its range: an opcode, `x`, `a`, `b`, `c`, a table entry, the stack size, or the flag of named code. Half the changes go to an instruction with an operand form. In three runs of 20,000 changes (seeds 7, 11, and 13), the two validators differed on 40, 19, and 41 codes. In each difference, `jit/verify.zig` accepted the code and a rule of the table below rejected it. No change made a code that `jit/verify.zig` rejected and the spec accepted. The rule of `access` with `x` 8 needs a change of the next instruction, which the random changes did not make: a code made by hand shows it.

### Gaps of `jit/verify.zig`

The spec found five rules that `jit/verify.zig` did not check (`hint(new ...)`). The compiler makes no code that breaks them, so no run of ztcl reaches them. Each one was a place where a compiler bug, or bytecode from another source, gives an access out of range in a build with no safety checks:

| Rule | What the interpreter does with bad bytecode |
|---|---|
| `access` with `x` 8 (`lrange_assign`) must have a `lassign_drop` after it. | `opLrangeAssign` reads `code.tables[next.a]` of the next instruction and steps over it. Only a debug assert checks the opcode. |
| `str_eq_jump` must have `x` 0, 1, or 2. | `x` 2 reads table `c`. The verifier does not check `x`. |
| `str_eq_jump` with `x` 2 must have a valid table `c`: an odd length, a power of 2 of pairs, an empty pair, and each skip on a test of the chain. | `strSwitch` reads `code.tables[i.c]` and adds the skip that it gives to `ip`. A table with no empty pair makes `switchFind` loop with no end. |
| `var_exists` must not be in named code. | `opVarExists` reads `f.vars.items[i.a]` also in named code, where `a` is no frame slot. `namedOk` excludes the other instructions that read a frame slot. |
| `mathfunc` must have a count of arguments that the function accepts. | `expr.applyFunc` converts the arguments into a buffer of 3 values: `abs` with 5 arguments writes past it. |

ztcl#2561 adds the five checks to `jit/verify.zig`, and the test "the verifier fails the five forms of #2561" of `src/jit/tests.zig` gives a code made by hand for each rule. With the checks, the two validators give the same result on each of the 20,030 codes and on each of the 60,000 changed codes of the three runs above (seeds 7, 11, and 13).

## The runtime checks that the validator makes redundant

The interpreter has no check of the stack bounds and no check of an operand index in a build with no safety checks (ReleaseFast): it trusts the compiler. In a Debug or ReleaseSafe build, Zig checks each slice index and each enum conversion. The facts of the validator make these checks redundant:

| Check | Where | Count |
|---|---|---|
| Index of `code.names` | `vm.zig`, the ops and the slow paths | 23 sites |
| Index of `f.vars.items` (a frame slot) | `vm.zig` | 14 |
| Index of `code.sites` | `vm.zig` | 9 |
| Index of `code.lits`, `code.tables`, `code.hints` | `vm.zig` | 6 each |
| Index of `code.words`, `code.nodes` | `vm.zig` | 1 each |
| `@fromBackingInt` of an operator, a function, or a read form | `vm.zig` | 10 |
| The kinds of the loop state (`badLoopState`) | `vm.zig`: `opForeachNext` (the helper of the JIT), `foreachNextLists` | 4 sites, 2 to 6 compares for each pass |
| The tags of the list and the index of `foreach_next` | `jit/tier1_x64.zig`, `jit/tier1_a64.zig`, `jit/tier2_x64.zig`, `jit/tier2_a64.zig` | 2 compares and 2 branches for each pass |

The JIT already relies on the static depths of the verifier: its code has no stack pointer and no bound check of the stack. So the main checks in machine code that the validator makes redundant are the two tag checks of each pass of `foreach_next`. A ReleaseFast build has none of the checks of the first rows.

A measurement of the two tag checks of `foreach_next`: two ReleaseFast builds of this branch, one with the checks and one without them in `tier1_x64.zig` and `tier2_x64.zig` (a scratch change, not in git). The script sums a list of 1,000,000 integers with `foreach x` (`sum1`) and `foreach {x y}` (`sum2`), the best of 7 runs. The host had a load of 15 to 22 during the runs, so the times of one build vary by a factor of 2 from run to run:

| Mode | Script | Best of 20 runs, with the checks | Best of 20 runs, without them | Median, with | Median, without |
|---|---|---|---|---|---|
| tier 2 | `sum1` | 6.82 ms | 4.49 ms | 10.22 ms | 7.64 ms |
| tier 2 | `sum2` | 4.58 ms | 3.65 ms | 7.48 ms | 6.47 ms |
| tier 1 | `sum1` | 9.31 ms | 8.62 ms | 18.95 ms | 17.99 ms |
| tier 1 | `sum2` | 6.67 ms | 6.70 ms | 13.16 ms | 12.03 ms |

An earlier set of 12 runs gave the opposite order for tier 2 (4.95 ms with the checks, 7.08 ms without them), so these numbers do not show a gain with certainty. The estimate from the code: a pass of `sum1` in tier 2 is about 5 ns, about 20 cycles, and the two checks are two compares of memory with a constant, each fused with its branch, so the gain is at most about 1 cycle of 20 for each pass, 5%. A measurement on a quiet host is the next step before a change.

No check is removed in this part.

## The translation check

`step.tcl` compares three ways to run each case: the interpreter (`--no-jit`), the JIT (`--jit-threshold 0` with tier 1 only, and with tier 2 after 2 passes), and the step rules of the spec on the code of the proc. A case gives its result code, its result or error text, and its compute units. A difference shows under the instruction of the template of the case.

The test generator has a template for each instruction: a proc body that compiles to it, with a domain of edge values for each parameter. The domains have the limits of 64-bit integers, big integers, numbers in each form of Tcl (hexadecimal, octal, binary, with spaces, with `_`), empty and bad lists, strings with characters outside the BMP and NUL, indexes with `end` forms, and bad dicts. Each value goes in up to three internal forms: the text, the number of `expr`, and the list of `lrange`, so each path of a shimmer runs.

With 94 templates, the generator made 9,072 cases, and the step rules ran 7,886 of them (the others reach a `general` instruction). The interpreter, tier 1, tier 2, and the step rules gave the same result, error text, and compute units on each case. 55 of the 56 instructions have a case: `probe` runs only with the debugger.

## The plan

1. Done: the five checks of the gaps are in `jit/verify.zig` (ztcl#2561).
2. Make a Zig validator from the spec (a back end of `gen.tcl`), and run it in Debug builds on each new `Code`, in the place of the test hook of `compileProc`.
3. Remove the tag checks of `foreach_next` in tier 1 and tier 2, with the measurement above as the issue table.
4. The step rules of the `general` instructions: `invoke`, `eval_cmd`, `word`, `node`, and the inline forms of `dict`, `lset`, `lreplace`, and `global`.
5. The memory count of each step, next to the compute units.
6. `expr`, then the core commands, as in the plan of ztcl#2557.

## Open points

- The test templates are in `step.tcl`. A `hint(case ...)` in the spec can hold them.
- The type of a name is checked only by its use. The language has the types of the tables and the functions, and the checker does not read them yet.
- The validator of the spec is in Tcl: about 7,500 codes take 8 seconds. A Zig back end is the next step for a check at each compile.
