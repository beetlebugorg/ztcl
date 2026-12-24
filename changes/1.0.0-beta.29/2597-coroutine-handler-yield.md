<!-- area: Core -->
- **`yield` in a channel handler** (#2597): a `yield` in a method of a `chan create` or `chan push` handler could end the read or write in the middle. It now gives the error `cannot yield: C stack busy`, as in Tcl.
