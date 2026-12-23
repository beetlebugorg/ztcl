<!-- area: Core -->
- **A group with the count `{0}` is unset in `regexp`** (#2599): `regexp -indices {x(){0}y} xy` gives `-1 -1` for the group. It gave `1 0`.
