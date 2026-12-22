<!-- area: Core -->
- **A bound of a basic regular expression can leave out its first number** (#2599): `{(?b)a\{,2\}}` matches up to two `a`. It was an error.
