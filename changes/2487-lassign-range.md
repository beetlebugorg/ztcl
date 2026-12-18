- **`lassign [lrange LIST A B] NAME ...` with no result makes no list** (#2487): the interpreter writes the items of the range to the names at once. The forth benchmark with the JIT off runs 3.3% fewer instructions.
<!-- area: Core -->
