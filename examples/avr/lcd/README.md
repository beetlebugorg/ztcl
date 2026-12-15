# The display

Draws on the 128 x 64 display of a CR-10 V3: a frame, a title, a gauge with a needle that sweeps over a half circle, and the value in the big font.

## Parts

- A Creality CR-10 V3 with its stock display (an ST7920 in serial mode), or a Mega with that display.
- A USB cable.

## Wiring

The display stays on its connector of the board.

| Pin | Port | Use |
|---|---|---|
| 16 | PH1 | CS of the display |
| 17 | PH0 | Data of the display |
| 23 | PA1 | Clock of the display |

## The commands

| Command | Draws |
|---|---|
| `lcd rect X Y W H ?-fill?` | A rect, or a filled rect |
| `lcd circle X Y R ?-fill?` | A circle, or a disk |
| `lcd arc X Y R START EXTENT` | A part of a circle, in degrees, 0 at 3 o'clock |
| `lcd line X0 Y0 X1 Y1 ON` | A line, or the erase of one with ON 0 |
| `lcd text X Y STRING ?-font small\|big?` | Text |
| `lcd invert X Y W H` | The flip of each pixel of a rect |
| `lcd show` | Sends the rows that changed to the display |

## Build and upload

```sh
ztcl build
ztcl firmware
```

The simulator draws the display in the terminal:

```sh
ztcl avr run main.tcl -board cr10v3 -lcd
```

## What you see

The title "ztcl on the board" in a black bar, the gauge on the left, and a number from 0 to 16 on the right. The needle moves one step each 200 ms. The last frame keeps the needle at 16.
