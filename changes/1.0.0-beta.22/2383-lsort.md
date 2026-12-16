<!-- area: Core -->
- **`lsort` follows Tcl 9.1 in three places** (#2383): `-nocase` folds the case of each Unicode letter, not only ASCII; a missing element of `-index end-N` is named as written; and an error of a `-command` proc adds the compare command to `errorInfo`.
