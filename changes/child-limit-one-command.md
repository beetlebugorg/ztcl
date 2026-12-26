- **Fix the memory limit of a child inside one command.** One large `join` in a child with `interp limit PATH memory` could end the whole program. A command now stops at twice the limit of the child, and the parent goes on. A script close to its limit may need a higher one (#2678).
<!-- area: Fixes -->
