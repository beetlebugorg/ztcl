<!-- area: Tools -->
- **A wrong name after `--allow` gives the right one.** `ztcl --allow files` prints the nearest name, six common capabilities, and the list of all of them. A word such as `network`, `fs`, or `all` gets its own hint. `ztcl --deny`, `ztcl run`, and `ztcl build` do the same. A script file that is not there gives "no such file or directory" in place of `FileNotFound`.
