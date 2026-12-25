<!-- area: Core -->
- **`array unset` with a pattern on an array with an unset trace** (#2599): the time grew with the square of the count of elements. 16,000 elements took 60 seconds in a debug build. It now grows with the count.
