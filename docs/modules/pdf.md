# Module `ztcl::pdf`

`ztcl::pdf` makes PDF files: pages, text in embedded TrueType fonts with kerning and ligatures, rectangles and lines, PNG and JPEG images, links to URLs and to places in the document, the outline (the bookmarks of a reader), and the document information. Use it for reports, invoices, letters, labels, and printed documentation. With `ztcl::typeset`, the same document gets justified paragraphs, hyphenation, and whole books from Markdown.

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

### `ztcl::pdf create ?-compress BOOL?`

Makes a new document and gives its handle, such as `pdf0`.

| Option | Value |
|---|---|
| `-compress BOOL` | 1 (the default) compresses the streams. 0 writes them with no compression, to read the file in a text editor. Each boolean of Tcl is valid, so `no`, `false`, and `off` are false too. Another value is an error. |

### `ztcl::pdf font DOC BYTES`

Adds a TrueType font from the bytes of the file and gives its number in the document. A font with CFF outlines, a font collection, or a variable font gives the error `ZTCL PDF UNSUPPORTED`.

### `ztcl::pdf page DOC ?WIDTH HEIGHT?`

Adds a page and gives its number, from 0. The default size is A4 (595.276 by 841.89 points). US Letter is 612 by 792.

### `ztcl::pdf text DOC PAGE FONT SIZE X Y STRING ?-color RGB? ?-ligatures BOOL?`

Shows STRING with its left baseline at (X, Y) and gives its width in points. The text has the kerning of the font.

| Option | Value |
|---|---|
| `-color RGB` | The color of the text. The default is black. |
| `-ligatures BOOL` | 1 (the default) uses the `fi`, `fl`, and other ligatures of the font. 0 shows each character alone. |

### `ztcl::pdf measure DOC FONT SIZE STRING`

Gives the width of STRING in points, with the same kerning and ligatures as `text`.

### `ztcl::pdf rect DOC PAGE X Y WIDTH HEIGHT ?-fill RGB?`

Fills the rectangle with its lower-left corner at (X, Y).

| Option | Value |
|---|---|
| `-fill RGB` | The color. The default is black. |

### `ztcl::pdf line DOC PAGE X0 Y0 X1 Y1 ?-width W? ?-color RGB?`

Strokes a line from (X0, Y0) to (X1, Y1).

| Option | Value |
|---|---|
| `-width W` | The width in points. The default is 1. A width below 0 is an error. |
| `-color RGB` | The color. The default is black. |

### `ztcl::pdf image DOC BYTES`

Adds a PNG or JPEG image and gives the list `{number width height}`, with the size in pixels.

| Format | What the module reads |
|---|---|
| PNG | 8 bits for each sample and no interlace. Gray, RGB, a palette, and an alpha channel are valid. |
| JPEG | Each JPEG. It goes into the file with no change. |

### `ztcl::pdf place DOC PAGE IMAGE X Y WIDTH HEIGHT`

Shows an image of the document in the rectangle with its lower-left corner at (X, Y).

### `ztcl::pdf link DOC PAGE X0 Y0 X1 Y1 -uri URL|-dest NAME`

Makes the rectangle from (X0, Y0) to (X1, Y1) a link. Give one of the two options:

| Option | Target |
|---|---|
| `-uri URL` | A URL. |
| `-dest NAME` | A place of the document that `dest` names. A name with no `dest` is an error of `bytes`. |

### `ztcl::pdf dest DOC NAME PAGE X Y`

Names a place of the document, for `link -dest`.

### `ztcl::pdf outline DOC TITLE LEVEL PAGE Y`

Adds an entry to the outline. Level 1 is the top level, and an entry of level 2 after it is its child. The entry goes to the height Y of the page.

### `ztcl::pdf info DOC KEY VALUE`

Sets the `Title`, `Author`, `Subject`, or `Keywords` of the document.

### `ztcl::pdf bytes DOC`

Gives the bytes of the PDF file. Write them to a channel with the `binary` translation (`open $path wb`).

### `ztcl::pdf pages DOC`

Gives the count of pages.

### `ztcl::pdf delete DOC`

Frees the document.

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
| `ZTCL PDF SIZE` | The data has more than 64 MiB, or the document more than 100,000 pages. |
