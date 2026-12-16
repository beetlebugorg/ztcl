- **The JIT checks a run of commands one time** (#2470): tier 1 on x86-64 tests the epoch, the compute units, and the memory limit one time for each straight run of simple commands, in place of one time for each command. A limit still stops the script at the same command, with the same units and the same memory count.
<!-- area: JIT -->
