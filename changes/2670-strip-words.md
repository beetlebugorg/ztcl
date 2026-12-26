<!-- area: Fixes -->
- **Keep a part of a stripped program that a script names with a variable** (#2670): `set opt -regexp; lsearch $opt ...` and `eval package require json` worked in a full program and failed after `ztcl build --strip`.
