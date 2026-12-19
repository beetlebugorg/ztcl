<!-- area: JIT -->
- **A method call skips the lookup of a private method when the class or the object of the running method has none.** Each object and class now records whether a private method was ever defined on it. In the AWFY benchmarks, `richards` runs 13.5 % fewer instructions, `deltablue` 10.2 %, `json` 9.2 %, `havlak` 4.6 %, and `cd` 1.0 %.
