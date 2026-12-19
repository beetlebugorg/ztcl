- **`switch` with 4 or more exact patterns finds its arm from a table** (#2487): the interpreter compares the string with only the pattern that can match, not with each pattern in turn. The forth benchmark with the JIT off runs 3.9% fewer instructions.
<!-- area: Core -->
