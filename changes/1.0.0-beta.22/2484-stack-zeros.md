- **The memory count of a script no longer depends on what the thread ran before.** An outermost script writes zeros on the native stack below its base, so an old word of an earlier script is no longer a pointer for the collector (#2484).
<!-- area: Core -->
