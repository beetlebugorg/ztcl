<!-- area: Fixes -->
- **A `yield` inside a `try` leaves no nested body behind** (ztcl#2681): a loop that waited for some 1,250 such coroutines failed with "too many nested compilations", though nothing was nested.
