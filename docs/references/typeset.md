# References for `ztcl::typeset` and `ztcl::pdf`

The code of `src/typeset/` is our own. It follows the papers and the specifications below. No code comes from TeX, from a PDF library, or from a font library.

## Line breaking

Donald E. Knuth and Michael F. Plass, "Breaking Paragraphs into Lines", *Software: Practice and Experience* 11 (1981), pages 1119 to 1184.

**How ztcl uses it:** `src/typeset/knuth.zig` has the total-fit algorithm of the paper: the box, glue, and penalty model, the active list, the adjustment ratio, the badness 100 |r|^3, the demerits (l + b)^2 plus the square of the penalty, the extra demerits for two flagged breaks in a row, and the four fitness classes. The extra stretch of the last pass has the same idea as `\emergencystretch` of TeX; ztcl took the idea from the documentation of TeX, and no code. `src/typeset/para.zig` has the first-fit method for a comparison.

## Microtypography

Hàn Thế Thành, "Micro-typographic extensions to the TeX typesetting system", PhD thesis, Masaryk University Brno, 2000.

**How ztcl uses it:** the thesis describes margin kerning (character protrusion) and font expansion as part of the line breaker: a glyph at the edge of a line may go a share of its width into the margin, and the letters of a line may get a little wider or narrower with its spaces. `src/typeset/knuth.zig` counts both in the adjustment ratio of each line: a box has a stretch and a shrink, and a line has the protrusion of its last and first box as extra room. `src/typeset/layout.zig` gives the shares of the protrusion and draws an expanded word with the horizontal scale of PDF (`Tz`). ztcl took the ideas from the thesis, and no code of pdfTeX.

## Hyphenation

Franklin Mark Liang, "Word Hy-phen-a-tion by Com-put-er", PhD thesis, Stanford University, 1983 (report STAN-CS-83-977).

**How ztcl uses it:** `src/typeset/hyph.zig` has the pattern method of the thesis: the odd and even digits between letters, the maximum over all matching patterns, and the exception list. The patterns go in a trie of our own design.

## Hyphenation patterns

`src/typeset/data/hyph-en-us.pat.txt` and `hyph-en-us.hyp.txt`: the patterns and the exceptions of American English, from the file `hyph-en-us.tex` of the hyph-utf8 package on CTAN (`language/hyph-utf8/tex/patterns/txt/`, downloaded on 2026-11-27). They are the patterns of Liang for plain TeX (`hyphen.tex`), with the additions of Gerard D.C. Kuiken (`ushyphmax.tex`, 1990).

**License:** the header of the file says: "Copyright (C) 1990, 2004, 2005 Gerard D.C. Kuiken. Copying and distribution of this file, with or without modification, are permitted in any medium without royalty provided the copyright notice and this notice are preserved." This license is permissive and has no copyleft term. `src/typeset/data/hyph-en-us.LICENSE` keeps the notice next to the data, with no change to it.

The patterns of other languages come from the same package, from `tex/generic/hyph-utf8/patterns/txt/` and the header of each `.tex` file of `patterns/tex/` on GitHub (`hyphenation/tex-hyphen`, branch master, downloaded on 2026-12-22), with no change. The files of German, Dutch, and Norwegian are in `examples/typeset/hyphenation/`, as they would add 548 KB to each program, and the others are in `src/typeset/data/`. `hyph-LANG.LICENSE` keeps the notice of each file next to its data.

| Files | Source | Copyright | License |
|---|---|---|---|
| `hyph-da.pat.txt` | `hyph-da.tex`, Danish | 1994 Frank Jensen | LPPL 1.3 or MIT; ztcl takes MIT |
| `hyph-de-1996.pat.txt` | `hyph-de-1996.tex`, German, the spelling of 1996 and 2006 | 2013-2024, Deutschsprachige Trennmustermannschaft | MIT |
| `hyph-es.pat.txt` | `hyph-es.tex`, Spanish | 1993, 1997, 2001-2019 Javier Bezos, CervanTeX | MIT |
| `hyph-fr.pat.txt` | `hyph-fr.tex`, French | 1994-2002 Daniel Flipo, Bernard Gaulle, 2016 Arthur Reutenauer | MIT |
| `hyph-it.pat.txt` | `hyph-it.tex`, Italian | 2008-2011 Claudio Beccari | LPPL 1.3 or MIT; ztcl takes MIT |
| `hyph-nl.pat.txt`, `hyph-nl.hyp.txt` | `hyph-nl.tex`, Dutch | 1996 Piet Tutelaers | MIT (the header has no text; the LICENSE file adds it) |
| `hyph-no.pat.txt`, `hyph-no.hyp.txt` | `hyph-no.tex` through `hyph-nb.tex` and `hyph-nn.tex` (the same patterns), Norwegian | 2004, 2005 Rune Kleveland, Ole Michael Selberg, 2007 Karl Ove Hufthammer | Copying and distribution with or without modification, with the notice kept |
| `hyph-pt.pat.txt`, `hyph-pt.hyp.txt` | `hyph-pt.tex`, Portuguese | 1987, 1994, 1996, 2015 Pedro J. de Rezende, 1996, 2015 J. Joao Dias Almeida, 2024 Leonardo Araujo and Aline Benevides | BSD 3-clause |

