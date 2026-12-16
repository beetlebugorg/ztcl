- **`lset` stays in place after a link to an array element ends** (#2459): an `upvar` to an array element turned off the writes in place for the rest of the interpreter, so each `lset` after a read of the same list copied the whole list. The writes in place come back when the procedure that made the link returns.
<!-- area: Core -->
