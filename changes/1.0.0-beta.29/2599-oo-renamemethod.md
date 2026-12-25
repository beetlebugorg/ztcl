<!-- area: Compatibility -->
- **`deletemethod` and `renamemethod` of TclOO work on the entry of an `export`** (#2599): the entry of a name with no method can be deleted and renamed, and it stops a rename to its name. A method keeps its export state in a rename, and a rename to the same name is the error `cannot rename method to itself`.
