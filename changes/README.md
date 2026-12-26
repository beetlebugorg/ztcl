# Changes

Each pull request writes its entry of the changelog as a new file in this
folder, not in `CHANGELOG.md`. Two pull requests never change the same
file, so their entries never conflict.

- Name the file `NUMBER-WORDS.md`: the issue number and a few words, such
  as `1562-typeset-tables.md`.
- Write one list item in the form of `CHANGELOG.md`: a bold start, the
  issue in parentheses, then the change.
- Add a line `<!-- area: NAME -->` to put the entry in the area NAME of the
  website. The line is invisible in Markdown. Without it, the first
  `ztcl::NAME` in the bold start gives Modules, then keywords give Docs, Compatibility, JIT, Web, Platforms, or Tools, else Core.
- An entry about the work of the project and not about ztcl, such as a
  tool of the lander or the list of vouched people, gets a line
  `<!-- notes: no -->`. The tool and the website leave it out, and a
  release moves its file with the others.
- A pull request with no change for users has no file.

`zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl` shows the entries in order. At a release,
`zig-out/bin/ztcl --allow file,channels --tclsh tools/docs/changelog.tcl --release VERSION` copies them into the
section "Unreleased" of `CHANGELOG.md`, and moves the files into the
folder of the tag, such as `changes/1.0.0-beta.13/`. The commit of the
version has this move, so the entries of each release stay together. The page Changelog
of the website shows them under "Unreleased" before that.
