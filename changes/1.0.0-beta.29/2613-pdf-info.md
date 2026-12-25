<!-- area: Fixes -->
- **`ztcl::pdf info` keeps the old text when there is no memory for the new one** (#2613). The document kept a pointer to freed memory, and the program could stop at `ztcl::pdf delete`.
