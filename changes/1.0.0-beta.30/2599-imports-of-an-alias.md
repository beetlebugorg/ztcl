<!-- area: Compatibility -->
- **Fix an alias whose imports stayed after its end** (#2599): `interp alias {} NAME {}` takes the imports of the command away too. An alias in a namespace that is missing makes the namespace, as in Tcl.
