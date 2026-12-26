<!-- area: Embedding -->
- **A child with a heap of its own is safe in each call between it and its parent** (#2569). With `ztcl_set_child_heap(h, 1)`, a collection in the middle of such a call could free values that a command of the caller still used, for example a `lsort -command` whose procedure called the child. A program that uses this function should update, on each system.
