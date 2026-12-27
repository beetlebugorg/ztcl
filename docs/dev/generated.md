# Generated files

A file that a tool makes is not in git (ztcl#2365). A committed copy goes stale, and two agents that change its inputs at the same time make a conflict in it. The build, the docs build, or the release makes each file when it is needed. A check does not compare a file with the output of its tool. A check can run a tool to see that it works.

## Made by the build

| File | Tool | Where |
|---|---|---|
| The command table of the shell (was `src/shell/reference.txt`) | `tools/build/reftable.zig` reads `docs/reference/*.tcl` | The cache. `src/shell/reftable.zig` embeds it as `reference.txt`. `zig build reftable` installs a copy in `zig-out/share/ztcl/`. |
| The WASI 0.3 bindings (was `src/wasi/p3.zig`) | witgen (`tools/wasm/witgen/`) reads `wit/` and `tools/wasm/witgen/needed.txt` | The cache, as the module `wasi_p3`. `zig build witgen` installs a copy in `zig-out/share/ztcl/`. |
| `include/ztcl.h` | bindgen (`tools/bindgen/`) reads the model `src/api/ztcl.zig` | `zig build embed` and `zig build ios` install it in `zig-out/include/`. `zig build bindgen` writes it into the tree. |
| `web/webidl-table.mjs` | `tools/wasm/webidl/` reads `tools/wasm/webidl/idl/` | `zig build webidl` and `zig build wasm-host` write it into `web/`. |

The steps of the build add the generated files to each module of `src/` (`addGenerated` in `build.zig`). A generator reads a folder, and the cache of Zig does not see a new file in a folder, so each generator runs in each build. Each one takes a few milliseconds, and a compile runs again only when the output changes.

## Made by the docs build

`tools/docs/site.tcl` writes these files before Flight Manual builds the site:

| File | Tool |
|---|---|
| `docs/cli.md` | `tools/docs/cli-doc.tcl` from the help texts of the `ztcl` program |
| `docs/modules/wasm-device.md` | `tools/docs/wit-doc.tcl` from `wit/device/` |
| `docs/images/observe/` | `ztcl top --shots` |
| The sizes of `ztcl.wasm` and of the `ztcl` program on the front page of the site | `tools/docs/sizes.tcl zig-out/lib zig-out/fm/sizes.json PROGRAM`. The plugin of the site puts each size in its `<span data-size="FILE gzip">` of `docs/site/index.html`. The number in git shows only when the build has no `sizes.json`. |
| The command tables of the module pages and of `docs/extensions.md` | `tools/refdoc.tcl tables zig-out/fm/tables.json`. The plugin of the site puts each table between its marker lines. |

## Made by the release

`tools/release/docs.tcl` writes the doc pack of `ztcl doc` from `docs/reference/` and `docs/modules/`: a text file for each command, subcommand, and module, and `index.txt` with the names. The release has it as `ztcl-runtime-VERSION-docs.gz`. The check `doc-pack` writes it too.

## Made by a tool on request

`tools/cext/coverage.tcl` prints the coverage table of the stubs tables. The table was in `docs/dev/cext.md`.

## Made by the release

The Go and Rust files of the bindings (`bindings/go/ztcl/ztcl.go`, `bindings/rust/ztcl/src/lib.rs`) and `include/ztcl.h` are not on main. `tools/release/tag.tcl VERSION` runs `zig build bindgen`, adds the files in a commit on top of main, and pushes the tag of that commit. A program that gets the Go module or the Rust crate from the repository reads the tree of the tag. The SDK of a release (`tools/release/runtimes.tcl`) runs `zig build bindgen` too.

## Files that stay in git

| File | Reason |
|---|---|
| `src/ucd.zig`, `src/ucd_case.zig`, `src/ucd_category.zig`, `src/text/tables.zig`, `src/text/bidi_tables.zig` | The input is the Unicode Character Database, which is not in the tree. The tools of `tools/gen/` run in ztcl, so the build cannot run them before it has a `ztcl` program. The files change only with a new release of Unicode. |
| `src/cloud/models/aws/*.tbl` | The input is the API models of botocore, which are not in the tree. The files change only with a new release in `tools/gen/cloud-models/SOURCES`. |
| `src/h2/hpack_tables.zig` | The input is RFC 7541, which is not in the tree. |
| `src/markdown/entities.zig`, `src/html/entity_table.zig` | The input is `entities.json` of WHATWG, which is not in the tree. |
| `src/pdf/fontdata.zig` | The inputs are the AFM files of Adobe and the glyph list, which are not in the tree. |
| `src/builtinens_table.zig` | The input is the output of tclsh 8.6.16 and tclsh 9.1.0, which the build does not have. |
| `src/cext/slots.zig` | The input is the headers of the Tcl source, which are not in the tree. |
| `src/encdata/encodings.bin`, `src/tzdata/zones.bin` | The inputs are the encodings of Tcl and a signed release of tzdata, which are not in the tree. |
| `src/tls/vectors.zig` and the other test vectors of `tools/gen/` | The inputs are RFCs and test suites, which are not in the tree. |
| `src/json/walk_wasm.zig` | It is `src/json/walk.zig` with no `align` on its functions, for the wasm targets. It imports the files beside it, so it must be in `src/json/`. A build step cannot write into the source tree of a package that ztk fetches. A unit test checks the copy. |
| `packaging/libztcl/include/*.h` | Unchanged copies of the public headers of Tcl 8.6.16, which the kit of libztcl installs. |
| `docs/site/ember.css` | `tools/guide/theme.tcl` of ztk writes it. It is the input of the site here. |
| `docs/dev/suite-counts.tsv`, `docs/dev/suite-counts-9.tsv` | The floors of the pass counts of the Tcl suites. The checks compare a run with them. |
| `docs/dev/suite-tests.tsv`, `docs/dev/suite9-tests.tsv`, `docs/dev/suite.md`, `docs/dev/compatibility.md`, `docs/compatibility.md`, `docs/site/compat.json`, the chart of `docs/site/index.html`, and the pass rates of `README.md`, `docs/faq.md`, and `docs/language.md` | The records of the suites and the pages from them. The input is a run of the suites of about one hour, which no build does. |
| `bindings/rust/ztcl/Cargo.lock` | The lock file of Cargo, for the same versions in each build. |

## The floors of the suites

The pass count of each file of the Tcl suites is a floor in `docs/dev/suite-counts.tsv` (Tcl 8.6.16) and `docs/dev/suite-counts-9.tsv` (Tcl 9.1.0). The checks `suite-9.1`, `suite-9.1-all`, and `suite-9.1-jit` fail when a count of Tcl 9.1.0 is under its floor.

- Only the workflow Suite pages (`.github/workflows/suite-pages.yml`) makes the floors, the records, and the pages of the results: `./dev suite pages -run` on Linux, macOS, and Windows, then `./dev suite pages -platforms`. It makes no commit. A person checks its artifact `suite-pages` with `tools/suite/pages-artifact.tcl` and commits the files ([Release process](release.md#steps)). A change does not edit them.
- A floor only goes up. When a count of the run is under its floor, `./dev suite pages` keeps the floor, so the check fails until a change fixes the drop.
- `./dev suite pages -platforms DIR` writes the pages from the runs of several platforms. DIR has one folder for each platform, with the files of its runs and `meta` (the head of `tools/dev/suite/combine.tcl`). A test fails when it fails on one platform or more, and passes when it passes on each platform where it applies. The floors come from the run on `linux-x86_64`, the platform of the checks.
- `./dev suite pages -check` fails when the pages are of an older version than the last release.
- `./dev suite pages -lower` lets a floor go down, for a test that left the suite. Give the reason in the commit.
