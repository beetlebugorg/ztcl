# Proving that a fast form cannot differ from its plain form

Issue #1233. In #1230, a compiled `lassign` and a compiled `foreach` wrote to the wrong variables when their list word held a nested `lmap`. The result was wrong, and nothing raised an error. Tests find faults like this one. This page compares methods that rule out a whole class of them, and gives an order of work.

## Contents

- [The paths of ztcl](#the-paths-of-ztcl)
- [The class of #1230](#the-class-of-1230)
- [The methods](#the-methods)
- [The order of work](#the-order-of-work)
- [The rule for a new fast path](#the-rule-for-a-new-fast-path)

## The paths of ztcl

One script can run through five paths. Each must give the same output, errors, compute units, and memory count (rules 6 and 10):

1. **The plain path.** `Interp` runs the parsed words of each command and calls the command's Zig function. It has caches: the parse cache by text, the cache slot of each word for its compiled script, and the cached command of each call site, which is valid for one epoch.
2. **The bytecode** (`src/vm.zig`). It compiles the bodies of procs and loops. About 20 core commands have an inline form (`compileInline`: `set`, `incr`, `lappend`, `lindex`, `lassign`, `lset`, `foreach`, `lmap`, `switch`, `dict`, `info exists`, and others). Each inline form has a guard and a cold block that calls the plain command when a guard fails. With a variable trace or a strict execution hook, the inline forms are off.
3. **The JIT** (`src/jit/`), tiers 1 and 2. It compiles the bytecode. Before a `Code` compiles, `src/jit/verify.zig` proves the facts that machine code relies on: the indexes, the stack depth, and the loop marks. `tools/jit/jit-diff.tcl` compares it with the interpreter on the test scripts.
4. **AOT** (`src/jit/aot.zig`): the code of tier 1, built ahead of time.
5. **Point procs**: a fast path and a slow path, which must be equal bit for bit (rule 6).

## The class of #1230

The fault was not a cache. It was a stale index: the compiler took the index of "the last table" after it had compiled a nested command that added a table of its own. The general class is **state of the compiler that a nested compile changes, read by the outer compile after it**. An index into a side table is one case. A stack depth, a loop label, or a cold block are others.

The plain path had the right answer all along. Two things kept the fault hidden. The inline form ran only in compiled code (a proc, or the body of a loop), and no check compared it with the plain form.

## The methods

For each method: what it proves, what it does not, its cost, and the first step. None needs a new dependency. The costs are estimates; none is measured yet.

### 1. A shadow run against the plain path

**What.** The plain path (1) is the oracle. A debug mode runs each test twice:

- once as now;
- once with every inline form off, the same switch that a variable trace turns on.

It compares the output, the errors, the compute units, and the memory count. A finer mode runs the cold block of each inline command next to its inline form, on a copy of the state, and compares at each command. This is the per-command shadow of the issue.

**Proves.** Each inline form gives what its plain command gives, on each input that the tests and the generators reach. It would have found #1230 on the first test with a nested `lmap`.

**Does not prove.** That the plain path is right; the Tcl suite and tclsh check that. Nor does it cover inputs that no test reaches. Compute units and memory differ between the two paths by design, so the whole-script mode compares only output and errors.

**Cost.** The whole-script mode doubles the time of the unit tests and the suite in one CI job. The per-command mode is about 3 to 5 times slower, so it runs in a nightly job.

**First step.** A flag `--no-inline` of the `ztcl` program that sets the switch at the start, and a mode of `tools/suite.sh` that runs the suite and the tests of `tests/jit/` with it and diffs. This is a few hours of work.

### 2. An invariant for each cache and each piece of compiler state

**What.** List each cache and each fold, and for each one write what it depends on and what makes it stale. A debug build checks each invariant at each use: it computes the value again and compares. The list today:

- the parse cache by text, and the cached lists of `cachedList`;
- the cache slot of each word, holding its compiled script;
- the cached command of a call site, valid for the epoch (`epoch`, `safe_epoch`);
- the internal forms of a value (list, dict, int, double, and script);
- the `lambda_cache`;
- the compiled `Code` of a proc and its JIT code;
- the tables, literals, names, words, and nodes of a `Code`.

For the compiler, the rule is the one of #1239: an index into a side table is taken at its append (`addTable`, `lit`) and never as "the last one".

**Proves.** A cache gives what a fresh computation gives, on each use in the tests.

**Does not prove.** That the list is complete. A cache that the list misses has no check.

**First step.** The table of caches is in [design.md](design.md#the-table-of-caches). `zig build -Dcheck-caches=true` checks the command caches of a call site, the direct forms, and the guard of the inline forms at each hit. `tools/check-caches.sh` builds it and runs `tools/suite/diff-tclsh.tcl` with it (#1232).

**Cost.** A debug build that computes each cached value again is about 2 to 10 times slower. It runs in a nightly job, not in each test run.

**First step.** The list above becomes a table in `docs/dev/design.md`, with the key and the stale condition of each row. Then the check of the call-site cache: look up the command again and compare. It is the one that the most fast paths rely on.

### 3. Translation validation for the JIT

**What.** For each compiled `Code`, a checker shows that the machine code and the bytecode compute the same state change, or it rejects the code and the bytecode runs. `verify.zig` already proves the shape facts. This extends it to values: a symbolic run of the bytecode and of a model of the machine code, compared at each exit.

**Proves.** That the JIT's translation is right for each `Code` that passes, on all inputs. This is the only method here that covers every input.

**Does not prove.** That the bytecode is right (#1230 was in the bytecode), or that the model of the machine code matches the processor.

**Cost.** Large: a model of each instruction of tiers 1 and 2 on x64 and arm64, and a solver. It links to the owner's verifier work (own solver and DSL).

**First step.** After methods 1 and 2: the model of tier 1 for the instructions of `tests/jit/sum.tcl` on arm64, as a spike.

### 4. Bounded model checks of the list and dict primitives

**What.** A model of each primitive in a few lines of Zig: `lassign`, `lindex`, `lrange`, `lset`, `lappend`, `linsert`, `lreplace`, and `dict set`, `get`, and `unset`. A test runs each primitive on every input up to a small size and compares with the model. The inputs are lists of up to 4 items, with each index form (`end`, `end-1`, out of range), each shared and unshared state, and each internal form (string, list, dict). It also runs each primitive through the plain path, the inline form, and the JIT.

**Proves.** That the primitives are right on all small inputs, including the paths that copy a shared value. Most faults of lists show up at size 0 to 3.

**Does not prove.** Anything about nesting or compile order; #1230 would pass this check.

**Cost.** Small: some thousands of cases for each primitive, a few seconds in `zig build test`.

**First step.** `lassign` and `lset`, with the shared and unshared paths.

### 5. Property tests from the manual pages

**What.** Laws that the manual pages state, tested on generated input. For example:

- `lassign $l a b` sets `a` to `[lindex $l 0]` and `b` to `[lindex $l 1]`, and gives `[lrange $l 2 end]`;
- `lmap` with a body of `set v` gives the list back;
- `foreach` and `lmap` with the same body visit the same items.

Each law runs in a proc, at the top level, and nested in the list word of another command. `tools/nested-diff.py` of #1239 is the first such generator, compared with tclsh.

**Proves.** The laws, on the inputs that the generator makes, through each path.

**Does not prove.** Anything the laws do not state.

**Cost.** Small. It runs in CI with a fixed seed, and with more seeds in a nightly job.

**First step.** W's differential tool (#1232) adds the shapes of #1230 and the laws above. Done: `LAWS` of `tools/suite/diff-tclsh.tcl` has 15 laws of `lassign`, `lmap`, `foreach`, `lreverse`, `lsort`, `lset`, `linsert`, `lappend`, `concat`, `lrange`, `dict`, and `string`, each with the nested commands of the tool in its list word, in each context of the tool. A law that gives 0 in tclsh is a fault of the law, and the tool reports it. With a `ztcl` program that has `--no-inline` (#1249), the tool also runs the plain path of method 1 as a mode, so a difference in the inline modes only points at an inline form. The gate check `diff-tclsh` runs both.

### 6. The command counter of #1234 as a design input

`interp limit CHILD commands` needs a count of commands that is the same in the plain path, the bytecode, and the JIT: an inline form must count as one command, as Tcl does. That counter is also a cheap shadow check for method 1: the plain path and an inline path must give the same count for each script. A difference shows an inline form that skipped or repeated a command. So #1234 should add the counter in one place that each path calls, with a test that the three paths agree, and method 1 compares it too.

## The order of work

1. **Method 1, the whole-script shadow** (`--no-inline` and a suite mode). It is the cheapest, and it would have found #1230. It goes in CI.
2. **The rule for a new fast path** (below), at once, in `docs/dev/design.md` and the review checklist.
3. **Method 5** through W's tool (#1232), with the generator of #1239.
4. **Method 4** for the list and dict primitives.
5. **Method 2**: the table of caches, then the check of the call-site cache.
6. **Method 1, the per-command shadow**, nightly.
7. **Method 3**, as a spike, once the others run.

## The rule for a new fast path

A fast path or an inline form goes in only with:

- **its plain form kept**: the plain command stays, and a switch turns the fast form off (`--no-inline` for the bytecode, `--no-jit` for the JIT);
- **a shadow check**: the shadow mode of method 1 covers it, and its tests run in both modes;
- **a differential test**: a generator or a script of `tests/jit/` with the fast form nested in the arguments of other commands, in a proc and at the top level, compared with tclsh;
- **its state written down**: each cache and each index that it keeps, with its key and its stale condition, in the table of method 2.
