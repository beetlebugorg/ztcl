<!-- area: Fixes -->
- **A definition command of your own finds its class** (#2633). `info level -1` in a procedure of `oo::define` gives the call of `oo::define` with the class, as in tclsh, and `oo::define C self` runs such a procedure of `oo::objdefine`. `oo::meta` of tcllib needs the first.
