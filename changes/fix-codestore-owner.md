- **A run of safe.test no longer crashes in the collector.** A use of the shared code store kept the owner of a deleted child after the heap freed that owner; it now moves to the nearest live owner, as the pages of the child do.
<!-- area: Core -->
