- **`lappend` with more than one value or with `{*}`, and `lappend` in a `switch` arm, keep a list that the variable owns** (#2487): the next `lreplace` or `lset` of the list changes it in place with no copy. The forth benchmark with the JIT off runs 16% fewer instructions.
<!-- area: Core -->
