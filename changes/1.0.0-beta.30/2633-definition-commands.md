<!-- area: Fixes -->
- **Fix `info level -1` in a definition command of your own** (#2633). `info level -1` in a procedure of `oo::define` gives the call of `oo::define` with the class, as in tclsh, and `oo::define C self` runs such a procedure of `oo::objdefine`. `oo::meta` of tcllib needs the first.
