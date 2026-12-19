- **The Tcl OS image has `clock` and the event loop** (#2440): `after`, `vwait`, and `update` run on the generic timer of the Cortex-A53, and the heap uses the RAM that the firmware reports. The board has no clock with a battery, so `clock seconds` starts at 0 at the boot.
<!-- area: Platforms -->
