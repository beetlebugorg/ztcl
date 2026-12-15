- **Small procs run inline in tier 2 loops on arm64 too.** A call of a proc whose body is a few integer operations on its arguments runs in the loop on arm64 as on x86-64 (#2449).
<!-- area: JIT -->
