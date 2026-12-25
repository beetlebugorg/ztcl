<!-- area: Fixes -->
- **An unset through `upvar` or `global` keeps no memory for the name** (#2627). A program that makes a new variable for each request, such as the token of the `http` package, kept 120 to 240 bytes for each one.
