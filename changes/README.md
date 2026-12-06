# Changes

Each pull request writes its entry of the changelog as a new file in this
folder, not in `CHANGELOG.md`. Two pull requests never change the same
file, so their entries never conflict.

- Name the file `NUMBER-WORDS.md`: the issue number and a few words, such
  as `1562-typeset-tables.md`.
- Write one list item in the form of `CHANGELOG.md`: a bold start, the
  issue in parentheses, then the change.
- A pull request with no change for users has no file.

`zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl` shows the entries in order. At a release,
`zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl --release` moves them into the section
"Unreleased" of `CHANGELOG.md` and deletes the files. The page Changelog
of the website shows them under "Unreleased" before that.
