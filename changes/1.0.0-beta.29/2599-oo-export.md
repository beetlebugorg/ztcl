<!-- area: Compatibility -->
- **`export` and `unexport` act on the methods of TclOO that Tcl gives them** (#2599): an `unexport` in a mixin does not hide the method of the class, and an `export` in a mixin does not show it. A call of the object leaves out each method that its class does not export, so `next` does not reach one.
