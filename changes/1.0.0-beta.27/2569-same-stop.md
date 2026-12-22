- **A child with a heap of its own stops at the same step with the JIT and without it.** Its limit of `interp limit memory` counted other memory too, such as the machine code of the JIT and the tables of the compiler, so the JIT could change the step at which the child stopped. The limit now counts the pages of the heap, as it does for a child on the heap of its parent.
<!-- area: Core -->
