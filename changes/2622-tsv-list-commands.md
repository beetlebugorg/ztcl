<!-- area: Fixes -->
- **`tsv::lindex`, `lrange`, `lsearch`, `linsert`, `lreplace`, and `lset` no longer run a procedure of your script** (#2622). When a program had a procedure with the name of a list command, it ran in place of that command, and the other threads waited for the array until it ended.
