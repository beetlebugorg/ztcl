<!-- area: Core -->
- **A class such as `\d` or `[:digit:]` in a bracket cannot start a range** (#2599): `{[\d-z]}` is an error, as in Tcl. It matched `-` and `z`.
