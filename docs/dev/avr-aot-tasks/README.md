# Tasks for Tcl to AVR

[The plan](../avr-aot.md) gives the design. Do the tasks in the order of their numbers. One task is one branch.

| Task | Result |
|---|---|
| 01 | Build a test file of Zig for `avr-freestanding-none` with `-mcpu=atmega2560`, with u64 math and a call through a pointer, and run it in simavr. Answers open question 1. |
| 02 | `src/avr/f64.zig`: soft f64 with the host test against the f64 of Zig. |
| 03 | `src/avr/image.zig`: the format, the writer, the reader, and a test of the round trip. |
| 04 | `src/avr/vm.zig` for the host: the typed ops, calls, arrays, and the limits. |
| 05 | `src/avr/compile.zig`: the subset check with errors that name a fix, the type inference, and the code. `ztcl avr check`, `ztcl avr run`, the module `ztcl::avr` with the fake board, and the differential test of `tests/avr/`. |
| 06 | The board layer of the ATmega2560, the `.hex` writer, and `ztcl avr build`. The simavr test. |
| 07 | The size check, the page `docs/avr.md`, the reference entries, and the other MCUs. |
