# Module `ztcl::pdf`

`ztcl::pdf` makes PDF files: pages, text in embedded TrueType fonts with kerning and ligatures, paths of SVG path data with fills, strokes, gradients, opacity, and blend modes, clips, transforms, groups, and soft masks, PNG and JPEG images, links to URLs and to places in the document, the outline (the bookmarks of a reader), and the document information. Use it for reports, invoices, letters, labels, and printed documentation. With `ztcl::typeset`, the same document gets justified paragraphs, hyphenation, and whole books from Markdown.

> [!NOTE]
> `ztcl::pdf` is in the native builds and in `ztcl-shell.wasm`, the build of the shell and the live examples of the site, and not in `ztcl.wasm`, which stays small.

The module needs no capability and reads or writes no file. A script reads the bytes of each font and image, and writes the bytes of the PDF:

```tcl
package require ztcl::pdf
proc slurp {path} {
    set f [open $path rb]; set data [read $f]; close $f
    return $data
}
set doc [ztcl::pdf create]
set font [ztcl::pdf font $doc [slurp book/fonts/SourceSerif4-Regular.ttf]]
set page [ztcl::pdf page $doc 595.276 841.89]          ;# A4, in points
ztcl::pdf text $doc $page $font 24 72 760 "Hello, PDF"
ztcl::pdf outline $doc "Hello" 1 $page 800
set f [open hello.pdf wb]
puts -nonewline $f [ztcl::pdf bytes $doc]
close $f
ztcl::pdf delete $doc
```

```sh
ztcl --allow channels,file hello.tcl
```

The guide [PDF documents](../pdf.md) has five complete programs: an invoice, a report with a table and a chart, a letter, a manual with an outline and links, and a sheet of labels.

| Item | Rule |
|---|---|
| Coordinates | Points (1/72 inch) from the lower-left corner of the page, as in PDF. |
| Text position | The left end of the baseline. |
| Color | A list of three numbers from 0 to 1, such as `{0.1 0.2 0.5}`. |
| Fonts | A subset of each font goes into the file: only the glyphs that the document uses, with the widths and a map back to Unicode, so a reader can copy and search the text. |
| Output | A PDF 1.7 file with streams compressed by Flate. PDF/A is not in this version. |
| Compute limit | One unit for each 4,096 bytes of a font, an image, or the output, and one unit for each 256 bytes of text. |
| Size limits | A font or an image has at most 64 MiB. A document has at most 100,000 pages. |

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::pdf)

