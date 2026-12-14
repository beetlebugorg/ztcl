# Tcl to AVR: a small VM on the board

Status: plan. No code yet. The owner reviews this page before task 01.

The goal is to run Tcl scripts on an ATmega2560 and on boards of the same family (ATmega1284P, ATmega328P). The ATmega2560 has 256 KB of flash, 8 KB of SRAM, and 4 KB of EEPROM, with no FPU. The interpreter of ztcl does not fit. So `ztcl` compiles a script ahead of time on the host, and a small VM in flash runs the result on the board.

## The parts

| Part | Where | What it is |
|---|---|---|
| The front end | `src/avr/compile.zig` | Checks the subset, resolves names, and writes the image. Runs on the host, in the `ztcl` program. |
| The image | `src/avr/image.zig` | The format of the compiled program: a header, a constant pool, the procs, and the bytecode. |
| The VM | `src/avr/vm.zig` | The interpreter of the image. Zig, built for `avr-freestanding` with the target of each MCU. The same file builds for the host, for the tests. |
| Soft f64 | `src/avr/f64.zig` | IEEE 754 binary64 add, sub, mul, div, sqrt, compare, and the conversions, in integer code. |
| The board layer | `src/avr/board/NAME.zig` | Pins, UART, timers, and the ADC of one MCU. |
| The subcommand | `src/cli/avr.zig` | `ztcl avr build script.tcl -mcu atmega2560 -o out.hex`, and `ztcl avr run` for the host form of the VM. |

## The Tcl subset

The subset is a static form of Tcl. The front end refuses each script outside it, with the line and the reason.

- Commands: `proc`, `set`, `incr`, `if`, `while`, `for`, `foreach` over a constant list or a fixed array, `return`, `break`, `continue`, `expr`, `puts` (to the UART), `after ms` (a busy wait).
- Values: 32-bit integers, f64, booleans, and constant strings. A variable has one type in a proc. The front end infers the type from the first `set`, and refuses a later `set` of another type.
- Fixed arrays: `avr::array name size type`. No lists, dicts, or strings that grow at run time. The front end refuses each command that allocates.
- Procs: no `uplevel`, `upvar`, `eval`, `rename`, `info`, or a command name from a variable. Recursion is allowed up to the stack limit.
- Board commands, in the namespace `avr::`: `pin mode N in|out|pullup`, `pin write N 0|1`, `pin read N`, `adc N`, `pwm N value`, `millis`, `uart read`, `eeprom read|write`.

## Development of a script

The subset must be easy to write for. A script is plain Tcl, so the tools of ztcl work on it.

- `ztcl avr check script.tcl` runs the front end only. Each error has the file, the line, the command, and a fix: "line 12: `lappend` allocates. Use `avr::array buf 16 int` and `set buf(\$i) ...`."
- The module `ztcl::avr` gives each `avr::` command to the normal interpreter, with a fake board: pins in memory, the UART on stdout, `millis` from a counter. So a script runs in `ztcl` and in the REPL with no board, and `ztcl debug` steps through it.
- The fake board can show the pins in the terminal (`ztcl avr run -pins`), and a test script can set an input pin or an ADC value at a time.
- `ztcl avr run` runs the compiled image in the host VM. Its output equals the output of the script in `ztcl`, and the differential test checks this.
- `ztcl avr build -size` prints the flash and SRAM use of each proc and array.
- The docs page lists each command of the subset with an example, and the Learn course gets a lesson that blinks an LED.

## The image

The image goes in flash, after the VM, and the VM reads it with `lpm` (`elpm` above 64 KB on the ATmega2560). The format is little-endian:

- A header: the magic `ZTA1`, the version, the MCU id, the size of each section, and a CRC-16.
- The constant pool: integers, f64 values, and strings.
- The proc table: for each proc, the offset of its code, the count of arguments, and the count of slots.
- The bytecode: an op of one byte, then operands of one or two bytes. The op set is new and smaller than the op set of `src/vm.zig`: typed ops for each type (`add_i32`, `add_f64`), jumps, calls, slot loads and stores, and one op for each board command.

The front end resolves each type, so the VM does no type check at run time. A slot is 8 bytes, the size of an f64.

## The limits on the board

- Stack: a fixed block of SRAM. A push past its end stops the program with the code `stack`, and the VM writes the code to the UART and blinks the LED of the board.
- Compute limit: off by default on the board. With `-compute-limit N`, the VM counts compute units as the host VM does.
- The VM checks each array index, and stops with `index` on an index out of range.
- No heap. The VM has no allocator.

## Floats

The board uses soft f64, and each result equals the result of the host, bit for bit. Rounding is round to nearest, ties to even. The host test compares `src/avr/f64.zig` with the f64 of Zig on many inputs. avr-libc's `double` is 32 bits by default, so the VM does not use it.

## Tests

- Host: `src/avr/vm.zig` builds for the host. `ztcl avr run script.tcl` runs the image there, with a fake board. A differential test runs each script of `tests/avr/` in ztcl and in the host VM, and compares the output. The front end maps each board command to a fake in ztcl for this test.
- Emulator: simavr runs the `.hex` for the ATmega2560 and checks the UART output. simavr is a test tool, and no build of ztcl depends on it.
- Size: a check keeps the VM under 24 KB of flash and 1 KB of static SRAM on the ATmega2560.

## Open questions

1. Zig for `avr` has gaps in the LLVM backend (calls through pointers, 64-bit math). Task 01 tests the build of Zig 0.17.0 for `avr-freestanding-none` with `-mcpu=atmega2560`. If it fails, the VM is written in C and built with avr-gcc, and avr-gcc becomes a test and release tool.
2. The flash program: write `.hex` only, and leave the upload to avrdude, or add `ztcl avr flash` with the STK500v2 protocol over a serial port.
3. Strings: constant only, or a fixed buffer per proc for `format` and `append`.
4. The other MCUs of the first release.

## Rules

The rules of AGENTS.md apply. The default `ztcl` gets no new capability: `ztcl avr build` writes a file, and `ztcl avr flash` (if it is added) uses the serial port of the host. Each new file has the `//!` header, the copyright line, and the SPDX line. Credit the datasheet of the MCU and the IEEE 754 standard in `docs/references/avr.md`.
