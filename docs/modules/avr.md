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
ztcl avr run lcd.tcl -board cr10v3 -lcd
```

`-lcd` prints the 4 lines of the display at the end of the run, and `ztcl::avr::run` gives them as `lcd` in its dict.

## The subset

ztcl parses the script with its own parser and `expr`. Each word that the board cannot run is an error at compile time, with its line and a hint.

- Values are 32-bit integers. Division rounds down, as in Tcl. An overflow stops the program with an error.
- `set`, `incr`, `if`, `while`, `for`, `switch`, `break`, `continue`, `proc`, `return`, `global`, and `puts` (with `-nonewline`).
- `switch` compares text, as in Tcl: a pattern is an int, such as `16`, and `default` comes last. Switch on `[format %c $code]` to match characters, such as `h`. `scan h %c` gives the code of a character.
- `expr` with integer operators and the functions `int`, `abs`, `min`, and `max`.
- Lists of ints: `set l {}`, `set l {1 2 3}`, `set l [list $a $b]`, `lappend`, `lindex` (with `end` and `end-N`), `llength`, `lset`, and `foreach x $l` or `foreach x {1 2 3}`. A list is global: a proc reaches it with `global`.
- The compiler computes the most elements that each list can hold, and gives the list that much SRAM. It counts a `for` with a constant start, limit, and step, such as `for {set i 0} {$i < 10} {incr i}` or `$i < $n` with `set n 10` at the top, and a `foreach`; `set l {}` empties the list. A `lappend` in a `while` loop, or in a loop with a limit that is not a constant, has no bound and is an error at that line. A `foreach` cannot change its own list: in Tcl it walks a copy.
- `ztcl::board::array NAME SIZE` makes a fixed array. An index outside an array or a list stops the program.
- A string is only a literal of `puts`.

## The board

The commands of the board are in the namespace `ztcl::board`, the same on each chip. Import them at the top of the script, and use the short names, as the examples do:

```tcl
namespace import ztcl::board::*
pin mode 13 out
pin write 13 1
lcd goto 0 0
```

The import gives each command but `ztcl::board::array`, which keeps its full name, since `array` is a command of Tcl. Where Tcl has a command for the work, the board uses it: `puts`, `puts lcd`, `after`, and `clock milliseconds`.

| Command | What it does |
|---|---|
| `ztcl::board::pin mode PIN in\|out\|pullup` | Sets the mode of a pin. |
| `ztcl::board::pin write PIN 0\|1`, `ztcl::board::pin toggle PIN`, `ztcl::board::pin read PIN` | Drives and reads a pin. |
| `ztcl::board::adc CHANNEL` | Reads an analog input: 0 to 1023. |
| `clock milliseconds`, `after MS` | The time from Timer0 at 1 kHz, from 0 at the start. These are the commands of Tcl, with the forms that the board has. |
| `ztcl::board::lcd clear` | Clears the display and moves to row 0, column 0. |
| `ztcl::board::lcd goto ROW COL` | Moves to a place of the display: ROW 0 to 3, COL 0 to 15. The ST7920 addresses 2 characters at a time, so an odd COL writes a space at COL - 1. Another place stops the program. |
| `ztcl::board::lcd pixel X Y ON` | Sets the pixel at X, Y in the frame of the graphics when ON is not 0, else clears it. X is 0 to 127, Y 0 to 63; another pixel stops the program. The display changes at `lcd show`. |
| `ztcl::board::lcd line X0 Y0 X1 Y1 ON` | Draws a line in the frame, both ends included. |
| `ztcl::board::lcd fill ON` | Sets or clears each pixel of the frame. |
| `ztcl::board::lcd rect X Y W H ?-fill?` | Draws the outline of a rect W wide and H high, with its top left corner at X, Y. `-fill` fills it. |
| `ztcl::board::lcd circle X Y R ?-fill?` | Draws a circle with its center at X, Y and the radius R, with the midpoint algorithm. `-fill` fills it. |
| `ztcl::board::lcd arc X Y R START EXTENT` | Draws a part of the circle, as the arc of Tk: the angles in degrees, 0 at 3 o'clock, a positive EXTENT counterclockwise. |
| `ztcl::board::lcd invert X Y W H` | Flips each pixel of the rect. The shapes leave out each pixel outside the display, so a shape can cross the edge. The compiler links a shape only when the script uses it. |
| `ztcl::board::lcd text X Y STRING ?-font small\|big?` | Draws STRING in the frame with its top left corner at X, Y. The small font is 7 pixels high and proportional, with digits all 5 wide so numbers keep their columns; big is the small font at 2 times. STRING takes `$var` and `[expr]` as `puts` does. A character outside the display is clipped. |
| `ztcl::board::lcd show` | Sends the rows of the frame that changed since the last show to the display, and turns the graphics on. The text stays over the graphics. The place of the text goes to row 0, column 0: use `lcd goto` after a show. A full frame takes about 90 ms. |
| `puts lcd TEXT`, `puts -nonewline lcd TEXT` | Writes on the display at the place, with the same words as `puts` on the serial port, ints too. A newline moves to the start of the next row; a character past column 15 is dropped. |
| `ztcl::board::claim GROUP` | Frees the reserved pins of GROUP for the script, such as `stepper` on the board `cr10v3`. A pin with no group, such as a heater, stays reserved. |
| `ztcl::board::uart read`, `ztcl::board::uart write BYTE` | The serial port, UART0. `read` gives the next byte, or -1 when no byte has come. `puts` writes to it too. |
| `ztcl::board::eeprom read ADDR`, `ztcl::board::eeprom write ADDR BYTE` | The EEPROM. |

The pins have the numbers of Arduino. `ztcl avr boards` gives the boards. A board can reserve pins: the board `cr10v3` holds the heaters and the fans low and the stepper drivers off, and a script that uses one of these pins does not compile. A script that drives a motor starts with `ztcl::board::claim stepper`.

## Motors and knobs

`ztcl::board::stepper NAME ?options?` makes the command NAME for a stepper driver, as a Tk widget makes the command of its path. The motor runs in the background: the interrupt of Timer1, 20,000 times a second, steps each motor with a speed-up, a top speed, and a slow-down, while the script goes on. A new target in the middle of a move bends the move, with no stop. The command goes at the top level, and its options are numbers or words that the compiler knows.

```tcl
namespace import ztcl::board::*
stepper y -axis y -speed 8000 -accel 40000 -idle-off 2000
y moveto 3200
while {[y busy]} {}
puts [y position]
```

| Option | Value |
|---|---|
| `-axis NAME` | The driver of an axis of the board, such as `x`, `y`, `z`, or `e` on `cr10v3`: its step, dir, and enable pins. The pins of the axis are free for the stepper with no `claim`. |
| `-step PIN`, `-dir PIN`, `-enable PIN` | The pins of a driver, in place of `-axis` or over one pin of it. The enable is active low. |
| `-invert-dir 0\|1` | 1 turns the motor the other way. |
| `-speed STEPS/S` | The top speed, 1 to 10000. The default is 1000. |
| `-accel STEPS/S2` | The speed-up and the slow-down, 24 to 10000000. The default is 4000. |
| `-idle-off MS` | Turns the driver off MS ms after the last step; 0, the default, keeps it on. |

| Command | What it does |
|---|---|
| `NAME moveto POS` | Sets the target to POS, in steps, and returns at once. |
| `NAME move STEPS` | Moves the target by STEPS. |
| `NAME position` | The place of the motor now. |
| `NAME target` | The target. |
| `NAME busy` | 1 while the motor moves or is not at its target, else 0. |
| `NAME stop` | Slows down to a stop: the target becomes the place where the slow-down ends. |
| `NAME zero` | Makes the place of now 0, with the motor at rest at once. |

`ztcl::board::encoder NAME -a PIN -b PIN ?-button PIN? ?-steps-per-detent 2|4?` makes the command NAME for a knob with a quadrature encoder, read at each tick of the same interrupt, so no click is lost while the script draws. The pins get their pull-ups. On `cr10v3` the knob of the display is `-a 33 -b 31 -button 35`.

| Command | What it does |
|---|---|
| `NAME count` | The clicks since the start or the last `zero`: up when the line of `-a` changes ahead of the line of `-b`, which is clockwise for the knob of `cr10v3`, else down; 4 changes of the lines to a click, or 2 with `-steps-per-detent 2` for a knob with half a cycle a click. |
| `NAME pressed` | 1 once for each press of the button, else 0. |
| `NAME zero` | Makes the count 0. |

In `ztcl avr run`, `-drive PIN=LEVEL@MS` changes the level of a pin at MS ms of the run, to turn a knob. On the fake board, `ztcl::avr::fake turn NAME CLICKS` turns a knob, `ztcl::avr::fake press NAME` presses its button, and `ztcl::avr::fake steppers` gives the place and the steps of each motor. Each command of a stepper or a knob takes 1 ms of the clock of the fake board, so a loop that waits on `busy` ends.

## A firmware project

A project of kind `firmware` names its board, and `ztcl build` in its folder writes `build/NAME.hex`:

```
format 1
kind   firmware
name   dial
main   main.tcl
board  cr10v3
```

`ztcl firmware` with no file builds the project and uploads it to the board. `ztcl run` does not run a firmware project; `ztcl avr run main.tcl -board cr10v3` runs it in the simulator.

## Errors on the board

An error, such as an overflow or an index outside an array, prints `error: TEXT at line N` on the serial port and stops the chip. `ztcl::avr::run` gives the status `error`.

## The CR-10 V3

The board of the CR-10 V3 has an ATmega2560 at 16 MHz with the bootloader of Arduino. `ztcl firmware` uploads a HEX file through that bootloader, with no avrdude. The code replaces the firmware of the printer, so save the firmware first:

```sh
ztcl firmware -read marlin-backup.hex -board cr10v3
ztcl firmware blink.hex -board cr10v3
```

With no `-port`, `ztcl firmware` takes the one serial port of `/dev/ttyUSB*` and `/dev/ttyACM*`. It resets the board, checks the signature of the chip against the board, writes the flash, and reads it back to check it. The serial port works on Linux for now.

The serial port runs at 115200 baud. Upload `marlin-backup.hex` the same way to put the firmware back. [`examples/avr/cr10v3-hello.tcl`](../../examples/avr/cr10v3-hello.tcl) prints on the serial port and reads the endstops. [`examples/avr/cr10v3-stepper.tcl`](../../examples/avr/cr10v3-stepper.tcl) homes and moves the X stepper from letters on the serial port. [`examples/avr/cr10v3-lcd.tcl`](../../examples/avr/cr10v3-lcd.tcl) writes the endstops and a counter on the display.

The display of the CR-10 V3 is a 128x64 ST7920 on its 3-wire serial bus, with CS on pin 16, the data on pin 17, and the clock on pin 23. The knob of the display has its encoder on pins 33 and 31 and its button on pin 35, each with a pull-up; the button reads 0 when pressed. The heater, fan, and stepper pins come from the RAMPS map of Marlin and are not yet checked on this board. These pins are reserved as the group `lcd`: `ztcl::board::lcd` and `puts lcd` use them, and `ztcl::board::pin` cannot drive them.

The fake board runs a script in ztcl, with the same output as the chip. `after MS` waits on the clock of the fake board, and `ztcl::avr::fake lcd` gives the 4 lines of its display:

```tcl
package require ztcl::avr
ztcl::avr::fake board cr10v3
ztcl::avr::fake input hfbq
ztcl::avr::fake drive 3 1
source examples/avr/cr10v3-stepper.tcl
```
