<!-- area: Tools -->
- **Library packages in a stripped program (#1390):** the text of `http`, `opt`, `safe`, and the other packages that need `socket` or `interp` is not in a build without that feature. `ztcl build --strip` keeps the feature when a script has a `package require` of the package.
