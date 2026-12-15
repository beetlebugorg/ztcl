- **A time limit of a child ends a wait:** `after MS`, `vwait`, and `update` in a child with `interp limit time` stop at the limit, run its callback, and fail with `time limit exceeded` (`after`) or `limit exceeded` (`vwait`, `update`), as in Tcl. A child that a parent deletes while it runs keeps its own children until it ends.
<!-- area: Compatibility -->
