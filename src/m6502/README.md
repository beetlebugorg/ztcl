# Tcl on the C64, the C128, and the NES

This folder compiles a small, strict part of Tcl to machine code for the 6502, the processor of the Commodore 64 and 128 and of the Nintendo Entertainment System. The result is a `.prg` file or a `.nes` cartridge file for the real machine or an emulator.

Scripts use `ztcl::c64` and `ztcl::nes`, and the shell has `ztcl c64` and `ztcl nes`. The language is the same strict Tcl as for Arduino boards ([src/avr](../avr/README.md)).

## How it works

Follow `ztcl c64 build tune.tcl`:

1. `compile` in [gen.zig](gen.zig) gives the script to `front.check` in [src/subset/front.zig](../subset/front.zig). It finds the types and rejects what the machine cannot do. The table `profile` in `gen.zig` lists the commands of the machine.
2. `build` generates the code twice. The first run finds out which jumps are near, and the second uses the short form for them.
3. The instructions go through the assembler in [enc.zig](enc.zig). Helpers such as multiply, print, and the sound commands come from [rt.zig](rt.zig), and only the ones in use go in.
4. For a Commodore, the file starts with a line of BASIC that starts the code. For the NES, [nes.zig](nes.zig) adds the reset code, the routine that runs at each screen refresh, and the header of the cartridge.

`run` puts the result in a simulator: [sim.zig](sim.zig) for the processor, and [nes_sim.zig](nes_sim.zig) for the picture and the controllers of the NES. With `-shots`, `ztcl::nes run` also returns chosen frames as PNG pictures.

## Where to look

| To change | Open |
|---|---|
| Add a command of the machine | `profile` and `builtin` in [gen.zig](gen.zig), then [fake.tcl](fake.tcl) |
| Which Tcl is allowed | [src/subset/front.zig](../subset/front.zig), shared with the AVR compiler |
| The memory map of a machine | [board.zig](board.zig) |
| Math, printing, sound | [rt.zig](rt.zig) |
| Sprites, scrolling, and the refresh of the NES | [nes.zig](nes.zig) |
| The simulators | [sim.zig](sim.zig) and [nes_sim.zig](nes_sim.zig) |
| The Tcl commands | [cmd.zig](cmd.zig) |

## What to watch out for

- An int has 16 bits, half the size of the AVR one. A result that does not fit stops the program with `integer overflow`.
- The first page of memory (the zero page) is shared with the machine. `board.zig` has the bytes that are free. On the NES, the refresh routine owns the lowest ones.
- The rows of `profile` and the names of the enum `Cmd` must stay in the same order.
- NES graphics memory is safe to write only during the refresh pause. Code outside it queues its changes, and the refresh routine copies them.
- A write to the ROM of a banked cartridge must write the byte that is already there. `nes.zig` explains the table for it.
- `fake.tcl` and the compiled code must behave the same.
- The simulator decodes with the assembler's own table, so a wrong opcode can pass both. Check a new one against the documentation of the chip.

## How to test it

`zig build test` runs [gen_tests.zig](gen_tests.zig) and the tests of the simulators. This one runs each script of [tests/c64](../../tests/c64) on the fake machine and in the simulator, and compares the output and the sound:

```sh
zig-out/bin/ztcl --allow file,channels,interp,package --tclsh tests/c64/run.tcl
```

## Read more

- [The page of the C64](../../docs/modules/c64.md) and [of the NES](../../docs/modules/nes.md)
- [The plan and its decisions](../../docs/dev/6502-plan.md)
