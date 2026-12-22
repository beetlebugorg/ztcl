<!-- area: JIT -->
- **`abs(0)` allocates no memory** (#2599). The interpreter and the first tier made the text of the 0, and the second tier did not, so a memory limit could stop one and not the other.
