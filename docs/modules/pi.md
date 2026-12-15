# ztcl::pi

`ztcl::pi` compiles a script in a subset of Tcl to AArch64 machine code for the Raspberry Pi Zero 2 W (board `pizero2w`, BCM2710A1 with Cortex-A53 cores). The board boots the code from its SD card with no operating system and no interpreter. The module also runs the code in a simulator of the board, and a fake board in Tcl runs the same script in ztcl.

```tcl
package require ztcl::pi
ztcl::pi::check $script
dict get [ztcl::pi::run $script] out
```

The `ztcl` program has the same commands, and `build` writes the files of the boot partition:

```sh
ztcl pi check blink.tcl
ztcl pi build blink.tcl -o boot
ztcl pi run blink.tcl -drive 4=1
```

`ztcl pi build` writes `kernel8.img` and `config.txt`. Copy them to the FAT partition of an SD card with the firmware files of the Raspberry Pi: `bootcode.bin`, `start.elf`, and `fixup.dat`. The output of `puts` goes to the UART on GPIO 14 (TX) and GPIO 15 (RX) at 115,200 baud, 8N1.

## The subset

The subset is the subset of [`ztcl::avr`](avr.md), with these differences:

- Values are 64-bit integers. An add, a subtract, a multiply, a negation, or a left shift past 64 bits stops the program with an error, where Tcl goes on with a bigger integer. Division rounds down, as in Tcl.
- A proc takes at most 8 arguments.
- There are no doubles yet.

## The board

The commands of the board are in the namespace `ztcl::board`, as on the AVR boards:

| Command | What it does |
|---|---|
| `ztcl::board::pin mode PIN in\|out\|pullup` | Sets the function of a GPIO. `pullup` turns on the pull-up of an input; `in` turns the pull off. |
| `ztcl::board::pin write PIN 0\|1` | Sets the level of an output. |
| `ztcl::board::pin read PIN` | Gives the level of a pin: the latch of an output, the level of an input. |
| `ztcl::board::pin toggle PIN` | Inverts the latch of a pin. |
| `ztcl::board::uart read` | Gives the next byte of the UART, or -1. |
| `ztcl::board::uart write BYTE` | Sends a byte on the UART. |
| `ztcl::board::array NAME SIZE` | Makes a fixed array of ints. |
| `clock milliseconds` | The milliseconds from the start, from the system timer of 1 MHz. |
| `after MS` | Waits MS milliseconds. |

A pin is a GPIO number of the BCM chip, 0 to 27, as on the header of the board. GPIO 14 and 15 are the UART of `puts`, and a script cannot write to them.

An error at run time, such as a division by zero, prints `error: TEXT at line N` on the UART and stops the program.

## The fake board

`package require ztcl::pi` defines the commands of the board in Tcl. `ztcl::pi::fake::drive PIN 0|1` drives an input from outside, and `ztcl::pi::fake::input TEXT` gives the text that `ztcl::board::uart read` reads. `after MS` moves the clock of the fake board and does not wait.

## The commands

| Command | What it does |
|---|---|
| `ztcl::pi::check SCRIPT` | Checks that a script is in the subset. An error has the line and a hint. |
| `ztcl::pi::run SCRIPT ?-in TEXT? ?-max-cycles N?` | Compiles the script and runs it in the simulator. Gives a dict: `out`, `status` (`done`, `error`, `limit`, or `fault`), and `cycles`. |

The plan of the back end is in [docs/dev/pizero-plan.md](../dev/pizero-plan.md).
