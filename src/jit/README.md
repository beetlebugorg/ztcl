# `src/jit`: the JIT

This folder turns the bytecode of Tcl into machine code for x86-64 and arm64. The speed changes, and the behavior must stay the same: the interpreter and the machine code give the same output, errors, compute units, and memory count.

There are two tiers. Tier 1 replaces each bytecode instruction with a fixed piece of machine code. Tier 2 compiles one hot loop again, with its integers and doubles in registers. The interpreter runs everything that neither tier can compile.

The state of the JIT, its options, and the entry into machine code are in `../jit.zig`. The bytecode is in `../vm.zig`.

## How it works

The path of this proc:

```tcl
proc sum {n} {
    set s 0
    for {set i 0} {$i < $n} {incr i} {incr s $i}
    return $s
}
```

1. A call reaches `run` in `../vm.zig`, which asks `prepare` in `../jit.zig` for machine code. A body with a loop compiles at its first call, and another body at its second call by default.
2. `compile` in `tier1.zig` starts. `verify.zig` checks the bytecode and computes the stack depth at each instruction. When a check fails, the proc stays in the interpreter.
3. The templates of `tier1_x64.zig` or `tier1_a64.zig` write the code with the assembler `x64.zig` or `a64.zig`. The case of two integers is inline. Each other case calls a helper of `helpers.zig`, which calls the same function of `../vm.zig` that the interpreter uses.
4. `mem.zig` copies the code to executable pages, and `enter` in `../jit.zig` jumps to it.
5. After many passes of the loop, the code calls `tierUp` in `../jit.zig`. `tier2.zig` plans the loop: which slots are integers and which are doubles. `tier2_x64.zig` or `tier2_a64.zig` writes the code.
6. When a guess of tier 2 fails, for example because `s` is now a big integer, the code writes the registers back, and tier 1 goes on at that instruction.

## Where to look

| To change | Open |
|---|---|
| When a proc or a loop compiles | `prepare` and `Options` in `../jit.zig` |
| The machine code of one instruction | `tier1_x64.zig` and `tier1_a64.zig` |
| Which instructions have a slow path helper | `helpers.zig` |
| Which loops tier 2 accepts | `tier2.zig`, then `tier2_lower.zig` |
| The machine code of a loop | `tier2_x64.zig` and `tier2_a64.zig` |
| A direct call from proc to proc | `call.zig` |
| A new form of a machine instruction | `x64.zig` or `a64.zig`, and `tools/jit/jit-asm-golden.tcl` |
| How executable memory works | `mem.zig` |
| The code of `ztcl build --aot` | `aot.zig` and `aotregion.zig` |
| The listing of `ztcl::disasm machine` | `listing.zig`, `x64_dis.zig`, `a64_dis.zig` |

## What to watch out for

- A new or changed instruction of `../vm.zig` needs the same change in `verify.zig`, `helpers.zig`, and both sets of templates.
- The compute limit and the memory limit are checked at the same instructions as in the interpreter. A check in another place is a bug, even when the output is the same.
- No page is writable and executable at the same time. The machine code has no absolute address and no constant of the script in it. Both are rules of security.
- `layout.zig` finds the layout of `Value` and of a variable cell at the start of the process, because Zig does not fix it. Do not write an offset by hand.
- A helper can run a script, and that script can change any variable. Tier 1 reads the variable list again at each access. Tier 2 writes its registers back before the call and checks its guesses again after it.
- `x64_golden.zig` and `a64_golden.zig` come from a tool. Do not edit them.
- x86-64 macOS, arm64 Windows, iOS, and WebAssembly have no JIT.
- `../wasmrt/` has a JIT of its own for WebAssembly modules. It uses `mem.zig` and the assemblers of this folder.

## How to test it

```sh
zig build test                     # with jit/tests.zig
zig build test -Djit=false         # the same tests with no JIT code
zig build jit-fuzz                 # random programs, in the JIT and in the interpreter
./dev suite run -jit               # the Tcl suite with each proc compiled at once
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/jit/jit-diff.tcl
```

`jit-diff.tcl` compares the JIT with the interpreter on the scripts of `tests/jit/`. Run it and `./dev suite run -jit` after each change here. Both use the program of `zig build -Dcext=true`. `ztcl --jit-stats script.tcl` prints what compiled, and `ztcl --no-jit script.tcl` shows if the JIT causes a problem.

## More

- [jit.md](../../docs/jit.md): the user page, with the flags and the targets.
- [dev/jit.md](../../docs/dev/jit.md): the design, the registers, the security rules, and the measures.
- [jit-review.md](../../docs/dev/jit-review.md): the checklist for a review.
- [tools/jit](../../tools/jit/README.md): the tools.
