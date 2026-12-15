# A stepper

Moves the Y motor of a CR-10 V3: one turn forward, back to 0, then four half turns, and back to 0. It prints the place after each move on the serial port.

## Parts

- A Creality CR-10 V3 with its mainboard (Creality v2.5.2, ATmega2560), or a Mega with a step and dir driver.
- A USB cable.

## Wiring

The Y motor stays on its connector of the board. `-axis y` gives the pins of the driver:

| Pin | Port | Use |
|---|---|---|
| 60 | PF6 | STEP of Y |
| 61 | PF7 | DIR of Y |
| 56 | PF2 | ENABLE of Y, active low |

## Build and upload

In this folder:

```sh
ztcl build
ztcl firmware
```

`ztcl build` writes `build/stepper.hex`. `ztcl firmware` builds the project and uploads it. To see the moves first in the simulator:

```sh
ztcl avr run main.tcl -board cr10v3
```

## What you see

The bed moves one turn of the motor forward and back, then in four half turns, then back to the start. A serial terminal at 115200 baud shows the place of the motor after each move: `at 3200`, `at 0`, `at 1600`, and so on. The driver turns off 1 s after the last step, so the bed can move by hand.
