# Tasks for Tcl to AVR

[The plan](../avr-aot.md) gives the design. Do the tasks in the order of their numbers. One task is one branch.

| Task | Result |
|---|---|
| 01 | `src/avr/enc.zig` and `src/avr/dis.zig`: the encoder and the disassembler, with golden tests. |
| 02 | `src/avr/sim.zig`: the simulator, with the tests of the instructions and the fake board. |
| 03 | `src/avr/hex.zig`, the board layer of the ATmega2560, the start code, the UART, and the stop routine. A hand-written program prints in the simulator. |
| 04 | `src/avr/rt/`: i32 multiply and divide, and soft f64, with the test against the f64 of Zig. |
| 05 | `src/avr/front.zig`: the subset check with errors that name a fix, and the type inference. `ztcl avr check`, and the module `ztcl::avr` with the fake board. |
| 06 | `src/avr/gen.zig`: the code generator. `ztcl avr build` and `ztcl avr run`. The differential test of `tests/avr/`, and the fuzzer. |
| 07 | The size checks, the ATmega1284P and ATmega328P, the page `docs/avr.md`, the reference entries, and the lesson. |

## State

- Task 01: done on the local branch. `src/avr/enc.zig` has 90 forms, `src/avr/dis.zig` decodes each of them, and `tools/avr/enc-golden.tcl` writes `src/avr/enc_golden.zig`, 2,595 rows from `zig cc`. The relative branches have tests from the manual, because `zig cc` leaves a relocation in their field.
- Task 02: done on the local branch. `src/avr/sim.zig` runs each form of `enc.zig` with the flags and the cycles of the manual, for the ATmega2560, ATmega1284P, and ATmega328P. The fake board is UART0. A test checks the flags of `add`, `adc`, `sub`, `sbc`, `cp`, and `cpc` for each pair of operands against wide arithmetic. Task 03 added Timer0 and its interrupt, the ADC, the EEPROM, and the levels of the pins.
- Tasks 03, 05, 06, and 07: done on the local branch, with integers only. The subset front end is shared (`src/subset/front.zig`): it reads the script with `interp.Parser` and `expr.compile`, checks it against a profile of a target, and gives a typed IR. `src/avr/gen.zig` is the AVR target, with its runtime in `src/avr/rt.zig`, the boards in `src/avr/board.zig` (with `cr10v3`), and Intel HEX in `src/avr/hex.zig`. The module `ztcl::avr` (`src/avr/cmd.zig`), the fake board in Tcl (`src/avr/fake.tcl`), and `ztcl avr` use it. `tests/avr/run.tcl` compares the fake board with the simulator on each board.
- Task 04, soft f64: not started. The AVR profile has no doubles, so a double is an error at compile time.
