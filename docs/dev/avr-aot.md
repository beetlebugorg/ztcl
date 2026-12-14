# Tcl to AVR: native code for the board

Status: plan. No code yet. The owner reviews this page before task 01.

The goal is to run Tcl scripts on an ATmega2560 and on boards of the same family (ATmega1284P, ATmega328P). The ATmega2560 has 256 KB of flash, 8 KB of SRAM, and 4 KB of EEPROM, with no FPU. The interpreter of ztcl does not fit. So `ztcl` compiles a script ahead of time on the host into AVR machine code, and writes a `.hex` file to flash. No VM runs on the board, and no AVR compiler takes part in the build: the encoder of ztcl writes each instruction, the runtime too.

## The parts

| Part | Where | What it is |
|---|---|---|
| The encoder | `src/avr/enc.zig` | The AVR instructions as 16-bit and 32-bit words, from the instruction set manual. A disassembler in `src/avr/dis.zig` and golden tests, as `src/jit/x64.zig` and `src/jit/a64.zig` have. |
| The front end | `src/avr/front.zig` | Checks the subset, infers the type of each variable, and makes a small typed IR. |
| The code generator | `src/avr/gen.zig` | Turns the IR into AVR code: register allocation, calls, jumps with fixups, and the frames. |
| The runtime | `src/avr/rt/` | The reset vector, the start code, soft f64, 32-bit multiply and divide, the UART, the timer of `millis`, and the stop routine. Each routine is Zig code that calls the encoder, so the runtime is machine code from ztcl too. The linker puts in only the routines that a script calls. |
| The board layer | `src/avr/board/NAME.zig` | The registers, the pins, the vectors, and the sizes of one MCU. |
| The writer | `src/avr/hex.zig` | Intel HEX, and an ELF file for debuggers. |
| The simulator | `src/avr/sim.zig` | An AVR core in Zig with the flash, the SRAM, the registers of I/O, and a fake board. It counts cycles. It runs the code of each test on the host. |
| The subcommand | `src/cli/avr.zig` | `ztcl avr check`, `ztcl avr build`, and `ztcl avr run` (the simulator). |

## The Tcl subset

The subset is a static form of Tcl. The front end refuses each script outside it, with the line and the reason.

- Commands: `proc`, `set`, `incr`, `if`, `while`, `for`, `foreach` over a constant list or a fixed array, `return`, `break`, `continue`, `expr`, `puts` (to the UART), `after ms` (a busy wait).
- Values: 32-bit integers, f64, booleans, and constant strings. A variable has one type in a proc. The front end infers the type from the first `set`, and refuses a later `set` of another type.
- Fixed arrays: `avr::array name size type`. No lists, dicts, or strings that grow at run time. The front end refuses each command that allocates.
- Procs: no `uplevel`, `upvar`, `eval`, `rename`, `info`, or a command name from a variable. Recursion is allowed up to the stack limit.
- Board commands, in the namespace `avr::`: `pin mode N in|out|pullup`, `pin write N 0|1`, `pin read N`, `adc N`, `pwm N value`, `millis`, `uart read`, `eeprom read|write`.

## Development of a script

The subset must be easy to write for. A script is plain Tcl, so the tools of ztcl work on it.

- `ztcl avr check script.tcl` runs the front end only. Each error has the file, the line, the command, and a fix: "line 12: `lappend` allocates. Use `avr::array buf 16 int` and `set buf($i) ...`."
- The module `ztcl::avr` gives each `avr::` command to the normal interpreter, with a fake board: pins in memory, the UART on stdout, `millis` from a counter. So a script runs in `ztcl` and in the REPL with no board, and `ztcl debug` steps through it.
- `ztcl avr run` runs the compiled code in the simulator. Its output equals the output of the script in `ztcl`, and the differential test checks this. `-pins` shows the pins in the terminal, and `-cycles` prints the cycle count of each proc.
- A test script can set an input pin or an ADC value at a time, in the fake board and in the simulator.
- `ztcl avr build -size` prints the flash and SRAM use of each proc, array, and runtime routine.
- The docs page lists each command of the subset with an example, and the Learn course gets a lesson that blinks an LED.

## The code

- Calls: a proc has a frame on the hardware stack, with `Y` as the frame pointer. Arguments go in registers r25 to r8, as in the ABI of avr-gcc, so a debugger reads the frames. The ATmega2560 has a 3-byte return address (`EIND`, `eicall`). The board layer gives the size.
- Registers: a linear scan allocator over the IR of one proc. An i32 uses 4 registers and an f64 uses 8, so most f64 values live in the frame.
- Flash above 128 KB: `call` and `jmp` reach the full flash. `rcall` and `rjmp` go in only where the target is in range, after a pass that shrinks the jumps.
- Constants: in flash, read with `lpm` and `elpm`.
- No heap. Each array has a fixed address in SRAM.

## The limits on the board

- Stack: the start code puts a guard byte below the stack. Each proc checks `SP` against its frame size at entry, and jumps to the stop routine with the code `stack`. The stop routine writes the code and the line to the UART, and blinks the LED of the board.
- Each array index has a check, and an index out of range stops with `index`.
- Compute limit: off by default on the board. With `-compute-limit N`, each loop back edge and each call counts compute units, as in the interpreter.
- The simulator has its own limits of cycles and memory, so a test on the host does not hang.

## Floats

The runtime has soft f64 in machine code: add, sub, mul, div, sqrt, compare, and the conversions to and from i32. Each result equals the result of the host, bit for bit, with round to nearest and ties to even. The test runs each routine in the simulator on many inputs and compares the bits with the f64 of Zig. The routines are near 2 KB of flash.

## Tests

- The encoder: golden tests of each instruction form, and a round trip through the disassembler.
- The simulator: tests of each instruction against the cycles and the flags of the instruction set manual. A cross check runs a set of programs in simavr, if it is installed, and compares the state. simavr is a test tool, and no build depends on it.
- The differential test: each script of `tests/avr/` runs in `ztcl` with the module `ztcl::avr`, and in the simulator. The outputs must be equal.
- A fuzzer makes random scripts of the subset with ints and f64, as the fuzzer of the point procs does.
- Size: a check keeps the runtime of a blink script under 2 KB of flash, and a test of the ATmega328P checks that the examples fit in 32 KB.

## Open questions

1. The flash program: write `.hex` only, and leave the upload to avrdude, or add `ztcl avr flash` with the STK500v2 protocol over a serial port.
2. Strings: constant only, or a fixed buffer per proc for `format` and `append`.
3. The other MCUs of the first release.
4. The cross check with simavr: in the gate, or a manual check.

## Rules

The rules of AGENTS.md apply. The default `ztcl` gets no new capability: `ztcl avr build` writes a file, and `ztcl avr flash` (if it is added) uses the serial port of the host. Each new file has the `//!` header, the copyright line, and the SPDX line. Write the encoder and the simulator from the AVR instruction set manual and the datasheet of each MCU. Write soft f64 from IEEE 754. Credit each source in `docs/references/avr.md`.
