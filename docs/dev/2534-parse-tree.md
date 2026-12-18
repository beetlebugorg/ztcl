# The parse tree of a compiled proc (#2534)

The floor of the 61 procs of `ztcl code` is 99,484 bytes (the comment
on #2534 has the math). After the 8-byte `Cache` and the 16-byte
`Range`, the live bytes are 1,236,784 plus 43,704 of body text. The
parse tree of the bodies is the largest part of the gap:

| Part | Live bytes | Count | Each |
|---|---|---|---|
| `Word` | about 261,000 | about 4,000 | 64 |
| `Cmd` | about 213,000 | about 1,400 | 152 |
| `Cache` | about 33,000 | about 4,000 | 8 |

## Why the code keeps the tree

The bytecode points into the tree in five places:

1. `invoke` and the other ops of a site read `code.sites[i]`, a `*Cmd`.
   The `Cmd` holds the cache of the lookup of the command: `resolved`,
   `epoch`, `ns`, `fast`, `hint`, `by`, `dyn`, `dyn_name`, `dyn_epoch`,
   `dyn_ns`, `sub_fn`, `sub`. This is the hot path.
2. `eval_cmd`, the general path of an inline form (a cold block), runs
   the whole `Cmd` from its words.
3. `word` evaluates a `Word` that the compiler did not lower.
4. A `Range` names its `Cmd` for the error trace: its text and line.
5. `info frame`, the probes, and the disassembler walk the `Script`.

Only path 1 runs often. Paths 2 to 5 are rare.

## The plan

Each step lands on its own, with its numbers against the floor.

1. **A `Site` record.** Move the fields of the lookup cache out of
   `Cmd` into a `Site` of about 64 bytes. `code.sites` holds `Site`
   records, made only for the commands that the code invokes. A `Cmd`
   drops to its words, line, text, and flags: about 56 bytes. The
   interpreter of a script that is not compiled keeps a `Site` beside
   each `Cmd`. Saves about 90 bytes for each command.
2. **A smaller `Word`.** `single: Part` is 48 bytes, so each `Word` is
   64. A `Part` of a variable moves behind a pointer, and a `Word`
   becomes 32 bytes. Saves about 32 bytes for each word, less the
   records of the variable words.
3. **No tree after the compile.** The code keeps the body text and the
   text range of each command (in `Range`). Paths 2 to 5 parse the
   command again from its text when they need it, and keep the result
   in a small cache of the interpreter, which a collection empties.
   After a compile, the proc drops its `Script`. `info body` keeps the
   text, so no script changes its output. Saves the rest of the tree.

## The rules that each step keeps

- The JIT and the interpreter take the same cold paths, so a parse on
  a cold path has the same memory count in both (rule 10). jit-diff,
  plain and with `--gc-stress 1`, and `./dev suite run -jit` check it.
- A parse again gives the same words, lines, and text as the first
  parse: the error trace and `info frame` do not change. The suite
  checks the error trace; a new test compares `info frame` with and
  without the tree.
- The AOT code does not change for a script (aot-check, two runs).

## The target

The three steps remove about 500 KB of the 1,280 KB, to about 780 KB:
7.8 times the floor, from 12.9 times. The next rows then are the
instructions (16 bytes each, floor 3) and the charge above the live
bytes (the free room of the pages).
