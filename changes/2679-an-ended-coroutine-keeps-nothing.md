<!-- area: Fixes -->
- **Free the values of a coroutine that ended when it made a global variable.** A global variable that a coroutine made could keep old values of the calls of that coroutine, for as long as the variable was there. `http::geturl` makes such a variable, so each request in a coroutine of its own kept some 2,600 bytes (#2679).
