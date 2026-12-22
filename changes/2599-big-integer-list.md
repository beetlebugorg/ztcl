<!-- area: Core -->
- **Fixed: `binary format` with an integer field, and `lsort -integer` at the level 8.6, stopped the program** for a number of more than 64 bits that is a list of one element or a byte array, such as `binary format w [list 18446744073709551610]` (#2599).
