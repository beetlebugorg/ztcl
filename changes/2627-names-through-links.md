<!-- area: Fixes -->
- **Fix the memory of a name that `unset` removes through `upvar` or `global`** (#2627). A program that makes a new variable for each request, such as the token of the `http` package, kept 120 to 240 bytes for each one.
