<!-- area: Compatibility -->
- **A destructor that ends with `break`, `continue`, or another code reports it as a background error** (#2599) when no call of `destroy` gets the code, as in Tcl. Only an error did.