None of these licenses is copyleft. The header of the Finnish patterns (`hyph-fi.tex`) says only "Patterns may be freely distributed", which is no clear license, and ztcl does not have them. The Swedish patterns (`hyph-sv.tex`) have only the LPPL 1.2, and ztcl does not have them. Check the license of each other file before it goes into ztcl.

## PDF

ISO 32000-2:2020, *Document management: Portable document format, Part 2: PDF 2.0*. ztcl used the sections on the file structure (the header, the objects, the cross-reference table, and the trailer), the filters (FlateDecode with the PNG predictors, and DCTDecode), text (the text operators, composite fonts with Identity-H, embedded font programs, and ToUnicode maps), images and soft masks, link annotations and their actions, destinations, the document outline, and page labels. The output is PDF 1.7, the version of ISO 32000-1, with no feature of 2.0 that a 1.7 reader does not have.

PDF/A-2b is ISO 19005-2:2011, *Electronic document file format for long-term preservation, Part 2: Use of ISO 32000-1 (PDF/A-2)*. `src/pdf/pdfa.zig` writes and checks its rules. The XMP packet follows ISO 16684-1 (XMP) and the schemas of Dublin Core and of Adobe PDF. The sRGB profile (`src/pdf/icc.zig`) comes from the numbers of IEC 61966-2-1 and the format of ICC.1:2010. The build computes it, and no file of another party is in it.

## Fonts

The OpenType specification (Microsoft and Adobe), for the tables `cmap`, `head`, `hhea`, `hmtx`, `maxp`, `loca`, `glyf`, `name`, `OS/2`, `post`, `GPOS` (pair kerning, lookup type 2), and `GSUB` (ligatures, lookup type 4, and extension lookups). `src/typeset/ttf.zig` is the parser of ztk (`src/text/ttf.zig`), so the two projects have one parser.

The subset of a font (`src/typeset/subset.zig`) keeps the glyph numbers and empties the glyphs that the document does not use, as ISO 32000-2 permits for a font of a CIDFontType2 with the identity map.

A font with CFF outlines follows *The Compact Font Format Specification* (Adobe Technical Note 5176) and *The Type 2 Charstring Format* (Adobe Technical Note 5177). `src/pdf/cff.zig` is the parser of the PDF reader, and `src/pdf/cff_subset.zig` writes the subset as a font program with CIDs (section 18 of TN 5176), with the glyph number as the CID, for a font of a CIDFontType0 and a `FontFile3` of the type `CIDFontType0C`.

`src/typeset/data/cff-test.otf` and `cff-cid-test.otf` are fonts of nine glyphs of our own, made for the tests with the FontBuilder of fontTools.

## Variable fonts

The OpenType specification, the chapter "OpenType font variations overview" and the tables `fvar`, `avar`, and `gvar`: the normalized coordinates, the scalar of a tuple, the packed point numbers and deltas, the inferred deltas of the points that a tuple does not list, and the phantom points. `src/typeset/vary.zig` makes a static instance with these rules. The instancer of fontTools (`fontTools.varLib.instancer`, MIT license) was the reference for a check of the output on two variable fonts, and for the values of the tests; no code comes from it. Like it, ztcl rounds the normalized coordinates to F2Dot14 after the map of avar and not before.

`src/typeset/data/vary-test.ttf` is a font of four glyphs of our own, made for the tests with the FontBuilder of fontTools.

## The fonts of the book

`book/fonts/` has three families of Adobe, from the static TrueType files that Google Fonts serves (downloaded on 2026-11-27):

- Source Serif 4, optical size 10 (Regular, Italic, Semibold, Semibold Italic): the text.
- Source Sans 3 (Regular, Semibold): the headings, the running heads, and the labels.
- Source Code Pro (Regular, Semibold): the code.

**License:** SIL Open Font License 1.1, with the Reserved Font Name "Source". The text is in `book/fonts/OFL.txt`. A PDF of the book embeds subsets of the fonts, as the license permits. The files in `book/fonts/` have no change.
