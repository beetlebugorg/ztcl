# A knob drives a stepper

The knob of the CR-10 V3 display turns the Y motor. Each click is 1/20 of a turn of the motor, so a turn of the knob is a turn of the motor. A press of the knob makes the place of now the zero.

## Parts

- A Creality CR-10 V3 with its display and knob, or a Mega with a quadrature encoder and a step and dir driver.
- A USB cable.

## Wiring

The display, the knob, and the Y motor stay on their connectors of the board.

| Pin | Port | Use |
|---|---|---|
| 33 | PC4 | Line A of the knob |
| 31 | PC6 | Line B of the knob |
| 35 | PC2 | Button of the knob, to ground |
| 60 | PF6 | STEP of Y |
| 61 | PF7 | DIR of Y |
| 56 | PF2 | ENABLE of Y, active low |

The knob of the CR-10 V3 has 20 clicks a turn and 4 changes of its lines a click.

## Build and upload

```sh
ztcl build
ztcl firmware
```

## What you see

A turn of the knob to the right turns the motor one turn forward, and a turn to the left turns it back. A fast turn of the knob bends the move of the motor with no stop, and no click is lost: the motor and the knob run from the interrupt of a timer. The serial port shows the count of clicks, and `zero` at each press.
