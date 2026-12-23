<!-- area: Core -->
- **A trace of an element that unsets another element of the array keeps the value** (#2599). Before, the read of `a(x)` failed, and `lappend a(x) 1` gave the empty string.
