<!-- area: Core -->
- **`regexp` and `regsub` need the whole name of an option** (#2599), as in Tcl. Only a prefix of `-nocase` of `regexp`, such as `-noc`, is still valid, because the compiled `regexp` of Tcl accepts it.
