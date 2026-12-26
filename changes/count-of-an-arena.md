- **Make the memory count the same at each address.** A small block could grow in place when the next bytes were free, and took a larger new block when they were not. So a program near its memory limit could stop one step later with the JIT than without it. It showed on ARM Linux.
<!-- area: Fixes -->
