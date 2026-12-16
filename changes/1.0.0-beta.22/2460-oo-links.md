- **A method reads an object variable again after an unset and a set.** The unset removed the global entry of the variable, and the cache of the object kept the old cell, so the method said `can't read "x"` (#2460).
<!-- area: Core -->
