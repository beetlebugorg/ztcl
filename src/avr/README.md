# Tcl on Arduino boards

This folder compiles a small, strict part of Tcl to machine code for AVR chips, such as the ones on the Arduino Uno and Mega. The board runs the result directly. It has no interpreter on it, and the build needs no other compiler.

You can try a script without a board, in two ways: on a fake board in normal Tcl, or compiled and run in a simulator of the chip. Scripts use `ztcl::avr`, and the shell has `ztcl avr`.

## How it works

Follow `ztcl avr build blink.tcl`:

1. [src/cli/avr.zig](../cli/avr.zig) reads the file and calls `compile` in [gen.zig](gen.zig).
2. `front.check` in [src/subset/front.zig](../subset/front.zig) reads the script and finds the type of each variable. It rejects what the board cannot do, with the line and a hint. The table `profile` in `gen.zig` gives it the board commands.
3. The generator goes through the checked program and writes AVR instructions with the assembler in [enc.zig](enc.zig).
4. [rt.zig](rt.zig) adds the start code and the helper routines, such as division and output. Only the routines that the script needs go in.
5. [hex.zig](hex.zig) writes the file that a board accepts. On Linux, `ztcl firmware` sends it to a board with the bootloader of the Arduino Mega, through [stk500v2.zig](stk500v2.zig).

`ztcl avr run` stops before step 5 and runs the instructions in [sim.zig](sim.zig).

## Where to look

| To change | Open |
|---|---|
| Add a board, or its pins | [board.zig](board.zig) |
| Add a board command | `profile` and `builtin` in [gen.zig](gen.zig), then the same command in [fake.tcl](fake.tcl) |
| Which Tcl is allowed | [src/subset/front.zig](../subset/front.zig), shared with [src/m6502](../m6502/README.md) |
| A helper routine or a run-time error | [rt.zig](rt.zig) |
| Stepper motors and knobs | [motion.zig](motion.zig) |
| Drawing on the display | [lcd.tcl](lcd.tcl), and [font5x7.txt](font5x7.txt) for the letters |
| The simulated chip, or its display | [sim.zig](sim.zig), or [st7920.zig](st7920.zig) |

## What to watch out for

- A 3D printer board has heaters. `board.zig` lists them as reserved pins: the start code turns them off, and a script that uses one does not compile. Keep that true for each new board.
- A script must do the same on the fake board and on the chip. When you change one, change the other.
- The rows of `profile` and the names of the enum `Cmd` must stay in the same order.
- An int has 32 bits here. A result that does not fit stops the program with an error, where Tcl gives a larger number.
- A routine in `rt.zig` must keep the register rules at the top of that file: r1 is zero, and Y is the frame.
- The simulator uses the assembler's table to decode. An error in the table can hide in both, so [enc_golden.zig](enc_golden.zig) compares it with a real compiler. That file is generated.

## How to test it

`zig build test` runs [gen_tests.zig](gen_tests.zig) and the tests of the assembler and the simulator. This one runs each script of [tests/avr](../../tests/avr) on the fake board and in the simulator, and compares the output:

```sh
zig-out/bin/ztcl --allow file,channels,interp,package --tclsh tests/avr/run.tcl
```

## Read more

- [The module page](../../docs/modules/avr.md), with the language and the boards
- [The first plan](../../docs/dev/avr-aot.md). It has the reasons, but its status line and some of its names are older than the code
- [Example projects](../../examples/avr)
