- **Tier 2 reads a list argument with no call in each pass** (#2446): the list form of a variable that `lindex` and `llength` read in a loop is a check after the first pass, not a call.
<!-- area: JIT -->
