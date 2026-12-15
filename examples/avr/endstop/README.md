# An endstop

Homes the X axis of a CR-10 V3 to its endstop switch, then moves 1600 steps away from it.

## Parts

- A Creality CR-10 V3, or a Mega with a step and dir driver and a switch.
- A USB cable.

## Wiring

The X motor and the X endstop stay on their connectors of the board.

| Pin | Port | Use |
|---|---|---|
| 54 | PF0 | STEP of X |
| 55 | PF1 | DIR of X |
| 38 | PD7 | ENABLE of X, active low |
| 3 | PE5 | X endstop: a switch from the pin to ground |

Pin 3 is the X endstop of the Mega pin map of RAMPS boards. Check the endstop pin of your board before a run.

## How it works

1. The motor moves fast toward the switch, and the script reads the switch until it closes. The stop slows the motor down, so it ends a little past the switch.
2. The motor backs off a step at a time until the switch opens, then 20 steps more.
3. The motor comes back a step at a time until the switch closes, and that place becomes 0.

The zero is thus the first step at which the switch closes, whatever the speed of the first move.

## Build and upload

```sh
ztcl build
ztcl firmware
```

In the simulator, `-drive` changes the level of the switch at a time of the run:

```sh
ztcl avr run main.tcl -board cr10v3 -drive 3=0@200 -drive 3=1@600 -drive 3=0@900
```

## What you see

The carriage moves to the left until it touches the switch, backs off a little, and touches it again slowly. It then moves 1600 steps (half a turn of the motor) to the right. The serial port shows `homed: the switch closes at x 0` and `x 1600`.
