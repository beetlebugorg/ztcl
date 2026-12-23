<!-- area: Core -->
- **`regexp` leaves the group of an alternative that did not match empty** (#2599): `regexp -inline {(a|b)*|.*} abc` gives `abc {}`. It gave `abc b`.
