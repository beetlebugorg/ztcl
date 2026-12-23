<!-- area: Fixes -->
- **A call that finds no memory for its frame leaves the recursion depth as it was** (#2613). In a script at its memory limit, the depth stayed one too high after an unset trace of a local failed in this way, so a later deep recursion ended one level too early. A build with safety checks stopped with an assert at the next `catch`.
