# Module `ztcl::typeset`

`ztcl::typeset` breaks text into lines and pages. It has the total-fit line breaker of Knuth and Plass, the hyphenation of Liang with the American English patterns, font loading and metrics for TrueType fonts, and a page builder for columns with widow and orphan control. The output is data: lines, words, and their x positions. A script puts them in a PDF (`ztcl::pdf`), on a ztk canvas, in a terminal, or in an SVG image. `ztcl::typeset book` and `ztcl::typeset markdown` lay out Markdown into the pages of a PDF document.

> [!NOTE]
> `ztcl::typeset` is in the native builds and in `ztcl-shell.wasm`, the build of the shell and the live examples of the site, and not in `ztcl.wasm`, which stays small.

The module needs no capability. It reads no file: a script reads a font file and gives its bytes to `ztcl::typeset font load`. The work counts toward the compute limit: one unit for each 256 bytes of text, and one for each 64 steps of the line breaker. The guide [Typesetting in Tcl](../typesetting.md) shows the module at work, and [References](../references/typeset.md) lists the papers and the license of the patterns.

<!-- run -->
```tcl
package require ztcl::typeset
puts [ztcl::typeset hyphenate typesetting]
puts -nonewline [ztcl::typeset justify "Each line of this paragraph has the same width,\
    because the line breaker looks at the whole paragraph." -width 30]
```

```text
type-set-ting
Each  line  of  this paragraph
has  the  same  width, because
the  line breaker looks at the
whole paragraph.
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::typeset)

| Command | Description |
|---|---|
| [`ztcl::typeset break TEXT -width W ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/break/) | Breaks a paragraph into lines and gives each line with the x position of each word. |
| [`ztcl::typeset justify TEXT -width COLUMNS ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/justify/) | Gives a text as justified lines of characters, for a terminal. |
| [`ztcl::typeset svg TEXT -width W -font FONT ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/svg/) | Gives an SVG image of a paragraph in a font. |
| [`ztcl::typeset hyphenate WORD ?-lang LANG?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/hyphenate/) | Gives a word with a hyphen at each place where it can break. |
| [`ztcl::typeset pages COUNTS -lines N ?-columns C? ?-gap G?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/pages/) | Places paragraphs in columns and pages with no widow and no orphan line. |
| [`ztcl::typeset font load BYTES`](https://beetlebug.org/ztcl/reference/ztcl-typeset/font-load/) | Loads a TrueType font from the bytes of its file and gives its handle. |
| [`ztcl::typeset font metrics FONT SIZE`](https://beetlebug.org/ztcl/reference/ztcl-typeset/font-metrics/) | Gives a dict of the metrics of a font at a size. |
| [`ztcl::typeset font measure FONT SIZE STRING`](https://beetlebug.org/ztcl/reference/ztcl-typeset/font-measure/) | Gives the width of a string in a font, in points. |
| [`ztcl::typeset markdown DOC TEXT -fonts FONTS ?-style STYLE? ?-run PREFIX?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/markdown/) | Lays out Markdown text into new pages of a PDF document and gives a dict of counts. |
| [`ztcl::typeset book DOC CHAPTERS -fonts FONTS ?-style STYLE? ?-run PREFIX? ?-front FRONT?`](https://beetlebug.org/ztcl/reference/ztcl-typeset/book/) | Lays out a list of Markdown chapters into new pages of a PDF document. |

[//]: # (end commands)

## Errors

| Code | Cause |
|---|---|
| `ZTCL TYPESET HANDLE` | No font has that handle. |
| `ZTCL TYPESET LANG` | No patterns for that language. |
| `ZTCL TYPESET FONTS` | `-fonts` has no `serif` key. |
| `ZTCL TYPESET VALUE` | A value is outside its range or has the wrong form: `-width 0`, `-lines 0`, a chapter that is not a list `{name number text}`, a `-fonts` or `-style` value that is not a dict, `justify` with `-font`, or `svg` with no `-font`. |
| `TCL LOOKUP SUBCOMMAND X` | An unknown subcommand `X`. A subcommand has no short form. |
| `TCL LOOKUP INDEX option X` | An unknown option `X`. |
| `TCL LOOKUP INDEX method X` | A `-method` that is not `total` or `greedy`. |
| `TCL LOOKUP INDEX alignment X` | An `-align` that is not `justify`, `left`, `right`, or `center`. |
| `TCL LOOKUP INDEX {style key} X` | An unknown key `X` of `-style`. |
| `ZTCL PDF FONT` | The bytes are not a valid TrueType font. |
| `ZTCL PDF UNSUPPORTED` | The font has a form that the module does not read. |
