- **`zig build tclos` builds a Tcl OS image for the Raspberry Pi Zero 2 W** (#2440): `kernel8.img` and `config.txt` boot the board with no operating system and run the script of `-Dtclos-script`, with the output of `puts` on the UART of GPIO 14 and 15. This is the first step of the plan in `docs/dev/tclos-plan.md`.
<!-- area: Platforms -->
