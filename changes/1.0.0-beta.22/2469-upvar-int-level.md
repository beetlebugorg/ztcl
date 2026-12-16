- **Read an integer level of `upvar` and `uplevel` with no string.** A level such as the literal `1` of `upvar 1 $name v` is an integer value, and each call made its string form "1" in the heap. Now a level in range needs no string (ztcl#2469).
<!-- area: Core -->
