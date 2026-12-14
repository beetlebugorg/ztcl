# ztcl::avr

`ztcl::avr` compiles a script in a subset of Tcl to native machine code for an AVR board. The board runs the code with no interpreter. The module also runs the code in a simulator of the chip, and a fake board in Tcl runs the same script in ztcl.

```tcl
package require ztcl::avr
set hex [ztcl::avr::build $script -board cr10v3]
dict get [ztcl::avr::run $script -board uno] out
```

The `ztcl` program has the same commands:

```sh
ztcl avr check blink.tcl -board cr10v3
ztcl avr build blink.tcl -board cr10v3 -o blink.hex
ztcl avr run blink.tcl -board cr10v3 -pins
```

## The subset

ztcl parses the script with its own parser and `expr`. Each word that the board cannot run is an error at compile time, with its line and a hint.

- Values are 32-bit integers. Division rounds down, as in Tcl. An overflow stops the program with an error.
- `set`, `incr`, `if`, `while`, `for`, `switch`, `break`, `continue`, `proc`, `return`, `global`, and `puts` (with `-nonewline`).
- `switch` compares text, as in Tcl: a pattern is an int, such as `16`, and `default` comes last. Switch on `[format %c $code]` to match characters, such as `h`. `scan h %c` gives the code of a character.
- `expr` with integer operators and the functions `int`, `abs`, `min`, and `max`.
- Lists of ints: `set l {}`, `set l {1 2 3}`, `set l [list $a $b]`, `lappend`, `lindex` (with `end` and `end-N`), `llength`, `lset`, and `foreach x $l` or `foreach x {1 2 3}`. A list is global: a proc reaches it with `global`.
- The compiler computes the most elements that each list can hold, and gives the list that much SRAM. It counts a `for` with a constant start, limit, and step, such as `for {set i 0} {$i < 10} {incr i}` or `$i < $n` with `set n 10` at the top, and a `foreach`; `set l {}` empties the list. A `lappend` in a `while` loop, or in a loop with a limit that is not a constant, has no bound and is an error at that line. A `foreach` cannot change its own list: in Tcl it walks a copy.
- `avr::array NAME SIZE` makes a fixed array. An index outside an array or a list stops the program.
- A string is only a literal of `puts`.

## The board

| Command | What it does |
|---|---|
| `avr::pin mode PIN in\|out\|pullup` | Sets the mode of a pin. |
| `avr::pin write PIN 0\|1`, `avr::pin toggle PIN`, `avr::pin read PIN` | Drives and reads a pin. |
| `avr::adc CHANNEL` | Reads an analog input: 0 to 1023. |
| `avr::millis`, `avr::delay MS`, `after MS` | The time from Timer0 at 1 kHz. |
| `avr::claim GROUP` | Frees the reserved pins of GROUP for the script, such as `stepper` on the board `cr10v3`. A pin with no group, such as a heater, stays reserved. |
| `avr::uart read`, `avr::uart write BYTE` | The serial port, UART0. `read` gives the next byte, or -1 when no byte has come. `puts` writes to it too. |
| `avr::eeprom read ADDR`, `avr::eeprom write ADDR BYTE` | The EEPROM. |

The pins have the numbers of Arduino. `ztcl avr boards` gives the boards. A board can reserve pins: the board `cr10v3` holds the heaters and the fans low and the stepper drivers off, and a script that uses one of these pins does not compile. A script that drives a motor starts with `avr::claim stepper`.

## Errors on the board

An error, such as an overflow or an index outside an array, prints `error: TEXT at line N` on the serial port and stops the chip. `ztcl::avr::run` gives the status `error`.

## The CR-10 V3

The board of the CR-10 V3 has an ATmega2560 at 16 MHz with the bootloader of Arduino. The code replaces the firmware of the printer, so save the firmware first:

```sh
avrdude -p m2560 -c wiring -P /dev/ttyUSB0 -b 115200 -U flash:r:marlin-backup.hex:i
avrdude -p m2560 -c wiring -P /dev/ttyUSB0 -b 115200 -D -U flash:w:blink.hex:i
```

The serial port runs at 115200 baud. Flash `marlin-backup.hex` the same way to put the firmware back. [`examples/avr/cr10v3-hello.tcl`](../../examples/avr/cr10v3-hello.tcl) prints on the serial port and reads the endstops. [`examples/avr/cr10v3-stepper.tcl`](../../examples/avr/cr10v3-stepper.tcl) homes and moves the X stepper from letters on the serial port.

The fake board runs a script in ztcl, with the same output as the chip. `after MS` waits on the clock of the fake board:

```tcl
package require ztcl::avr
ztcl::avr::fake board cr10v3
ztcl::avr::fake input hfbq
ztcl::avr::fake drive 3 1
source examples/avr/cr10v3-stepper.tcl
```
