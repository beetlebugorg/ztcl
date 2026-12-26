# Module `ztcl::typeset`

`ztcl::typeset` breaks text into lines and pages. It has the total-fit line breaker of Knuth and Plass, the hyphenation of Liang with the patterns of American English, Danish, French, Italian, Portuguese, and Spanish (`-lang`), and of other languages from a file (`-patterns`), font loading and metrics for TrueType and OpenType fonts, and a page builder for columns with widow and orphan control. The output is data: lines, words, and their x positions. A script puts them in a PDF (`ztcl::pdf`), on a ztk canvas, in a terminal, or in an SVG image. `ztcl::typeset book` and `ztcl::typeset markdown` lay out Markdown into the pages of a PDF document.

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
| `ZTCL PDF FONT` | The bytes are not a valid TrueType or OpenType font. |
| `ZTCL PDF UNSUPPORTED` | The font has a form that the module does not read. |
