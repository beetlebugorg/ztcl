# Generators

Generators of tables in `src/` from standards and outside data. The output of each generator is in the repository. Run a generator again only when its input changes, and commit its output with the change. The inputs are not in the repository, except where a section says so.

## ensembles.tcl

Writes `src/builtinens_table.zig`: the built-in ensembles of Tcl 8.6 and 9.1, as tclsh gives them (ztcl#1492). It runs itself with `-dump` in each tclsh.

```sh
tclsh9.1 tools/gen/ensembles.tcl TCLSH86 TCLSH91 > src/builtinens_table.zig
```

Not run here: it needs tclsh 9.1.

## ucd-case.tcl

Writes `src/ucd_case.zig`, the simple case maps and the case classes of `src/ucd.zig`, from `UnicodeData.txt` of the Unicode Character Database.

```sh
zig-out/bin/ztcl --allow file,channels tools/gen/ucd-case.tcl UnicodeData.txt 17.0.0 src/ucd_case.zig
zig fmt src/ucd_case.zig
```

Not run here: it needs `UnicodeData.txt`. `tools/suite/case-check.tcl` checks the result against tclsh.

## ucd-norm.tcl

Writes `src/ucd_norm.zig`, the data of the normal forms of the command `unicode` (`src/unorm.zig`), from `UnicodeData.txt` and `CompositionExclusions.txt` of the Unicode Character Database. The package uucode of `build.zig.zon` has both files in its folder `ucd/`.

```sh
zig-out/bin/ztcl --allow file,channels tools/gen/ucd-norm.tcl UnicodeData.txt CompositionExclusions.txt 18.0.0 src/ucd_norm.zig
zig fmt src/ucd_norm.zig
```

The suite file `unicodeNormalize.test` of Tcl 9.1 checks the result against `NormalizationTest.txt`.

## text-gen.tcl

Writes `src/text/tables.zig`, the break and width tables of `ztcl::text`, from the files of the Unicode Character Database.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/text-gen.tcl UCD_DIR | zig fmt --stdin > src/text/tables.zig
```

Not run here: it needs the files of the UCD. The top of the tool lists them.

## bidi-gen.tcl

Writes `src/text/bidi_tables.zig`, the Bidi_Class of each code point, the paired brackets, and the mirrored glyphs of the bidirectional algorithm of `ztcl::text` (UAX #9, `src/text/bidi.zig`), from the files of the Unicode Character Database.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/bidi-gen.tcl UCD_DIR | zig fmt --stdin > src/text/bidi_tables.zig
```

Not run here: it needs the files of the UCD. The top of the tool lists them. `src/text/bidi_tests.zig` runs BidiTest.txt and BidiCharacterTest.txt of the same version, which `src/testdata/unicode/` keeps compressed with xz.

## hpack-tables.tcl

Makes `src/h2/hpack_tables.zig` from the text of RFC 7541: the static table, the Huffman code, and the examples of appendix C.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/hpack-tables.tcl rfc7541.txt > src/h2/hpack_tables.zig
```

Not run here: it needs the text of the RFC.

## rfc8448-vectors.tcl

Makes `src/tls/testdata/rfc8448.txt`, the TLS 1.3 traces of RFC 8448, as one line for each step and each value.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/rfc8448-vectors.tcl rfc8448.txt > src/tls/testdata/rfc8448.txt
```

Not run here: it needs the text of the RFC (https://www.rfc-editor.org/rfc/rfc8448.txt).

## markdown-entities.tcl

Writes `src/markdown/entities.zig` from the entity list of the HTML standard (https://html.spec.whatwg.org/entities.json).

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/markdown-entities.tcl ENTITIES.JSON > src/markdown/entities.zig
```

Not run here: it needs `entities.json`.

## json-walk-wasm.tcl

Makes `src/json/walk_wasm.zig` from `src/json/walk.zig`: the same file without the `align(hot_align)` of each function. Run it after each change to `walk.zig`. A unit test checks the copy.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/json-walk-wasm.tcl
```

It has no output. With no change to `walk.zig`, `git status` shows no change.

## cloud-models.tcl and cloud-models/

Reads the published API models of one service (`service-2.json`, `paginators-1.json`, and `waiters-2.json` of botocore) and writes the table of that service in the format of [docs/dev/cloud-table.md](../../docs/dev/cloud-table.md). `cloud-models/fixture/` has a small model of ec2 and its table, for `tests/cloud-models.tcl`. `cloud-models/SOURCES` lists the model files of the tables in `src/cloud/models/`, which `tools/fetch/fetch-cloud-models.tcl` downloads.

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/cloud-models.tcl FOLDER SERVICE > OUT.tbl
```

The start of the output for the fixture (`tools/gen/cloud-models/fixture ec2`):

```text
ztcl-cloud-table 1
provider aws
service ec2 protocol=ec2 version=2016-11-15 prefix=ec2 sign=v4 signname=ec2 target=- json=- xmlns=http://ec2.amazonaws.com/doc/2016-11-15
op DescribeInstances POST / in=DescribeInstancesRequest out=DescribeInstancesResult wrap=-
op TerminateInstances POST / in=TerminateInstancesRequest out=TerminateInstancesResult wrap=-
```

## encpack.zig

Packs the `.enc` files of a folder into the encoding tables of the build (`src/encdata.zig`).

```sh
zig build encpack -- DIR VERSION OUT
```

Not run here: DIR is `library/encoding` of the Tcl source at a `core-` tag (`tools/fetch/fetch-tcl.tcl`).

## tzpack.zig

Packs a folder of TZif files of `zic` into the zone data of the build. `tools/fetch/tzdata-update.tcl` runs it. The same folder gives the same bytes.

```sh
zig build tzpack -- DIR VERSION OUT
```

Not run here: `tzdata-update.tcl` makes the input folder.

## pdf-fonts.tcl

Writes `src/pdf/fontdata.zig`, the font data of the PDF reader: the Adobe Glyph List, StandardEncoding, and the widths and metrics of the 14 standard fonts (docs/references/pdf.md).

```sh
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/pdf-fonts.tcl DIR > src/pdf/fontdata.zig
zig fmt src/pdf/fontdata.zig
```

DIR has `glyphlist.txt` and `zapfdingbats.txt` of https://github.com/adobe-type-tools/agl-aglfn, and the 14 Core AFM files of Adobe, such as `Helvetica.afm`.