| Command | Description |
|---|---|
| [`ztcl::pdf create ?-compress BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/create/) | Makes a new empty document and gives its handle. |
| [`ztcl::pdf font DOC BYTES ?-axes LIST?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/font/) | Adds a TrueType font to a document and gives its number. |
| [`ztcl::pdf page DOC ?WIDTH HEIGHT?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/page/) | Adds a page to a document and gives its number. |
| [`ztcl::pdf text DOC PAGE FONT SIZE X Y STRING ?-color RGB? ?-ligatures BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/text/) | Shows a line of text on a page and gives its width. |
| [`ztcl::pdf measure DOC FONT SIZE STRING`](https://beetlebug.org/ztcl/reference/ztcl-pdf/measure/) | Gives the width of a string in a font of a document. |
| [`ztcl::pdf rect DOC PAGE X Y WIDTH HEIGHT ?-fill RGB?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/rect/) | Fills a rectangle on a page. |
| [`ztcl::pdf line DOC PAGE X0 Y0 X1 Y1 ?-width W? ?-color RGB?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/line/) | Strokes a straight line on a page. |
| [`ztcl::pdf path DOC PAGE DATA ?-fill RGB? ?-stroke RGB? ?-width W? ?-cap CAP? ?-join JOIN? ?-miter LIMIT? ?-dash LIST? ?-dashoffset N? ?-rule RULE? ?-opacity A? ?-fillopacity A? ?-strokeopacity A? ?-blend MODE? ?-paint SHADING?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/path/) | Fills or strokes a path of SVG path data on a page. |
| [`ztcl::pdf save DOC PAGE`](https://beetlebug.org/ztcl/reference/ztcl-pdf/save/) | Saves the graphics state of a page. |
| [`ztcl::pdf restore DOC PAGE`](https://beetlebug.org/ztcl/reference/ztcl-pdf/restore/) | Gives back the graphics state of the last save of a page. |
| [`ztcl::pdf transform DOC PAGE MATRIX`](https://beetlebug.org/ztcl/reference/ztcl-pdf/transform/) | Moves, scales, turns, or skews the drawing that comes next on a page. |
| [`ztcl::pdf clip DOC PAGE DATA ?-rule RULE?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/clip/) | Cuts the drawing that comes next on a page to the inside of a path. |
| [`ztcl::pdf image DOC BYTES`](https://beetlebug.org/ztcl/reference/ztcl-pdf/image/) | Adds a PNG or JPEG image to a document and gives its number and size. |
| [`ztcl::pdf shading DOC ?-type TYPE? -coords LIST -stops LIST ?-extend LIST?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/shading/) | Makes a linear or a radial gradient for `path -paint`. |
| [`ztcl::pdf group DOC PAGE begin ?-opacity A? ?-blend MODE?` or `ztcl::pdf group DOC PAGE end`](https://beetlebug.org/ztcl/reference/ztcl-pdf/group/) | Draws a part of a page as one picture with an opacity and a blend mode. |
| [`ztcl::pdf mask DOC PAGE begin ?-type TYPE?` or `ztcl::pdf mask DOC PAGE end`](https://beetlebug.org/ztcl/reference/ztcl-pdf/mask/) | Makes a soft mask from a drawing, for the drawing that comes after it. |
| [`ztcl::pdf place DOC PAGE IMAGE X Y WIDTH HEIGHT`](https://beetlebug.org/ztcl/reference/ztcl-pdf/place/) | Shows an image of a document in a rectangle of a page. |
| [`ztcl::pdf link DOC PAGE X0 Y0 X1 Y1 -uri URL` or `ztcl::pdf link DOC PAGE X0 Y0 X1 Y1 -dest NAME`](https://beetlebug.org/ztcl/reference/ztcl-pdf/link/) | Makes a rectangle of a page a link to a URL or to a named place of the document. |
| [`ztcl::pdf dest DOC NAME PAGE X Y`](https://beetlebug.org/ztcl/reference/ztcl-pdf/dest/) | Names a place of a document, for a link with -dest. |
| [`ztcl::pdf outline DOC TITLE LEVEL PAGE Y`](https://beetlebug.org/ztcl/reference/ztcl-pdf/outline/) | Adds an entry to the outline of a document: the bookmarks of a reader. |
| [`ztcl::pdf info DOC ?KEY? ?VALUE?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/info/) | Sets the title, the author, the subject, or the keywords of a document, or gives the document information of a file of `open`. |
| [`ztcl::pdf bytes DOC ?-encrypt METHOD? ?-password TEXT? ?-ownerpassword TEXT? ?-permissions LIST? ?-incremental BOOLEAN? ?-objectstreams BOOLEAN? ?-compress BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/bytes/) | Gives the bytes of the PDF file of a document, with the changes of a file of `open`, or encrypted with a password when an option asks for it. |
| [`ztcl::pdf pages DOC`](https://beetlebug.org/ztcl/reference/ztcl-pdf/pages/) | Gives the count of pages of a document. |
| [`ztcl::pdf delete DOC`](https://beetlebug.org/ztcl/reference/ztcl-pdf/delete/) | Frees a document and its handle. |
| [`ztcl::pdf open BYTES ?-password TEXT?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/open/) | Reads a PDF file and gives the handle of its document. |
| [`ztcl::pdf status DOC`](https://beetlebug.org/ztcl/reference/ztcl-pdf/status/) | Gives the facts of a file of `open`: its version, its count of pages and of objects, and how it was read. |
| [`ztcl::pdf pageinfo DOC PAGE`](https://beetlebug.org/ztcl/reference/ztcl-pdf/pageinfo/) | Gives the size, the rotation, the boxes, and the label of a page of a file of `open`. |
| [`ztcl::pdf display DOC PAGE ?-annotations BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/display/) | Gives the display list of a page: each fill, stroke, image, and glyph that a viewer draws, in order. |
| [`ztcl::pdf extract DOC PAGE ?-format FORMAT? ?-box BOX? ?-annotations BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/extract/) | Gives the text of a page of a file of `open`, as one string or as its lines, words, or characters with their boxes. |
| [`ztcl::pdf search DOC PATTERN ?-pages LIST? ?-nocase BOOLEAN? ?-regexp BOOLEAN? ?-limit COUNT?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/search/) | Finds a text or a regular expression in the text of the pages of a file of `open`, and gives each match with its boxes. |
| [`ztcl::pdf set DOC PATH VALUE ?-data BYTES?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/set/) | Changes a value of a file of `open`: a key of a dictionary, an element of an array, or a whole object. |
| [`ztcl::pdf new DOC VALUE ?-data BYTES?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/new/) | Adds an object to a file of `open`, and gives its reference. |
| [`ztcl::pdf annotations DOC PAGE`](https://beetlebug.org/ztcl/reference/ztcl-pdf/annotations/) | Gives the annotations of a page of a file of `open`. |
| [`ztcl::pdf annotate DOC PAGE TYPE ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/annotate/) | Adds an annotation to a page of a file of `open`, with its appearance. |
| [`ztcl::pdf annotset DOC PAGE INDEX OPTION VALUE ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/annotset/) | Changes an annotation of a page of a file of `open`, and draws its appearance again. |
| [`ztcl::pdf annotdelete DOC PAGE INDEX`](https://beetlebug.org/ztcl/reference/ztcl-pdf/annotdelete/) | Removes an annotation from a page of a file of `open`. |
| [`ztcl::pdf pageset DOC PAGE OPTION VALUE ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/pageset/) | Sets the rotation or a box of a page of a file of `open`. |
| [`ztcl::pdf insert DOC AT SOURCE ?PAGES?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/insert/) | Copies pages of a document of `open` into a file of `open`, before a page: a merge of two files. |
| [`ztcl::pdf remove DOC PAGES`](https://beetlebug.org/ztcl/reference/ztcl-pdf/remove/) | Removes pages from a file of `open`. |
| [`ztcl::pdf move DOC FROM TO`](https://beetlebug.org/ztcl/reference/ztcl-pdf/move/) | Moves a page of a file of `open` to another place. |
| [`ztcl::pdf metadata DOC ?XMP?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/metadata/) | Gives or sets the XMP metadata of a file of `open`. |
| [`ztcl::pdf get DOC PATH ?-plain BOOLEAN? ?-resolve BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/get/) | Gives an object of a file of `open`, by its path from the trailer or from a reference. |
| [`ztcl::pdf stream DOC PATH ?-raw BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-pdf/stream/) | Gives the decoded data of a stream of a file of `open`. |

[//]: # (end commands)

## Paths, transforms, and clips

`path` draws SVG path data, the `d` of an SVG `path` element: lines, cubic and quadratic curves, and arcs. It fills with `-fill`, strokes with `-stroke`, or does both, and takes the stroke options of SVG: `-width`, `-cap`, `-join`, `-miter`, `-dash`, and `-dashoffset`. `-rule evenodd` makes a shape inside another one a hole. `-opacity`, `-fillopacity`, and `-strokeopacity` make the paint clear in part, and `-blend` mixes it with the colors under it by a blend mode of CSS, such as `multiply`.

```tcl
ztcl::pdf path $doc $page {M 72 72 L 200 72 L 136 180 Z} -fill {0 0.5 1}
ztcl::pdf path $doc $page {M 300 100 a 50 50 0 1 1 100 0 a 50 50 0 1 1 -100 0 z} \
    -stroke {0 0 0} -width 2 -dash {6 3}
ztcl::pdf path $doc $page {M 60 180 h 100 v 100 h -100 z} -fill {1 1 0} -blend multiply
```

The points of a path are in points from the lower-left corner of the page, with y up, as for `rect`. `transform` changes that for the drawing that comes next: it takes the matrix `a b c d e f` of PDF, and a point x, y goes to a x + c y + e, b x + d y + f. `clip` cuts the drawing that comes next to the inside of a path. `save` and `restore` put a transform and a clip around some of the drawing:

```tcl
ztcl::pdf save $doc $page
ztcl::pdf clip $doc $page {M 250 300 a 40 40 0 1 1 80 0 a 40 40 0 1 1 -80 0 z}
ztcl::pdf transform $doc $page {0.866 0.5 -0.5 0.866 290 300}  ;# a turn of 30 degrees
ztcl::pdf rect $doc $page -50 -10 100 20 -fill {0.5 0 0.5}
ztcl::pdf restore $doc $page
```

The end of a page closes each `save` that has no `restore`.

## Gradients, groups, and masks

`shading` makes a linear or a radial gradient from color stops, and `path -paint` fills a path with it. `group` draws a part of a page as one picture with an opacity and a blend mode, so the shapes in it do not show each other through. `mask` makes a soft mask from a drawing: the drawing after it shows as much as the mask is white, up to the next `restore`.

```tcl
set fade [ztcl::pdf shading $doc -coords {72 0 272 0} -stops {0 {1 1 1} 1 {0 0 0}}]
ztcl::pdf path $doc $page {M 72 72 h 200 v 100 h -200 z} -paint $fade

ztcl::pdf group $doc $page begin -opacity 0.5
ztcl::pdf rect $doc $page 72 300 100 100 -fill {1 0 0}
ztcl::pdf rect $doc $page 122 350 100 100 -fill {0 0 1}
ztcl::pdf group $doc $page end

ztcl::pdf save $doc $page
ztcl::pdf mask $doc $page begin
ztcl::pdf path $doc $page {M 300 300 h 200 v 100 h -200 z} -paint $fade
ztcl::pdf mask $doc $page end
ztcl::pdf rect $doc $page 300 300 200 100 -fill {0.5 0 0.5}   ;# fades out to the right
ztcl::pdf restore $doc $page
```

## Reading a file

A document of `open` is a file to read and to change. `bytes` writes it with its changes. The command reference has each option and each result.

```tcl
set f [open notes.pdf rb]; set data [read $f]; close $f
set d [ztcl::pdf open $data]
puts [ztcl::pdf extract $d 1]
foreach m [ztcl::pdf search $d river -nocase 1] {
    puts "page [dict get $m page]: [dict get $m boxes]"
}
ztcl::pdf delete $d
```

| Command | Gives |
|---|---|
| `ztcl::pdf open BYTES ?-password TEXT?` | A document to read. An encrypted file opens with its user or owner password. |
| `ztcl::pdf status DOC` | The version, the count of pages, the encryption and permissions, and whether the reader repaired the file. |
| `ztcl::pdf pageinfo DOC PAGE` | The size, the rotation, the boxes, and the label of a page. |
| `ztcl::pdf get DOC PATH ?-plain BOOL? ?-resolve BOOL?` | An object of the file by its path, such as `{Root Pages Count}`. |
| `ztcl::pdf stream DOC PATH ?-raw BOOL?` | The data of a stream, decoded. |
| `ztcl::pdf extract DOC PAGE ?-format text\|lines\|words\|chars? ?-box BOX? ?-annotations BOOL?` | The text of a page, or its lines, words, or characters, each with its box. The words and characters also have their font, size, and color. |
| `ztcl::pdf search DOC PATTERN ?-pages LIST? ?-nocase BOOL? ?-regexp BOOL? ?-limit N?` | Each match of a text or a regular expression, with its page and the box of each of its lines. |
| `ztcl::pdf info DOC ?KEY? ?VALUE?` | The document information as text, or a change of one key. |
| `ztcl::pdf pages DOC` | The count of pages. |
| `ztcl::pdf set DOC PATH VALUE ?-data BYTES?` | Changes a value by its path, or a whole object. |
| `ztcl::pdf new DOC VALUE ?-data BYTES?` | Adds an object and gives its reference. |
| `ztcl::pdf insert DOC AT SOURCE ?PAGES?` | Copies pages of another document, with all that they use. |
| `ztcl::pdf remove DOC PAGES` | Removes pages. |
| `ztcl::pdf move DOC FROM TO` | Moves a page. |
| `ztcl::pdf pageset DOC PAGE -rotate N -cropbox BOX ...` | Sets the rotation and the boxes of a page. |
| `ztcl::pdf metadata DOC ?XMP?` | The XMP packet, or a new one. |
| `ztcl::pdf annotations DOC PAGE` | The annotations of a page: type, box, text, author, color, and the keys of each type. |
| `ztcl::pdf annotate DOC PAGE TYPE ?OPTION VALUE ...?` | Adds a note, a text box, a highlight, an underline, a squiggly line, a strikeout, a line, a square, a circle, a polygon, ink, or a link, with an appearance. |
| `ztcl::pdf annotset DOC PAGE INDEX OPTION VALUE ...` and `annotdelete DOC PAGE INDEX` | Change an annotation and draw it again, or remove it. |
| `ztcl::pdf bytes DOC ?-incremental BOOL? ?-objectstreams BOOL? ?-compress BOOL?` | The file with its changes: in full, or as an incremental update that keeps the bytes of the file. A document of `create` takes `-objectstreams` too. |

A merge of two files:

```tcl
set a [ztcl::pdf open $bytesA]
set b [ztcl::pdf open $bytesB]
ztcl::pdf insert $a [expr {[ztcl::pdf pages $a] + 1}] $b
set merged [ztcl::pdf bytes $a -objectstreams 1]
```

## The display list

`display` gives what a viewer draws on a page of a file of `open`, in order, with no pixels: each fill and stroke with its path as SVG path data, each image with its transform, each glyph with its font, its code, its transform, and its outline from the font program of the file (TrueType, CFF, or Type 1), and each shading (axial, radial, a function, or a mesh of triangles or patches) with its colors, each fill with a tiling pattern with the cell of one tile, the clips that hold them, and the transparency groups and soft masks they are in. Optional content that is off in the default configuration of the file does not show. The points are those of the page, with the transforms of the content applied. A program such as the canvas of ztk paints the list.

```tcl
set rd [ztcl::pdf open $bytes]
foreach item [dict get [ztcl::pdf display $rd 1] items] {
    switch [dict get $item type] {
        fill   { puts "fill [dict get $item path] in [dict get $item color]" }
        stroke { puts "stroke of width [dict get $item width]" }
        image  { puts "image [dict get $item object] at [dict get $item matrix]" }
        glyph  { puts "glyph [dict get $item text] of [dict get $item font]" }
    }
}
```

## Drawing on a file

The commands that draw, such as `text`, `rect`, `place`, and `link -uri`, draw on the pages of a file of `open` too. They take the number of a page from 0, as on a document of `create`, and `page` adds a page at the end of the file. What they draw stays in a layer until the next command of `open`, such as `extract` or `bytes`. That command puts it in the objects of the file: each page keeps its content and gets a content stream after it, and each font gets a subset of the glyphs that the layer used since the last such command.

```tcl
set d [ztcl::pdf open $data]
set f [ztcl::pdf font $d $fontBytes]
ztcl::pdf text $d 0 $f 9 36 20 "Reviewed 2026-12-09"
set stamped [ztcl::pdf bytes $d -incremental 1]
```

A document of `create` takes the form of a file at its first command of `open`, such as `set` or `pageinfo`. It keeps its fonts and images, and the commands that draw go on. `dest`, `outline`, a link to a name, and `ztcl::typeset book` need a document of `create` that no command of `open` changed.

## Errors

| Code | Cause |
|---|---|
| `ZTCL PDF HANDLE` | No document has that handle. |
| `ZTCL PDF INDEX` | No page, font, or image has that number. |
| `ZTCL PDF FONT` | The bytes are not a valid TrueType font. |
| `ZTCL PDF IMAGE` | The bytes are not a valid PNG or JPEG file. |
| `ZTCL PDF UNSUPPORTED` | The font or the image has a form that the module does not read. The message names the forms of a font or of an image. |
| `ZTCL PDF COLOR` | A color is not a list of 3 numbers from 0 to 1. |
| `ZTCL PDF DEST` | A link names a place with no `dest`. |
| `ZTCL PDF NUMBER` | A number is outside the range of a PDF, or a line width is below 0. |
| `TCL LOOKUP SUBCOMMAND X` | An unknown subcommand `X`. The name is checked before the count of arguments and the handle, and a subcommand has no short form. |
| `TCL LOOKUP INDEX option X` | An unknown option `X`. |
| `TCL LOOKUP INDEX key X` | A key `X` of `info` that is not `Title`, `Author`, `Subject`, or `Keywords`. |
| `TCL VALUE NUMBER` | A value of `-compress` or `-ligatures` that is no boolean. |
| `ZTCL PDF SIZE` | The data has more than 64 MiB, or the document more than 100,000 pages. For a file to read: the file has more than 2 GiB, or a stream or the content of a page is larger than the limit. |
| `ZTCL PDF FORMAT` | The data of `open` is not a PDF file. |
| `ZTCL PDF DAMAGED` | The file has no document catalog, even after a repair. |
| `ZTCL PDF ENCRYPTED` | The file is encrypted with a security handler that is not supported. |
| `ZTCL PDF PASSWORD` | The password does not open the file. |
| `ZTCL PDF PATH` | A path of `get` or `stream` names no object. |
| `ZTCL PDF TYPE` | The object of `stream` is not a stream. |
| `ZTCL PDF READONLY` | `dest`, `outline`, a link to a name, or `ztcl::typeset book` got a document in the form of a file: of `open`, or of `create` after a command of `open`. |
| `ZTCL PDF PAGE` | A command that draws got a page of a file that is not an object of its own. |
| `ZTCL PDF BOX` | A box of `extract` is not four numbers. |
| `ZTCL PDF VALUE` | The pattern of `search` is empty, or its limit is below 0. A value of `set` or `new` is not a typed list of PDF. |
| `ZTCL PDF REPAIRED` | `bytes -incremental` of a file that the reader repaired. |
| `ZTCL PDF CAPABILITY` | `bytes -encrypt` with no capability `random` for its keys. |
