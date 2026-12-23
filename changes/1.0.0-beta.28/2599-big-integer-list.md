<!-- area: Core -->
- **`binary format` with an integer field, and `lsort -integer` at the level 8.6, read a number of more than 64 bits that is a list of one element or a byte array** (#2599), such as `binary format w [list 18446744073709551610]`. Before, a build with safety checks stopped, and the program of 1.0.0-beta.27 gave an error for this example.
