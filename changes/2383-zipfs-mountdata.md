- **A script unmounts its zipfs mountdata, and a UNC path is no mount point** (#2383): `zipfs unmount` of a mount of `zipfs mountdata` works, as in Tcl 9.1. Before, it gave "is a mount of the program". `zipfs mount` and `zipfs mountdata` at a path that starts with `//`, such as `//unc/share/foo`, fail with `Invalid mount path`.
<!-- area: Language -->
