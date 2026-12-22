<!-- area: Compatibility -->
- **An object of TclOO that ends in one of its own methods is gone for the rest of the call** (#2599): `self` gives an empty name, `self class` gives no class that ended, and a second `destroy` or `rename` in a destructor ends the object at once, so `my` is not there after it.
