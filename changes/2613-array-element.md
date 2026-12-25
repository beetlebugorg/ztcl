<!-- area: Fixes -->
- **An array keeps no element without a value when the memory ends** (#2613): when the copy of the name of a new element failed, the element stayed in the array, or in `env`, and the next look at the array read a value that was never set.
