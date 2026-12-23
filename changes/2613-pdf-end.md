<!-- area: Fixes -->
- **`ztcl::pdf end` with no memory left gives an error** (#2613). The program stopped with a panic, so a script could end its host. After the error the group is still open, and `end` works again when there is memory.
