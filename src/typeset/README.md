# Typesetting and writing PDF

This folder turns text into well-set lines and pages. It breaks paragraphs, hyphenates words, reads fonts, and lays out a whole book from Markdown. The result can be a new PDF, an EPUB, or HTML, or just the positions of the words for a program that draws them itself.

It has the commands `ztcl::typeset` and `ztcl::pdf`. Reading an existing PDF is the job of [src/pdf](../pdf/README.md).

## How it works

Follow `ztcl::typeset book`, which turns Markdown chapters into PDF pages:

1. `cmdBook` in [cmd.zig](cmd.zig) reads the options and calls `typeset` in [layout.zig](layout.zig).
2. `md.parse` in [md.zig](md.zig) turns each chapter into blocks. `collect` numbers the headings and records the targets of the cross references.
3. `addBlocks` turns each block into lines. A paragraph goes through `breakLines` in [knuth.zig](knuth.zig), the Knuth and Plass method: it looks at the whole paragraph and picks the breaks that keep the spaces even. [hyph.zig](hyph.zig) gives the places where a word can split.
4. `paginate` cuts the list of lines into pages. It keeps a heading with the text below it.
5. `renderPages` draws the pages into a `Doc` of [pdf.zig](pdf.zig), and `renderToc` and `renderIndex` fill the contents and the index.
6. `ztcl::pdf bytes` writes the file. Each font goes in as a subset with only the glyphs in use ([subset.zig](subset.zig)).

A book with links to its own headings is laid out twice, because the first pass has to find the page numbers.

## Where to look

| To change | Open |
|---|---|
| A subcommand of `ztcl::typeset`, or a drawing subcommand of `ztcl::pdf` | [cmd.zig](cmd.zig) |
| How a book looks: headings, code blocks, tables, asides | [layout.zig](layout.zig) |
| Which Markdown a book accepts | [md.zig](md.zig) |
| Justified text outside a PDF, for a terminal or a canvas | [para.zig](para.zig) |
| Where lines break | [knuth.zig](knuth.zig) |
| Where words split | [hyph.zig](hyph.zig), with its patterns in `data/` |
| What a PDF page can draw | [pdf.zig](pdf.zig) |
| Pictures from SVG | [svg.zig](svg.zig), and [pathdata.zig](pathdata.zig) for paths |
| Font problems: glyphs, kerning, ligatures | [ttf.zig](ttf.zig) and [font.zig](font.zig), or [vary.zig](vary.zig) for a variable font |
| EPUB and HTML | [epub.zig](epub.zig) |

## What to watch out for

- ztcl has two Markdown readers. This one is for books and has its own additions, such as `{#id}` and index entries. `ztcl::markdown` uses the CommonMark reader in [src/markdown](../markdown/README.md). A fix in one does not reach the other.
- Coordinates start at the lower left corner of the page, as PDF has them. SVG counts from the top, and `svg.zig` turns the axis.
- A font file is untrusted input. Each read in `ttf.zig` checks its offset.
- The commands open no files. The script reads the fonts and the pictures, and writes the result.
- The number of a document handle is never used again. A deleted handle gives an error and cannot reach another document.
- The only hyphenation patterns are those of American English. `checkLang` in `cmd.zig` rejects any other language.

## How to test it

`zig build test` runs the `test` blocks of each file through [root.zig](root.zig). For a look at real output, run the scripts of [examples/pdf](../../examples/pdf) and [examples/typeset](../../examples/typeset).

## Read more

- [The guide to typesetting](../../docs/typesetting.md), with a part on how the line breaker works
- [The module page](../../docs/modules/typeset.md) and [the page of `ztcl::pdf`](../../docs/modules/pdf.md)
- [The sources and the license of the patterns](../../docs/references/typeset.md)
