- **TclOS entropy:** `rng.hostFill` of `src/uk/pi/rng.zig` gives the hardware RNG of the board to `Interp.hosts.random`, for `ztcl::crypto random`. On a board whose RNG gives no word, the command is an error.
<!-- area: crypto -->
