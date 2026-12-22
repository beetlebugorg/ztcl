- **A `read` of a directory no longer asks for gigabytes of memory.** Some file systems give a directory a length near 2^63, and `read` reserved a buffer for it. With a memory limit, the script got an error of the memory in place of `is a directory`. A length above 1 GiB now reserves nothing, and the buffer grows with the bytes that come (#2570).
<!-- area: Core -->
