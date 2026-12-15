# A fan

Runs the part fan of a CR-10 V3 at a few speeds with PWM, and ends at a low speed.

## Parts

- A Creality CR-10 V3, or a Mega with a fan on a MOSFET.
- A USB cable.

## Wiring

The fan stays on its connector of the board.

| Pin | Port | Timer | Use |
|---|---|---|---|
| 9 | PH6 | Timer 2, OC2B | Part fan |
| 7 | PH4 | Timer 4, OC4B | Fan of the hot end |

`ztcl::board::claim fan` frees both fan pins: the board holds them low by default. `ztcl::board::pwm PIN DUTY` sets the duty, 0 for off to 255 for full, at 976 Hz. The PWM runs in the timer, so the speed holds while the script does other work. Duty 0 and 255 turn the timer output off and drive the pin low or high.

This example is for a fan only. A heater needs a check of its temperature and a guard against a thermal runaway, which this example does not have.

## Build and upload

```sh
ztcl build
ztcl firmware
```

## What you see

The fan is off for 1 s, starts at full speed, then runs at 64, 128, 192, and 255, 1 s each, and stays at 96. The serial port shows each step.
