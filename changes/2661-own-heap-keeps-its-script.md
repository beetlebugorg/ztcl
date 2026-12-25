<!-- area: Platforms -->
- **A child with a heap of its own keeps its script on Windows (#2661).** A child over its memory limit collects before it runs, and on Windows x86-64 that collection freed the script of `interp eval`, which then crashed. The script stays pinned while the child runs.
