# References for the Are We Fast Yet programs

The tasks `awfy_*` of `bench/compare/` are ports of the programs of the Are We Fast Yet suite to Tcl.

## Are We Fast Yet

Stefan Marr, Benoit Daloze, and Hanspeter Mössenböck, "Cross-Language Compiler Benchmarking: Are We Fast Yet?", DLS 2016, and the programs of the suite. https://github.com/smarr/are-we-fast-yet

**License:** MIT. Copyright (c) the authors of the suite.

**How ztcl uses it:** each file `bench/compare/tcl/awfy_*.tcl` is a port of one program of the suite: Bounce, CD, DeltaBlue, Havlak, Json, List, Mandelbrot, NBody, Permute, Queens, Richards, Sieve, Storage, and Towers. A port follows the algorithm, the classes, and the check of the result of the JavaScript version, written as idiomatic Tcl 8.6 with TclOO. The Json port has the input text of the suite (the RAP JSON).
