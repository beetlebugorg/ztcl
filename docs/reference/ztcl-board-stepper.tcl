# The command reference: ztcl::board::stepper. The format is in
# docs/dev/reference-format.md.

command ztcl::board::stepper {
    area ztcl
    since 1.0.0-beta.20
    setup {package require ztcl::avr; ztcl::avr::fake board cr10v3}
    synopsis {ztcl::board::stepper NAME ?-axis AXIS? ?-step PIN -dir PIN -enable PIN? ?-invert-dir 0|1? ?-speed STEPS/S? ?-accel STEPS/S2? ?-idle-off MS?}
    summary {Makes the command NAME for a stepper driver.}
    description {
        The command works as the command of a Tk widget does, and it goes at the top level. The motor runs in the background: the timer of the board, 20,000 times a second, steps each motor with a speed-up, a top speed, and a slow-down, while the script goes on. A new target in the middle of a move bends the move, with no stop.

        The driver needs `-axis`, or `-step` and `-dir`. Each call of the new command takes 1 ms of the clock of the fake board, so a loop that waits on `busy` ends.
    }
    returns {NAME.}
    page modules/avr/
    example {ztcl::board::stepper y -axis y -speed 8000 -accel 40000; y moveto 100; while {[y busy]} {}; y position} 100
    error {ztcl::board::stepper s} {stepper s needs -axis, or -step and -dir} NONE
    error {ztcl::board::stepper s -axis} {usage: ztcl::board::stepper NAME ?-axis NAME? ?-step PIN -dir PIN -enable PIN? ?-invert-dir 0|1? ?-speed STEPS/S? ?-accel STEPS/S2? ?-idle-off MS?} NONE
    error {ztcl::board::stepper s -color red} {bad option "-color": must be -axis, -step, -dir, -enable, -invert-dir, -speed, -accel, -idle-off} NONE
    option -axis {
        type {axis name}
        value AXIS
        summary {Takes the pins of an axis of the board.}
        description {The axes are a fact of the board, such as `x`, `y`, `z`, and `e` on `cr10v3`: the step, dir, and enable pins, and whether the dir is inverted. The pins of the axis are free for the stepper with no `claim`. `ztcl::avr::board` lists the axes.}
        example {ztcl::board::stepper s -axis x} s
        error {ztcl::board::stepper s -axis q} {cr10v3 has no axis "q"; the axes are: x y z e} NONE
    }
    option -step {
        type pin
        value PIN
        summary {The step pin of the driver.}
        description {It goes with `-dir`, in place of `-axis` or over its pin.}
        example {ztcl::board::stepper s -step 40 -dir 41} s
        error {ztcl::board::stepper s -step 40} {stepper s needs -axis, or -step and -dir} NONE
    }
    option -dir {
        type pin
        value PIN
        summary {The dir pin of the driver.}
        description {It goes with `-step`, in place of `-axis` or over its pin.}
        example {ztcl::board::stepper s -step 40 -dir 41} s
        error {ztcl::board::stepper s -dir 41} {stepper s needs -axis, or -step and -dir} NONE
    }
    option -enable {
        type pin
        value PIN
        summary {The enable pin of the driver.}
        description {The enable is active low.}
        example {ztcl::board::stepper s -step 40 -dir 41 -enable 42} s
        noerrors {The pin is not checked at the call.}
    }
    option -invert-dir {
        type boolean
        value 0|1
        summary {Turns the motor the other way when it is 1.}
        description {It changes the level of the dir pin for a move.}
        example {ztcl::board::stepper s -axis x -invert-dir 1} s
        noerrors {The value is not checked at the call.}
    }
    option -speed {
        type integer
        value STEPS/S
        default 1000
        summary {The top speed, in steps for each second.}
        description {The value is 1 to 10000.}
        example {ztcl::board::stepper s -axis x -speed 8000} s
        error {ztcl::board::stepper s -axis x -speed 0} {-speed of s: 0 is outside 1 to 10000} NONE
    }
    option -accel {
        type integer
        value STEPS/S2
        default 4000
        summary {The speed-up and the slow-down, in steps for each second squared.}
        description {The value is 24 to 10000000.}
        example {ztcl::board::stepper s -axis x -accel 40000} s
        error {ztcl::board::stepper s -axis x -accel 1} {-accel of s: 1 is outside 24 to 10000000} NONE
    }
    option -idle-off {
        type integer
        value MS
        default 0
        summary {Turns the driver off after the last step.}
        description {The driver turns off MS ms after the last step. With 0 it stays on.}
        example {ztcl::board::stepper s -axis x -idle-off 2000} s
        noerrors {The value is not checked at the call.}
    }
    subcommand moveto {
        synopsis {NAME moveto POS}
        summary {Sets the target to POS.}
        description {POS is in steps. The call returns at once, and the motor goes on in the background.}
        returns {An empty string.}
        example {ztcl::board::stepper m -axis y; m moveto 100; m target} 100
        error {m moveto} {usage: m moveto POS} NONE
    }
    subcommand move {
        synopsis {NAME move STEPS}
        summary {Moves the target by STEPS.}
        description {STEPS can be negative. The call returns at once.}
        returns {An empty string.}
        example {ztcl::board::stepper m -axis y; m move 50; m move -20; m target} 30
        error {m move} {usage: m move STEPS} NONE
    }
    subcommand position {
        synopsis {NAME position}
        summary {Gives the place of the motor now.}
        description {The place is in steps from the last `zero`.}
        returns {The place, an integer.}
        example {ztcl::board::stepper m -axis y; m moveto 100; while {[m busy]} {}; m position} 100
        noerrors {The method takes no argument. The fake board does not check an extra word.}
    }
    subcommand target {
        synopsis {NAME target}
        summary {Gives the target of the motor.}
        description {The target is the place that the motor goes to.}
        returns {The target, an integer.}
        example {ztcl::board::stepper m -axis y; m moveto 7; m target} 7
        noerrors {The method takes no argument. The fake board does not check an extra word.}
    }
    subcommand busy {
        synopsis {NAME busy}
        summary {Tells whether the motor moves or is not at its target.}
        description {Use it in a loop to wait for the end of a move.}
        returns {1 while the motor moves, else 0.}
        example {ztcl::board::stepper m -axis y; m moveto 100; m busy} 1
        example {ztcl::board::stepper m -axis y; m busy} 0
        noerrors {The method takes no argument. The fake board does not check an extra word.}
    }
    subcommand stop {
        synopsis {NAME stop}
        summary {Slows down to a stop.}
        description {The target becomes the place where the slow-down ends. A motor at rest gets its place as the target.}
        returns {An empty string.}
        example {ztcl::board::stepper m -axis y; m moveto 100; m stop; m target} 0
        noerrors {The method takes no argument. The fake board does not check an extra word.}
    }
    subcommand zero {
        synopsis {NAME zero}
        summary {Makes the place of now 0.}
        description {The motor is at rest at once, and the target is 0.}
        returns {An empty string.}
        example {ztcl::board::stepper m -axis y; m moveto 100; m zero; m busy} 0
        noerrors {The method takes no argument. The fake board does not check an extra word.}
    }
}
