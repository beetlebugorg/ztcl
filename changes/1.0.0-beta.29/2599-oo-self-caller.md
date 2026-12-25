<!-- area: Compatibility -->
- **`self caller` gives the method that made the call** (#2599): with a proc, a lambda, a forward from outside, or `next` between, it is the error `caller is not an object`, as in Tcl. `self` in a proc that a method runs with `uplevel #0` is an error, and gave the object of the method.
