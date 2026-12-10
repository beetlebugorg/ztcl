# html5lib-tests

The test data of the HTML parser of `src/html/` (ztcl#2112), as `zig
build html-test` reads it (`tools/test/html5lib.zig`).

- `tokenizer/`: the `.test` files of `tokenizer/` of
  https://github.com/html5lib/html5lib-tests at the commit
  c5495c539ca8a79c3c5107f5f14010bcff9a35d5, with no change. License:
  MIT, in `tokenizer/LICENSE`.
- `tree-construction/`: the `.dat` files of
  `html/syntax/parsing/resources/` of
  https://github.com/web-platform-tests/wpt at the commit
  65785923acdc2f5be7d3dd5ba39e6a732e7fa56f, with no change, and their
  README.md. License: BSD-3-Clause, in `tree-construction/LICENSE.md`.

docs/references/html.md has the sources of the parser.
