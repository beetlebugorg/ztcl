<!-- area: Embedding -->
- **`Tcl_EvalObjv` keeps a string that looks like a number** (ztk#2515): a string word such as `"3"` became an int, so `cget` in tkinter gave `3` for `"3"`. It stays a string now, as in Tcl.
