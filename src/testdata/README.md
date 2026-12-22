# Test data

Files that the unit tests of `src/` embed with `@embedFile`. They come from outside programs and standards, so the tests compare ztcl with something that ztcl did not make.

| Folder | What it has | Used by |
|---|---|---|
| `unicode/` | The official test files of Unicode for the breaks of clusters, words, and sentences, and for right-to-left text | `../text/tests.zig` and `../text/bidi_tests.zig` |
| `zip/` | Small archives from Python, Info-ZIP, and 7-Zip | `../zipread.zig`, `../vfs_tests.zig`, and `../thread_tests.zig` |

## What to watch out for

- The Unicode files belong to the same Unicode release as the tables of `src/text/`. Change them together.
- The two bidi files are compressed with xz, and the test decompresses them.
- Do not write the archives again with another tool. Each one shows how its own tool writes a zip.
- Test data for one area goes in the folder of that area, as in `src/tls/testdata/`.

Run the tests with `zig build test`. [Sources of the text module](../../docs/references/text.md) has the origin of the Unicode files.
