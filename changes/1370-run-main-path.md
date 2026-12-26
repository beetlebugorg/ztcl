- **`ztcl run` stops at a `main` outside the folder of the project** (#1370). An absolute path, or a path with `..`, is an error, as it is for `files` and `data`, and as in `ztcl test`. Before, `ztcl run` read that file and ran it with no question.
<!-- area: Tools -->
