<!-- area: Tools -->
- **Each unit test of `src/` runs, and a check finds one that does not** (#2588): `zig build test` runs the tests of 16 more files, such as the HTML parser, stage 1 of the JSON parser, and the annotations of `ztcl::pdf`. The check `dead-tests` fails for a file that no test program reaches.
- **A build with no vector unit gives the same JSON error as each other build** (#2588): a text with two faults in the same 64 bytes gave `bad escape` in place of `invalid UTF-8` or of the message for a control byte.
- **`ztcl --help` has a line for `--seed N`** (#2588): the flag starts `rand()` from an integer, for the same numbers in each run.
