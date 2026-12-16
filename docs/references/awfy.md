# References for the Are We Fast Yet programs

The tasks `awfy_*` of `bench/compare/` are ports of the programs of the Are We Fast Yet suite to Tcl.

## Are We Fast Yet

Stefan Marr, Benoit Daloze, and Hanspeter Mössenböck, "Cross-Language Compiler Benchmarking: Are We Fast Yet?", Proceedings of the 12th Symposium on Dynamic Languages (DLS 2016), ACM, 2016. https://doi.org/10.1145/2989225.2989232. The programs are at https://github.com/smarr/are-we-fast-yet.

**License:** the repository of the suite has no single license. Each program has its own, and the table gives them. The texts are in `licenses/`.

| Program | Origin | License | Copyright |
|---|---|---|---|
| Bounce, List, Permute, Queens, Sieve, Storage, Towers | Based on the SOM class library | MIT, `licenses/awfy-MIT.txt` | (c) 2001-2016, see AUTHORS.md of the suite |
| CD, Havlak | Stefan Marr | MIT, `licenses/awfy-MIT.txt` | (c) 2001-2016 Stefan Marr |
| Json | Stefan Marr | MIT, `licenses/awfy-MIT.txt` | (c) 2015 Stefan Marr |
| Mandelbrot | The Computer Language Benchmarks Game, changed on the SOM version | Revised BSD, `licenses/awfy-benchmarks-game-BSD.txt` | (C) 2004-2013 Brent Fulgham |
| NBody | `nbody.java` of the Computer Language Benchmarks Game, adapted on the SOM version | Revised BSD, `licenses/awfy-benchmarks-game-BSD.txt` | 2008-2012 Isaac Gouy |
| DeltaBlue, Richards | Mario Wolczko's Java and Smalltalk versions | The terms of Mario Wolczko, `licenses/awfy-wolczko.txt` | Mario Wolczko |

**How ztcl uses it:** each file `bench/compare/tcl/awfy_*.tcl` is a port of one program of the suite: Bounce, CD, DeltaBlue, Havlak, Json, List, Mandelbrot, NBody, Permute, Queens, Richards, Sieve, Storage, and Towers. A port follows the algorithm, the classes, and the check of the result of the JavaScript version, written as idiomatic Tcl 8.6 with TclOO. The Json port has the input text of the suite (the RAP JSON).
