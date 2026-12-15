# The Raspberry Pi Zero 2 W back end (#2440)

The compiled subset of Tcl for the Raspberry Pi Zero 2 W, board `pizero2w`: the same front end as the AVR back end (`src/subset/front.zig`), with AArch64 code for the Cortex-A53 of the BCM2710A1. The full interpreter on bare metal is a later part with its own plan (the owner, 2026-12-14).

## Done (part 1)

- `src/pizero/gen.zig`: the profile and the generator. It uses the assembler of the JIT (`src/jit/a64.zig`), whose `word` is now public for the system instructions. The image is `kernel8.img` at 0x80000: the start code parks cores 1 to 3 in `wfe`, puts the stack of core 0 below 0x80000, clears the static data after the image, sets the PL011 on GPIO 14 and 15 at 115,200 baud from the UART clock of 48 MHz, and calls the top level. The values are 64-bit ints with a stop on overflow, as Tcl goes past 64 bits.
- `src/pizero/board.zig`: the addresses (peripheral base 0x3F000000, GPIO, PL011, system timer), the pins of the header (GPIO 0 to 27), the reserved pins 14 and 15, and `config.txt`.
- The builtins: `ztcl::board::pin mode|write|read|toggle`, `ztcl::board::uart read|write`, `ztcl::board::array`, `clock milliseconds`, `after MS`, and `puts` to the UART. A copy of the latch of the pins in the static data gives `toggle` and an input the rule of the fake board.
- `src/pizero/sim.zig`: an interpreter of the AArch64 forms that the generator emits, on core 0, with models of the GPIO (GPFSEL, GPSET, GPCLR, GPLEV, GPPUD, GPPUDCLK), the PL011 (DR, FR), and the system timer (CLO, CHI). One microsecond is 100 instructions. An unknown word stops the run with `undefined`.
- `src/pizero/cmd.zig` and `fake.tcl`: the module `ztcl::pi` with `check`, `run`, and a fake board.
- `src/cli/pi.zig`: `ztcl pi check|build|run FILE`. It is a command of its own: the options of `ztcl avr` (boards, HEX files, the ADC, the display, `-pins`) do not apply to the Pi, and the two share the front end only.
- `src/subset/front.zig`: `Profile.int_bits`. A profile of 64 bits takes an int literal past 32 bits as `Expr.Kind.wide`. The AVR profile keeps 32 bits.
- Tests: `src/pizero/gen_tests.zig` (unit), and `tests/pizero/run.tcl`, which runs `tests/pizero/*.tcl` and the scripts of `tests/avr/` with no AVR command on the fake board and in the simulator and compares the output.

The generated words disassemble with `llvm-objdump` as the intended instructions. No image has run on a board yet.

## Next

1. Run an image on a board: blink on GPIO 17 and `puts` on the UART with a USB serial adapter. Check the GPU firmware start at EL2 and the UART clock of `init_uart_clock`.
2. The MMU and the caches: with the MMU off, each access is of Device memory, which is slow and faults on an unaligned access. Map the RAM as Normal cacheable and the peripherals as Device.
3. Doubles: the subset has doubles on the profile of the AVR back end. The A53 has the FP unit, so `double`, `sqrt`, and `round` map to `fadd`, `fsqrt`, and `frintn`. The sim needs those forms.
4. The rest of the board commands of the issue: GPIO edge events, PWM, I2C, SPI, and the stepper, encoder, and endstop commands of the AVR back end on the timer interrupt (an exception vector table and the ARM local timer or the system timer compare).
5. `ztcl.project` with `kind firmware` and `board pizero2w`: `ztcl build` writes the boot files, and `ztcl firmware` copies them to an SD card that the user names.
6. A golden test of the image words, and a test that each form of the generator decodes in `jit/a64_dis.zig` too.

## Open questions

- The firmware files (`bootcode.bin`, `start.elf`, `fixup.dat`) are under the license of Broadcom. The build tells the user to copy them; ztcl does not ship them.
- The ints of the AVR boards have 32 bits and those of the Pi have 64. A script that passes on the Pi can stop with an overflow on AVR.
- `ztcl::avr` and `ztcl::pi` define the same commands of `ztcl::board` for their fake boards, so one interpreter holds one fake board at a time.
