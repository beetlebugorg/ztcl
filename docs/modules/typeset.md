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

### `ztcl::typeset break TEXT -width W ?OPTIONS?`

Breaks TEXT into lines of width W and gives a list with a dict for each line:

| Key | Value |
|---|---|
| `text` | The words of the line, with one space between two words, and the hyphen of a broken word. |
| `words` | A list `x word x word ...`: the x position of each word for the alignment. |
| `width` | The width from the left of the first word to the right of the last word. |
| `ratio` | The adjustment ratio of the spaces: 0 is the natural width, 1 is all of the stretch, -1 is all of the shrink. |
| `hyphen` | 1 when the line ends with a hyphen. |

With `-font`, the widths are in points of that font at `-size`. With no font, the text is on a grid of characters: each character is one unit wide, a space has a whole number of units, and W is a count of columns.

| Option | Value |
|---|---|
| `-font FONT` | A font from `ztcl::typeset font load`. |
| `-size POINTS` | The size of the font. The default is 10. |
| `-method total\|greedy` | `total` (the default) is the total-fit algorithm of Knuth and Plass. `greedy` fills each line as full as it can, as a browser does. |
| `-hyphenate BOOL` | Hyphenate words (the default is 1). |
| `-indent W` | An indent of the first line. |
| `-tolerance N` | The highest badness of a line (the default is 200; badness is 100 times the cube of the ratio). With no break that fits, the breaker tries again with more stretch. |
| `-align justify\|left\|right\|center` | The x positions. `justify` (the default) fills each line but the last. |
| `-lang en-us` | The language of the patterns. `en-us` is the only one today. |

### `ztcl::typeset justify TEXT -width COLUMNS ?OPTIONS?`

Gives TEXT as justified lines of characters, for a terminal, a README, or a commit message. A blank line in TEXT starts a new paragraph. The options are those of `break` with no `-font`.

### `ztcl::typeset svg TEXT -width W -font FONT ?OPTIONS?`

Gives an SVG image of the paragraph. Each line is a `<text>` element, and each word is a `<tspan>` with its own x, so a browser shows the same breaks. The options are those of `break`, and these two:

| Option | Value |
|---|---|
| `-leading POINTS` | The distance of two baselines. The default is 1.35 times the size. |
| `-family NAME` | The CSS font family. The default is the family name of the font. |

### `ztcl::typeset hyphenate WORD ?-lang en-us?`

Gives WORD with a hyphen at each place where the patterns allow one. A word with fewer than 5 letters, or with a character that is not an ASCII letter, gets no hyphen. Two letters stay before the first hyphen, and three after the last.

### `ztcl::typeset pages COUNTS -lines N ?-columns C? ?-gap G?`

Places paragraphs on pages.

| Argument | Value |
|---|---|
| COUNTS | The line count of each paragraph. |
| `-lines N` | The lines of a column. |
| `-columns C` | The columns of a page. The default is 1. |
| `-gap G` | The empty lines between two paragraphs. The default is 0. |

The result is a list of pages. A page is a list of columns, and a column is a list of `{paragraph first end}`: the lines `first` to `end - 1` of that paragraph go in the column. Two rules move lines:

- A first line alone at the bottom of a column moves to the next column (no orphan).
- A last line alone at the top of a column gets one more line from the column before it (no widow).

### `ztcl::typeset font load BYTES`

Reads a TrueType font from the bytes of the file and gives a handle, such as `font0`. A font with CFF outlines, a font collection, or a variable font gives the error `ZTCL PDF UNSUPPORTED`.

### `ztcl::typeset font metrics FONT SIZE`

Gives a dict of the metrics of FONT at SIZE points: `family`, `name` (the PostScript name), `ascent`, `descent` (below the baseline, so less than 0), `linegap`, `capheight`, `xheight`, `unitsperem`, `glyphs`, and `fixed`.

### `ztcl::typeset font measure FONT SIZE STRING`

Gives the width of STRING in points, with the kerning and the ligatures of the font.

### `ztcl::typeset markdown DOC TEXT -fonts DICT ?-style DICT? ?-run PREFIX?`

Lays out the Markdown TEXT into new pages of the `ztcl::pdf` document DOC, and gives a dict of counts:

| Key | Value |
|---|---|
| `pages` | The pages of the text. |
| `lines` | The lines of the text. |
| `hyphens` | The lines that end with a hyphen. |
| `overfull` | The lines wider than the text. |
| `loose` | The lines with a ratio above 1. |
| `code_wide` | The code lines wider than the text after the wrap: a line with characters outside ASCII does not wrap. |
| `short_pages` | The pages that end 4 or more lines short inside a chapter. |
| `ragged` | The lines of a justified paragraph set ragged because they were too loose. |
| `widest_code` | The characters of the longest code line. |
| `checked` | The examples that ran. |
| `messages` | A list of text lines: failed examples, unknown cross references, and wide code. |

