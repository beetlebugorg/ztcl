# PDF: a reader, an editor, a writer, and a viewer

The goal of the owner (2026-12-08, #1988): one of the most complete and robust PDF implementations, with an API that is easy to learn, good enough to build a PDF viewer, a PDF editor, and other PDF apps on. This page has the state today, the design, the Tcl API, the checks, and the plan of tickets. The core is in ztcl (`ztcl::pdf`), and the drawing and the viewer are in ztk.

The specification is ISO 32000-2 (PDF 2.0), with ISO 32000-1 (PDF 1.7) for the older files that most PDFs are. PDF/A is ISO 19005, and PDF/UA is ISO 14289.

## The state today

`ztcl::pdf` (`src/typeset/pdf.zig`, 858 lines, `src/typeset/cmd.zig`) writes a new document only:

| Part | State |
|---|---|
| Pages | `page` with a size. |
| Text | `text` with an embedded TrueType subset as a Type 0 font, Identity-H, and a ToUnicode map. `measure`. |
| Graphics | `rect`, `line`, and `path` of SVG path data with fills, strokes, dashes, opacity, and blend modes; `save`, `restore`, `transform`, and `clip`; linear and radial gradients of `shading` for `path -paint`, transparency groups of `group`, and soft masks of `mask` (P5). No mesh shadings or tiling patterns. |
| Images | PNG (8 bits, with the alpha as a soft mask) and JPEG, with `image` and `place`. |
| Navigation | `link` to a URI or a destination, `dest`, `outline`. |
| Output | `bytes`: PDF 1.7, Flate streams of more than 64 bytes, one cross-reference table, and AES-256 or AES-128 encryption with `-encrypt` (P2). `info` for the document information. |
| Reading | `open` with `-password`, `status`, `pageinfo`, `get`, `stream`, `info`, and `pages` (P1, P2), `extract` and `search` for text (P3), and `display` for the display list of a page: paths, clips, colors, images, and glyphs by code (P7a), with their outlines from the TrueType, CFF, and Type 1 programs (P7b), and shadings of types 1 to 7, shading patterns, and the functions of PDF for shadings and tints (P7c), and tiling patterns, soft masks, and transparency groups as a tree of groups (P7d), and optional content by the default configuration (P7e). The reader is the module `pdf` in `src/pdf/`. |
| Editing | `set`, `new`, `insert`, `remove`, `move`, `pageset`, `info`, `metadata`, and `bytes` of a file of `open`, in full or as an incremental update (P4): `src/pdf/edit.zig` and `src/pdf/write.zig`. The writer of `create` (`src/typeset/pdf.zig`) makes its objects on the same layer, and `src/pdf/write.zig` writes them. The commands that draw draw on a file of `open` through a layer (`pdf.Doc.flushInto`), and a document of `create` takes the form of a file at a command of `open` (#2022). |
| Annotations | `annotations`, `annotate`, `annotset`, and `annotdelete` of a file of `open` (P9a): `src/pdf/annot.zig`, with an appearance stream for each type that it makes. No form fields yet (P9b). |

`ztcl::typeset` writes its books through this writer. ztk has no PDF code. Poppler (`pdftotext`, `pdftoppm`, `pdfinfo`) is on the Pi test host. qpdf, MuPDF, Ghostscript, and veraPDF are not.

## The layers

| Layer | Where | What it has |
|---|---|---|
| 1. Syntax | `src/pdf/` | The lexer, the objects, the parser, the cross-reference tables and streams, the object streams, the repair of a broken file, the filters, the encryption. |
| 2. Document | `src/pdf/` | The catalog, the page tree with inherited attributes, the name and number trees, the resources, the content streams, the fonts, the text, the images, the annotations, the forms, the outline, the structure tree, the metadata, the attachments. |
| 3. Writing | `src/pdf/` | A full write with the objects that the document reaches, and an incremental update that appends the changed objects. Object streams and cross-reference streams. The writer of `src/typeset/pdf.zig` moves onto this layer, and its commands stay the same. |
| 4. Drawing | `src/pdf/` | The interpreter of a content stream to a display list: paths, clips, fills, strokes, glyph outlines, images, shadings, soft masks, blend modes, and transparency groups, in device-free coordinates. No pixels: ztcl has no graphics. |
| 5. Pixels and the viewer | ztk | The display list on the scene of ztk (the path tessellator of the canvas, the paint meshes, the image page), a viewer widget, and a page item of the canvas. |
| Tcl | `src/pdf/cmd.zig` | `ztcl::pdf`. |

Each layer reads only the layers above it in the table. Layers 1 to 4 have no Tcl and no allocation outside the allocator of the document, so the C API and the WebAssembly library can use them.

## Security and robustness

The owner (2026-12-08): the reader must be the most secure PDF reader there is. A PDF file is a common route of attacks on readers, for these reasons:

- Memory errors in readers in C and C++: a use after free of an annotation, a form field, or a cached object that a script or an update frees while a pointer to it stays; a heap overflow from an image size whose product overflows, or from a length in the file that a decoder trusts.
- Formats inside the format: fonts (the bytecode of TrueType hints, the charstrings of Type 1 and CFF), images (JBIG2, JPEG 2000, CCITT, JPEG), and CMaps, each with its own parser. The FORCEDENTRY exploit of 2021 was a bug of a JBIG2 decoder, reached through a PDF file.
- Amplification: a small stream that decodes to gigabytes, a reference that reaches itself, a page tree with a loop, a form XObject that draws itself, and two cross-reference tables that disagree.
- Active content: JavaScript, launch actions, and fetches of URLs.
- Signatures: an incremental update that changes what a signed file shows.

The rules of the design against them:

1. No use after free by design. Each object, each decoded stream, and each cache entry of a document is in the arena of the document, and the arena is freed only by `ztcl::pdf delete` or at the end of the interpreter. No part of the reader frees one object while the document is open. The number of a handle is never used again in an interpreter, so a handle of a deleted document gives an error and never reaches freed memory.
2. The checks of Zig stay on. The reader is the module `pdf` (`src/pdf/pdf.zig`), and `build.zig` builds it and the deflate decoder with the runtime safety checks (bounds, integer overflow, casts) in each build mode. Only the Tcl commands of `src/pdf/cmd.zig` are in the main module. so a missed check is a clean stop and never a write out of bounds. A size from the file is checked in 64 bits before any allocation or multiplication.
3. No active content. The reader runs no JavaScript and follows no action: it reports actions and URLs to the script, which decides.
4. Limits on each amplification: the decoded size, the depth, the count of objects, and the compute units (below).
5. Signatures report the byte range that each signature covers and each change after it (P14).
6. Fuzzing (below) is the test of each rule.

The rules for each parser:

1. A bad file gives an error with the byte offset, or a repaired document. It never crashes, never loops without end, and never reads outside its buffer.
2. Limits: the depth of nested objects (256), the count of objects (8,388,607, the largest object number), the size of a decoded stream (a limit of the document, 1 GB by default), the depth of the page tree, of a form XObject in another, and of a pattern in another (64 each). The total work has limits too, as a file can name one object many times at each level: 1,024 components of a TrueType glyph, 4,096 functions of a load, 1,048,576 steps of a search in a number tree, 65,536 direct nodes of the page tree, and, for the parser, 16 times the size of the file and 4 MiB. The compute limit of the interpreter counts the operators of a content stream.
3. Repair: a file with a bad or missing cross-reference table opens by a scan for `N G obj` and the trailer dictionaries, as most readers do. `ztcl::pdf open` reports that it repaired the file.
4. A fuzz target for the lexer and the parser, the cross-reference reader, each filter, the content stream reader, the CMap reader, and each font program reader, in the form of the fuzz targets of `src/cloud/`: mutations of a set of seed files, a fixed seed in `zig build test`, and long runs (`zig build pdf-fuzz -- --seconds N`) on the test host. A crash that a run finds becomes a test. A ticket of the plan is done only when its fuzz targets ran for an hour with no crash.
5. A test corpus: generated files for each feature, files of each producer that we can redistribute, and broken forms of them (cut, with bytes changed, with a bad table).
6. Differential tests on the host: the text of `pdftotext` and the pixels of `pdftoppm` against ours, for each file of the corpus.

## Accessibility

A tagged PDF has a structure tree: headings, paragraphs, lists, tables, figures with alternate text, and the reading order, joined to the content by marked content. PDF/UA requires it. The work:

- Writing: `ztcl::pdf` gets a structure tree, marked content, alternate text, the language, and the role map. `ztcl::typeset` tags each heading, paragraph, list, table, figure, link, and note, and the canvas export tags a canvas as a figure with alternate text. The output follows PDF/UA-2 and passes the checks of the Matterhorn Protocol that a program can test.
- Reading: the structure tree gives the reading order of the text for extraction, and the viewer of ztk gives a screen reader the tree as the accessibility tree of the page (the a11y layer of ztk, ztk#320).
- PDF/A: PDF/A-2a and PDF/A-4 with the tags. PDF/A-2b is done (ztcl#1560, `src/pdf/pdfa.zig`).

## The Tcl API

The commands of today stay. A document is a handle, as today, and it is the first argument of each command. A page is a number from 1.

### Open, save, and close

```tcl
set doc [ztcl::pdf open $bytes ?-password PASSWORD? ?-repair BOOLEAN?]
ztcl::pdf create ?-compress BOOLEAN?          ;# today
ztcl::pdf bytes $doc ?-incremental BOOLEAN? ?-objectstreams BOOLEAN? ?-encrypt aes256|aes128? ?-password TEXT? ?-ownerpassword TEXT? ?-permissions LIST? ?-pdfa 2b? ?-linearize BOOLEAN?
ztcl::pdf delete $doc                          ;# today
ztcl::pdf status $doc                          ;# dict: version, encrypted, permissions, repaired, tagged, pdfa, warnings
```

The choices of P2 for encryption:

- The writer makes AES only. RC4 is broken, so the reader opens it and the writer never makes it.
- With no `-ownerpassword`, the owner password is random, so that the permissions hold for each reader.
- Each encrypted file allows `accessibility`, as PDF 2.0 says: a screen reader may always read the text.
- The keys and the IVs come from the entropy of the system, behind the capability `random`. The core (`src/pdf/crypt.zig`) gets the random bytes from its caller, so that its tests and fuzz seeds are the same each run.

### The document

```tcl
ztcl::pdf pages $doc                           ;# count, today
ztcl::pdf info $doc ?KEY? ?VALUE?              ;# read and write the document information
ztcl::pdf metadata $doc ?XMP?                  ;# the XMP packet
ztcl::pdf outline $doc                         ;# read: a tree of {title page y children}; the write form of today stays
ztcl::pdf dests $doc                           ;# the named destinations
ztcl::pdf attachments $doc / attach / detach
```

### Pages

```tcl
ztcl::pdf page $doc ?WIDTH HEIGHT?             ;# add a page, today
ztcl::pdf pageinfo $doc N                      ;# dict: size, rotate, mediabox, cropbox, bleedbox, trimbox, artbox, label
ztcl::pdf pageset $doc N -rotate 90 -cropbox {...}
ztcl::pdf insert $doc N SOURCE_DOC ?PAGES?     ;# copy pages from another document: merge
ztcl::pdf remove $doc PAGES
ztcl::pdf move $doc FROM TO
```

### Text

```tcl
ztcl::pdf extract $doc N ?-format text|words|chars|lines? ?-box {x0 y0 x1 y1}? ?-annotations BOOL?
ztcl::pdf search $doc PATTERN ?-pages PAGES? ?-nocase BOOL? ?-regexp BOOL? ?-limit N?   ;# list of {page text boxes}
```

`words` gives each word with its box, font, size, and color, so a viewer can select and highlight. The order is the order of the content stream, in lines and blocks. The order of the structure tree of a tagged file, and columns, are for a later ticket.

P3 is in `src/pdf/`: `fontdata.zig` (made by `tools/gen/pdf-fonts.tcl` from the AFM files of the 14 standard fonts and the Adobe Glyph List, credited in `docs/references/pdf.md`), `cmap.zig`, `content.zig`, `fonts.zig`, and `extract.zig`. The word sets match `pdftotext` on 99.95% of the about 180,000 words of the ztcl book, and 93 to 99.9% of the words of the PDF manuals of the system. Most of the rest are words that `pdftotext` splits where `extract` does not, such as `Librar y` and `M (x)`. A paper with much mathematics matches on 80%: its subscripts and superscripts are words of their own for `pdftotext` and part of the word for `extract`.

### Drawing

```tcl
ztcl::pdf display $doc N ?-annotations BOOLEAN? ?-layers {...}?    ;# the display list (layer 4)
```

ztk draws a page from it: `CANVAS create pdfpage X Y -document $doc -page N`, and the widget `ztk::pdfview` with pages, zoom (the zoom of the canvas view), selection, search, links, forms, and annotations.

### Annotations and forms

```tcl
ztcl::pdf annotations $doc N                   ;# list of dicts: index, type, rect, contents, author, color, ...
ztcl::pdf annotate $doc N TYPE ?OPTION VALUE ...?   ;# text, freetext, line, square, circle, polygon, polyline, highlight, underline, squiggly, strikeout, ink, link
ztcl::pdf annotset $doc N INDEX OPTION VALUE ... / annotdelete $doc N INDEX
ztcl::pdf fields $doc                          ;# the form fields: name, type, value, options, rect, page
ztcl::pdf fill $doc {NAME VALUE ...}           ;# sets the values and makes the appearances
ztcl::pdf flatten $doc ?-annotations? ?-fields?
```

### The objects

For what the commands above do not cover, the objects of the file:

```tcl
ztcl::pdf get $doc PATH                        ;# PATH: {Root Pages Kids 0 MediaBox}, or {12 0 R}
ztcl::pdf set $doc PATH VALUE
ztcl::pdf new $doc VALUE                       ;# a new object: gives {N 0 R}
ztcl::pdf stream $doc REF ?-raw?               ;# the decoded bytes of a stream
```

A PDF value in Tcl is a typed list, so a write gives back the same object: `{int 3}`, `{real 0.5}`, `{bool true}`, `{null}`, `{name Page}`, `{string BYTES}`, `{array {...}}`, `{dict {KEY VALUE ...}}`, `{ref 12 0}`, `{stream DICT}`. `ztcl::pdf get -plain` gives plain values for reading: numbers, names as words, dictionaries as Tcl dicts.

### Writing graphics (ztcl#1568, for the canvas export of ztk)

The page commands of today gain paths, a state stack, transforms, clips, opacity, blend modes, shadings, and soft masks:

```tcl
ztcl::pdf path $doc N DATA ?-fill RGB? ?-stroke RGB? ?-width W? ?-cap C? ?-join J? ?-dash {...}? ?-rule nonzero|evenodd? ?-opacity A? ?-blend MODE? ?-paint SHADING?
ztcl::pdf save $doc N / restore $doc N / transform $doc N MATRIX / clip $doc N DATA ?-rule R?
ztcl::pdf shading $doc -type linear|radial|mesh ?...?   ;# gives a name for -paint
ztcl::pdf mask $doc N ?...?                      ;# a soft mask from a group
```

DATA is the path data of SVG and of the canvas path item of ztk (`M L C Q A Z`).

## The plan of tickets

The order: the reader first, as each later part reads files. Estimates are in hours.

| # | Ticket | Needs | Estimate |
|---|---|---|---|
| P1 (#1989) | Syntax: the lexer, the objects, the parser, the cross-reference tables, streams, and hybrid files, the object streams, the repair, the limits, the filters Flate (with the predictors), LZW, ASCII85, ASCIIHex, RunLength. `open`, `status`, `get`, `stream`, `pages`, `pageinfo`. Fuzz targets. | | 8 |
| P2 (#1990) | Encryption: the standard security handler, revisions 2 to 6 (RC4 40 and 128, AES-128, AES-256), the passwords, the permissions, and writing an encrypted file. | P1 | 4 |
| P3 (#1991) | Text: the content stream reader, the graphics and text state, the simple fonts with their encodings and the metrics of the standard 14 fonts, Type 0 fonts with the predefined Identity CMaps and embedded CMaps, ToUnicode. `extract`, `search`. The test against `pdftotext`. | P1 | 8 |
| P4 (#1992) | Editing: `set`, `new`, a full write that keeps only the reached objects, the incremental update, object streams and cross-reference streams, the page commands (`insert`, `remove`, `move`, `pageset`), `info`, `metadata`. The writer of today moves onto P1 and P4 with the same output for the same commands. | P1 | 8 |
| P5 (#1568) | Graphics in the writer (ztcl#1568): `path`, the state stack, `transform`, `clip`, opacity, blend modes, `shading`, `mask`. | P4 | 4 |
| P6 (ztk#1228, ztk#1279) | The canvas export of ztk (ztk#1228, ztk#1279): `CANVAS pdf` with the items, the paints, the groups, and the text as text. | P5 | 4 |
| P7 (#1993) | The display list: the interpreter of the content for drawing, the font programs for outlines (TrueType, CFF, Type 1), shadings of types 1 to 7, tiling patterns, soft masks, groups, blend modes, optional content. `display`. | P3 | 14 |
| P8 (ztk#1756) | ztk: the display list on the scene, `CANVAS create pdfpage`, the widget `ztk::pdfview` (pages, zoom, selection, search, links). The test of the pixels against `pdftoppm`. A demo viewer. | P7 | 12 |
| P9 (#1994) | Annotations and forms: `annotations`, `annotate`, `annotset`, `annotdelete`, the appearance streams of each type, the AcroForm fields, `fields`, `fill`, `flatten`. The viewer shows them and edits them. | P4, P8 | 10 |
| P10 (#1995) | Tagged PDF: the structure tree in the writer and in `ztcl::typeset`, alternate text, the language, the role map; the reading order from the tree in `extract`; the tree as the accessibility tree of `ztk::pdfview`. | P4, P8 | 8 |
| P11 (#1560) | PDF/A-2b (ztcl#1560), then PDF/A-2a with the tags. | P4, P10 | 4 |
| P12 (#1996) | Images: a JPEG decoder in ztcl, CCITT G3 and G4, JBIG2 generic regions, JPEG 2000. | P7 | 16 |
| P13 (ztk#181) | PostScript and SVG of the canvas, `ztk::snapshot -format pdf` (ztk#181). | P6 | 6 |
| P14 (#1997) | Digital signatures: verify and sign (CMS with RSA and ECDSA). | P4 | 10 |
| P15 (#1385, #1566) | `ztcl::pdf` in the WebAssembly library (ztcl#1385, ztcl#1566). | P4 | 3 |
| P16 (#1577) | A PDF of each website (ztcl#1577), on P10 for the tags. | P10 | 8 |

Each ticket is one PR or a few, with its tests, its reference pages, and its fuzz targets.