A code line wider than the text wraps at the last good point before the edge: after a space, `::`, `/`, `,`, `;`, `|`, an open bracket, or `=`. Its next line has a hanging indent and a gray hook arrow. A shell command (`$ ` in a `sh` or `console` block) breaks at a space outside quotes and ends with ` \`, so a copy of it still runs. A comment after code wraps as comment lines in its own column, or goes on its own lines above the code when the column leaves too little room.

A unit after a number (`%`, `ms`, `MB`, and others) stays on the line of the number. A URL breaks after `/` and `.`, as code does; a word of code also breaks after `_`, `.`, `,`, `:`, `=`, and an open bracket. A line of a justified paragraph that would stretch to more than twice its stretch is set ragged.

A table that does not fit at its natural width gets the column widths that make it shortest: each column starts at its widest word, and the rest goes to the columns that save the most lines. Its type goes down from 92 % of the text to 76 % when the widest words do not fit. A thin rule goes between rows of more than one line.

A code block, a code block with its output, and a table row split across pages when 2 or more of their lines fit and 2 or more go on the next page. A table that goes on to the next page starts there with its header row again.

The Markdown has headings, paragraphs, emphasis, code, links, lists, code blocks, block quotes, and these additions:

- `> [!NOTE]`, `> [!HINT]`, `> [!WARNING]`, and `> [!MISSING]` start an aside with a label.
- `{#id}` at the end of a heading names it, and `[](#id)` is a cross reference with the number of the target, such as "Section 13.2".
- `{^term}` is an entry of the index. The index pages come after the text.
- A table is a header row, a delimiter row such as `| :-- | :-: | --: |` that gives the alignment of each column (left, center, or right), and the body rows. `\|` is a `|` in a cell. The table sets each column to the width of its widest cell, and narrows the wide columns when the table does not fit the measure. A page can break between two rows, but not after the header row. Rules go above and below the header row and below the last row.
- A code block with the info string `tcl run` or `sh run` runs through the command prefix of `-run`, which gets the language and the code and gives the output. A `tcl run` block compares its output with the `output` block after it, and a `sh run` block compares the output of each `$ ` line with the lines after it. Add `glob` to the info string to make `*` match any text. A difference goes in `messages`.

`-fonts` maps faces to fonts of DOC (from `ztcl::pdf font`). The faces are `serif`, `italic`, `bold`, `bolditalic`, `sans`, `sansbold`, `mono`, and `monobold`. Only `serif` is necessary: each other face falls back to a near face.

`-style` changes the page. The sizes are in points.

| Part | Keys |
|---|---|
| Page | `page_w`, `page_h`, `inner`, `outer`, `top` (to the first baseline), `lines` (on a page) |
| Text | `size`, `leading`, `indent`, `tolerance`, `hyphen_penalty` |
| Code | `code_size`, `code_leading`, `code_pad`, `mono_scale` |
| Headings | `h1_size`, `h2_size`, `h3_size`, `head_size` |
| Folios | `first_folio`, `chapter_word`, `folio_word` (text before each folio, such as `Page `), `folio_chapter` (1 gives the folios of a chapter as "3-2": the chapter, then the page in it; `book` only) |
| Colors | `text`, `gray` (running heads, captions, and the margin numbers), `link`, `code_bg`, `aside_bg`, `aside_bar`, `rule`, `accent` (the margin numbers, the rule of a heading, and the bar of an aside). Each is `#rrggbb`. |
| Heading form | `head_upper` (1 sets each heading in capitals, with the titles of the chapters and the parts), `head_bold` (1 sets each heading in the bold sans face), `opener_lines` (the lines of the text that the opening of a chapter takes: 5 to 20, default 8), `number_inline` (1 puts the number before the heading, not in the margin), `head_rule` (1 draws a rule above each heading of level 2) |
| Tables and code | `table_grid` (1 rules each row and column, as a form), `table_label` (1 puts "Table N.M" above each table), `code_frame` (1 draws a frame and a bar on the left of each code block) |
| Book | `recto` (1 starts each part and chapter on a right-hand page; `book` only) |
| Contents | `toc` (the depth: 0 for none, the default, 1 for the chapters, 2 and 3 for the headings of those levels too), `toc_title` (default `Contents`) |

### `ztcl::typeset book DOC CHAPTERS -fonts DICT ?-style DICT? ?-run PREFIX? ?-front DICT?`

The same as `markdown` for a list of chapters. Each chapter is a list `{name number text ?images? ?kind?}`: the name for the messages, the chapter number (0 for none), and the Markdown. A fifth element, `kind`, is `chapter` (the default) or `part`: a part is one page with "PART" and its roman number, its text is the title, and the chapters after it are inside it in the contents and the bookmarks. A fourth element, `images`, is a dict of the path of each figure in the Markdown (`![caption](path)` alone on a line) and the bytes of its file: PNG, JPEG, or SVG. A figure is set at its natural size (1 px is 0.75 pt), no wider than the text and no taller than half the text of a page, with the caption "Figure N.M" and the text of the Markdown. An SVG figure is drawn as vectors: the reader takes `rect`, `line`, `circle`, `path` (M, L, H, V, C, Z), `text`, and `g`. A figure with no file is a message. Each chapter starts on a new page, and the cross references work across chapters. With the style key `toc`, the book starts with a table of contents: each chapter and each heading down to that level, with its number, its folio, and a link to its place. The pages of the contents have roman folios, and the text starts again at `first_folio`. Each heading is also a bookmark of the PDF, with or without `toc`. `-front` is a dict with the keys `title`, `subtitle`, `author`, `publisher`, `edition`, and `notice`. With it, the book starts with the half title, a blank page, the title page, and the copyright page, with the lines of `notice` at its foot. The book of ztcl (`book/build.tcl`, `zig build book`) uses this command.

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
