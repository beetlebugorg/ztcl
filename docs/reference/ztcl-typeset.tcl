# The command reference: ztcl::typeset. The format is in
# docs/dev/reference-format.md.

command ztcl::typeset {
    area ztcl
    since 1.0.0-beta.1
    flags {--allow file,channels}
    setup {
        package require ztcl::typeset
        package require ztcl::pdf
        # The check runs in a folder zig-out/refdoc-run/N of the repository,
        # so the fonts of the repository are three folders up.
        proc slurp {path} { set f [open $path rb]; set data [read $f]; close $f; return $data }
        set serif [slurp ../../../book/fonts/SourceSerif4-Regular.ttf]
        set font [ztcl::typeset font load $serif]
        set doc [ztcl::pdf create]
        set fonts [dict create serif [ztcl::pdf font $doc $serif]]
    }
    synopsis {ztcl::typeset SUBCOMMAND ?ARG ...?}
    summary {Breaks paragraphs into lines, hyphenates words, measures TrueType and OpenType fonts, places lines on pages, and lays out Markdown into a PDF document.}
    description {
        Breaks text into lines and pages. The line breaker is the total-fit algorithm of Knuth and Plass, and the hyphenation is the algorithm of Liang with the American English patterns. Load the module with `package require ztcl::typeset`.

        The output is data: the lines, the words, and the x position of each word. A script puts them in a PDF with `ztcl::pdf`, on a canvas, in a terminal, or in an SVG image. `markdown` and `book` do the whole layout of Markdown text into the pages of a `ztcl::pdf` document.

        With a font, the widths are in points of that font. With no font, `break` and `justify` work on a grid of characters: each character is one unit wide, and a width is a count of columns.

        The module needs no capability and reads no file: a script reads a font file and gives its bytes to `font load` or to `ztcl::pdf font`. The native builds and `ztcl-shell.wasm` have the module, and `ztcl.wasm` does not. A subcommand name has no short form.

        The examples of this page run with `--allow file,channels`. The setup reads a font of the repository into `$serif`, loads it as `$font`, and makes the `ztcl::pdf` document `$doc` with the `-fonts` dict `$fonts`.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 256 bytes of text, and one for each 64 steps of the line breaker.}
    page modules/typeset/
    see {ztcl::pdf {string wordend}}
    example {ztcl::typeset hyphenate typesetting} type-set-ting
    example {ztcl::typeset justify "Each line of this paragraph has the same width, because the line breaker looks at the whole paragraph." -width 30} {Each  line  of  this paragraph
has  the  same  width, because
the  line breaker looks at the
whole paragraph.
}
    error {ztcl::typeset hyph typesetting} {unknown subcommand "hyph": must be book, break, epub, font, html, hyphenate, justify, markdown, pages, or svg} {TCL LOOKUP SUBCOMMAND hyph} -note {A subcommand has no short form.}
    error {ztcl::typeset} {wrong # args: should be "ztcl::typeset hyphenate|break|justify|svg|pages|font|book|markdown|epub|html ?arg ...?"} {TCL WRONGARGS}

    subcommand break {
        synopsis {ztcl::typeset break TEXT -width W ?OPTION VALUE ...?}
        summary {Breaks a paragraph into lines and gives each line with the x position of each word.}
        description {
            Breaks TEXT into lines no wider than W and gives a list with a dict for each line:

            - `text`: the words of the line with one space between two words, and the hyphen of a broken word;
            - `words`: a list `x word x word ...` with the x position of each word for the alignment;
            - `width`: the width from the left of the first word to the right of the last word;
            - `ratio`: the adjustment ratio of the spaces, 0 for the natural width, 1 for all of the stretch, and -1 for all of the shrink;
            - `hyphen`: 1 when the line ends with a hyphen.

            The white space of TEXT, also a newline, is a space between two words: TEXT is one paragraph. An empty TEXT gives one empty line. With `-font` the widths are in points of the font at `-size`. With no font each character is one unit wide.

            The total-fit method chooses the breaks of the whole paragraph together, so the spaces of each line are as even as they can be. A line with no break that fits the tolerance gets more stretch.
        }
        returns {A list of dicts, one for each line.}
        see {{ztcl::typeset justify} {ztcl::typeset svg} {ztcl::typeset hyphenate} {ztcl::pdf text}}
        argument TEXT {
            type string
            summary {The paragraph.}
        }
        example {ztcl::typeset break "aaa bbb ccc ddd" -width 7} {{text {aaa bbb} ratio 0.0 width 7.0 hyphen 0 words {0.0 aaa 4.0 bbb}} {text {ccc ddd} ratio 0.0 width 7.0 hyphen 0 words {0.0 ccc 4.0 ddd}}}
        example {lmap l [ztcl::typeset break "the typesetting program" -width 10] {dict get $l text}} {{the type-} setting program}
        example {ztcl::typeset break "" -width 7} {{text {} ratio 0.0 width 0.0 hyphen 0 words {}}}
        error {ztcl::typeset break "aaa bbb"} {wrong # args: should be "ztcl::typeset break text -width w ?-font font? ?-size points? ?-method total|greedy? ?-hyphenate bool? ?-indent n? ?-tolerance n? ?-align justify|left|right|center? ?-lang language? ?-patterns text?"} {TCL WRONGARGS}
        error {ztcl::typeset break "aaa bbb" -width 7 -bogus 1} {unknown option "-bogus": the options are -width, -font, -size, -method, -hyphenate, -indent, -tolerance, -align, -lang, -patterns} {TCL LOOKUP INDEX option -bogus}
        option -width {
            value W
            type {number, more than 0}
            summary {The width of a line: points with -font, columns without it.}
            description {The highest width of a line. The option is required. A word wider than W stays whole on a line of its own.}
            example {lmap l [ztcl::typeset break "aaa bbb ccc" -width 3] {dict get $l text}} {aaa bbb ccc}
            error {ztcl::typeset break "a" -width 0} {-width must be more than 0} {ZTCL TYPESET VALUE}
            error {ztcl::typeset break "a" -width x} {expected number but got "x"} NONE
        }
        option -font {
            value FONT
            type handle
            summary {Measures the words in a font of font load.}
            description {The widths of the words, the spaces, and the hyphen come from the font at `-size`, with its kerning and its ligatures.}
            example {ztcl::typeset break "Hello world" -width 40 -font $font} {{text Hello ratio 0.0 width 26.47 hyphen 0 words {0.0 Hello}} {text world ratio 0.0 width 29.23 hyphen 0 words {0.0 world}}}
            error {ztcl::typeset break "a" -width 60 -font nofont} {can not find font "nofont"} {ZTCL TYPESET HANDLE}
        }
        option -size {
            value POINTS
            type number
            default 10
            summary {The size of the font in points.}
            description {The size of `-font`. With no font the option has no effect.}
            example {dict get [lindex [ztcl::typeset break "Hello" -width 100 -font $font -size 20] 0] width} 52.94
            error {ztcl::typeset break "a" -width 9 -size x} {expected number but got "x"} NONE
        }
        option -method {
            value METHOD
            type string
            default total
            summary {The line breaker: total fit or greedy.}
            description {`total` is the total-fit algorithm of Knuth and Plass, which looks at the whole paragraph. `greedy` fills each line as full as it can before it goes to the next one, as a browser does.}
            choice total {The total-fit algorithm of Knuth and Plass.}
            choice greedy {Each line as full as it can be.}
            example {lmap l [ztcl::typeset break "aaa bbb ccc ddd eee fff ggg" -width 10 -method greedy] {dict get $l text}} {{aaa bbb} {ccc ddd} {eee fff ggg}}
            example {lmap l [ztcl::typeset break "aaa bbb ccc ddd eee fff ggg" -width 10] {dict get $l text}} {{aaa bbb} {ccc ddd} {eee fff} ggg}
            error {ztcl::typeset break "a" -width 9 -method fast} {unknown method "fast": must be total or greedy} {TCL LOOKUP INDEX method fast}
        }
        option -hyphenate {
            value BOOLEAN
            type boolean
            default 1
            summary {Lets the breaker break a word at a hyphen of the patterns.}
            description {A false value, such as `0` or `no`, turns hyphenation off.}
            example {lmap l [ztcl::typeset break "the typesetting program" -width 10 -hyphenate no] {dict get $l text}} {the {typesetting program}}
            error {ztcl::typeset break "a" -width 9 -hyphenate maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -indent {
            value W
            type number
            default 0
            summary {The indent of the first line.}
            description {The first line is shorter by W. Its `width` counts the indent, and the first word is at the x position W.}
            example {lmap l [ztcl::typeset break "aaa bbb" -width 9 -indent 3] {dict get $l text}} {aaa bbb}
            error {ztcl::typeset break "a" -width 9 -indent x} {expected number but got "x"} NONE
        }
        option -tolerance {
            value N
            type number
            default 200
            summary {The highest badness of a line of the first try.}
            description {The badness of a line is 100 times the cube of its ratio. A break with a higher badness is not a choice of the first try. With no breaks that fit, the breaker tries again with more stretch.}
            example {llength [ztcl::typeset break "aaa bbb ccc" -width 7 -tolerance 50]} 2
            error {ztcl::typeset break "a" -width 9 -tolerance x} {expected number but got "x"} NONE
        }
        option -align {
            value ALIGN
            type string
            default justify
            summary {The alignment of the x positions of the words.}
            description {`justify` stretches the spaces of each line except the last to fill W. `left`, `right`, and `center` keep the natural spaces and move the words.}
            choice justify {Each line but the last fills the width.}
            choice left {The words start at 0.}
            choice right {The last word ends at W.}
            choice center {The line is in the middle of W.}
            example {dict get [lindex [ztcl::typeset break "aaa bbb ccc ddd" -width 9 -align right] 0] words} {2.0 aaa 6.0 bbb}
            example {dict get [lindex [ztcl::typeset break "aaa bbb ccc ddd" -width 9 -align center] 0] words} {1.0 aaa 5.0 bbb}
            error {ztcl::typeset break "a" -width 9 -align middle} {unknown alignment "middle": must be justify, left, right, or center} {TCL LOOKUP INDEX alignment middle}
        }
        option -lang {
            value LANG
            type string
            default en-us
            summary {The language of the hyphenation patterns.}
            description {The languages are `da` (Danish), `en-us` (American English, also `en`), `es` (Spanish), `fr` (French), `it` (Italian), and `pt` (Portuguese). The case of the tag does not matter. For German, Dutch, Norwegian, and other languages, give the patterns with `-patterns`.}
            example {llength [ztcl::typeset break "aaa" -width 7 -lang en-us]} 1
            example {llength [ztcl::typeset break "aaa" -width 7 -lang fr]} 1
            error {ztcl::typeset break "aaa" -width 7 -lang xx} {no hyphenation patterns for "xx": the languages are da, en-us, es, fr, it, or pt; -patterns takes the text of others} {ZTCL TYPESET LANG}
        }
        option -patterns {
            value TEXT
            type string
            summary {The patterns of a language that is not in the program.}
            description {TEXT has the patterns of Liang with a space or a newline between them, in the form of a file `.pat.txt` of hyph-utf8. A word with a hyphen and no digit, such as `ta-ble`, is an exception, so a script can join the text of a file `.hyp.txt` to the patterns. TEXT has at most 1 MiB. Read the file with the encoding UTF-8. `examples/typeset/hyphenation/` has the files of German, Dutch, and Norwegian. The program keeps the last TEXT, so a loop with the same patterns reads them one time. With `-patterns`, `-lang` can name any language and does not choose the patterns.}
            example {lmap l [ztcl::typeset break abbabb -width 5 -patterns b1b] {dict get $l text}} {ab- babb}
            error {ztcl::typeset break abbabb -width 5 -patterns [string repeat "b1b " 300000]} {the text of -patterns is larger than 1 MiB} {ZTCL TYPESET SIZE}
        }
    }

    subcommand justify {
        synopsis {ztcl::typeset justify TEXT -width COLUMNS ?OPTION VALUE ...?}
        summary {Gives a text as justified lines of characters, for a terminal.}
        description {
            Breaks TEXT with `break` on a grid of characters and gives the lines as text, each line followed by a newline. With the default alignment `justify`, each line but the last of a paragraph gets more spaces between its words to fill COLUMNS. An empty line in TEXT starts a new paragraph, and the result has an empty line between two paragraphs.

            The options are those of `break` with no `-font`: `-method`, `-hyphenate`, `-indent`, `-tolerance`, `-align`, and `-lang`. Use it for a terminal, a README, or a commit message.
        }
        returns {The lines, each with a newline at its end, or an empty string for an empty TEXT.}
        see {{ztcl::typeset break} format}
        argument TEXT {
            type string
            summary {The paragraphs.}
        }
        example {ztcl::typeset justify "aaa bbb ccc ddd eee" -width 9} {aaa   bbb
ccc   ddd
eee
}
        example {ztcl::typeset justify "one two\n\nthree four" -width 20} {one two

three four
}
        example {ztcl::typeset justify "the typesetting program" -width 10} {the  type-
setting
program
}
        example {ztcl::typeset justify "" -width 20} {}
        error {ztcl::typeset justify "x"} {wrong # args: should be "ztcl::typeset justify text -width columns ?-method total|greedy? ?-hyphenate bool? ?-indent n? ?-align justify|left|right|center?"} {TCL WRONGARGS}
        error {ztcl::typeset justify "a b" -width 9 -method fast} {unknown method "fast": must be total or greedy} {TCL LOOKUP INDEX method fast}
        option -width {
            value COLUMNS
            type {number, more than 0}
            summary {The count of columns of a line.}
            description {The width of each line in characters. The option is required.}
            example {ztcl::typeset justify "aaa bbb" -width 3} {aaa
bbb
}
            error {ztcl::typeset justify "a b c" -width 0} {-width must be more than 0} {ZTCL TYPESET VALUE}
        }
        option -align {
            value ALIGN
            type string
            default justify
            summary {The alignment of each line: justify, left, right, or center.}
            description {`right` and `center` put spaces before the words. `left` keeps one space between two words.}
            example {ztcl::typeset justify "aaa bbb ccc ddd" -width 9 -align right} {  aaa bbb
  ccc ddd
}
            example {ztcl::typeset justify "aaa bbb ccc ddd" -width 9 -align center} { aaa bbb
 ccc ddd
}
            error {ztcl::typeset justify "aaa" -width 7 -align middle} {unknown alignment "middle": must be justify, left, right, or center} {TCL LOOKUP INDEX alignment middle}
        }
    }

    subcommand svg {
        synopsis {ztcl::typeset svg TEXT -width W -font FONT ?OPTION VALUE ...?}
        summary {Gives an SVG image of a paragraph in a font.}
        description {
            Breaks TEXT with `break` in FONT and gives an SVG image of the lines. Each line is a `<text>` element, and each word is a `<tspan>` with its own x, so a browser shows the same breaks. The image is W wide and as high as the lines.

            The options are those of `break`, with `-font` required, and two more: `-leading` and `-family`.
        }
        returns {The text of an SVG image.}
        see {{ztcl::typeset break}}
        argument TEXT {
            type string
            summary {The paragraph.}
        }
        example {ztcl::typeset svg "Hello world" -width 200 -font $font} {<svg xmlns="http://www.w3.org/2000/svg" width="200.0" height="17.5" viewBox="0 0 200.0 17.5">
<g font-family="'Source Serif 4 10pt'" font-size="10.00" xml:space="preserve">
<text y="10.00"><tspan x="0.00">Hello</tspan><tspan x="28.86">world</tspan></text>
</g>
</svg>
}
        error {ztcl::typeset svg "Hello world" -width 200} {svg needs -font} {ZTCL TYPESET VALUE}
        error {ztcl::typeset svg "Hello world" -width 200 -font nofont} {can not find font "nofont"} {ZTCL TYPESET HANDLE}
        error {ztcl::typeset svg "a" -width 9 -font $font -bogus 1} {unknown option "-bogus": the options are -width, -font, -size, -method, -hyphenate, -indent, -tolerance, -align, -lang, -patterns, -leading, -family} {TCL LOOKUP INDEX option -bogus}
        error {ztcl::typeset svg "a" -width 0 -font $font} {-width must be more than 0} {ZTCL TYPESET VALUE}
        option -leading {
            value POINTS
            type number
            summary {The distance of two baselines.}
            description {The default is 1.35 times the size of the font.}
            example {regexp {height="([^"]*)"} [ztcl::typeset svg "Hello world" -width 30 -font $font -leading 20] -> h; set h} 44.0 -note {Two lines: a baseline 20 points below the first one.}
            error {ztcl::typeset svg "Hello" -width 200 -font $font -leading x} {expected number but got "x"} NONE
        }
        option -family {
            value NAME
            type string
            summary {The CSS font family of the image.}
            description {The default is the family name of the font. Set it to the name that the page of the image loads the font with.}
            example {regexp {font-family="([^"]*)"} [ztcl::typeset svg "Hi" -width 50 -font $font -family Serif] -> fam; set fam} 'Serif'
            noerrors {Each string is a family name.}
        }
    }

    subcommand hyphenate {
        synopsis {ztcl::typeset hyphenate WORD ?-lang LANG?}
        summary {Gives a word with a hyphen at each place where it can break.}
        description {
            Puts a hyphen at each place where the patterns of Liang for the language allow a break. `-lang` names the language, as for `break`; the default is `en-us`. A letter is an ASCII letter or a letter of U+00C0 to U+017F, such as `ä` or `ø`. A word too short for these limits, a word of more than 64 bytes, and a word with a character that is not a letter get no hyphen. Two letters stay before the first hyphen, and two after the last (three for `en-us` and `pt`). The case of the letters stays.

            WORD is one word: a string with a space gets no hyphen.
        }
        returns {The word with hyphens.}
        see {{ztcl::typeset break}}
        argument WORD {
            type string
            summary {The word.}
        }
        example {ztcl::typeset hyphenate typesetting} type-set-ting
        example {ztcl::typeset hyphenate hyphenation} hy-phen-ation
        example {ztcl::typeset hyphenate Typesetting} Type-set-ting
        example {ztcl::typeset hyphenate cat} cat
        example {ztcl::typeset hyphenate ordinateur -lang fr} or-di-na-teur
        example {ztcl::typeset hyphenate café-noir} café-noir
        error {ztcl::typeset hyphenate} {wrong # args: should be "ztcl::typeset hyphenate word ?-lang language? ?-patterns text?"} {TCL WRONGARGS}
        error {ztcl::typeset hyphenate typesetting -bogus x} {unknown option "-bogus": the options are -lang, -patterns} {TCL LOOKUP INDEX option -bogus}
        option -lang {
            value LANG
            type string
            default en-us
            summary {The language of the patterns.}
            description {The languages are those of `-lang` of `ztcl::typeset break`: `da`, `en-us`, `es`, `fr`, `it`, and `pt`. The case of the tag does not matter.}
            example {ztcl::typeset hyphenate typesetting -lang en-us} type-set-ting
            error {ztcl::typeset hyphenate typesetting -lang xx} {no hyphenation patterns for "xx": the languages are da, en-us, es, fr, it, or pt; -patterns takes the text of others} {ZTCL TYPESET LANG}
        }
        option -patterns {
            value TEXT
            type string
            summary {The patterns of a language that is not in the program.}
            description {The form of TEXT is that of `-patterns` of `ztcl::typeset break`.}
            example {ztcl::typeset hyphenate abba -patterns "b1b"} ab-ba
            example {ztcl::typeset hyphenate abbaa -patterns "b1b abb-aa"} abb-aa
            error {ztcl::typeset hyphenate abbabb -patterns [string repeat "b1b " 300000]} {the text of -patterns is larger than 1 MiB} {ZTCL TYPESET SIZE}
        }
    }

    subcommand pages {
        synopsis {ztcl::typeset pages COUNTS -lines N ?-columns C? ?-gap G?}
        summary {Places paragraphs in columns and pages with no widow and no orphan line.}
        description {
            COUNTS is the count of lines of each paragraph. The result is a list of pages. A page is a list of columns, and a column is a list of `{paragraph first end}`: the lines `first` to `end - 1` of the paragraph with that index go in the column.

            A first line of a paragraph alone at the bottom of a column moves to the next column, so there is no orphan. A last line alone at the top of a column gets one more line from the column before it, so there is no widow. A paragraph with 0 lines is in no column, and an empty COUNTS gives an empty list.
        }
        returns {A list of pages, each a list of columns, each a list of `{paragraph first end}`.}
        see {{ztcl::typeset break} {ztcl::typeset book}}
        argument COUNTS {
            type {list of integers, 0 to 1,000,000}
            summary {The count of lines of each paragraph.}
        }
        example {ztcl::typeset pages {3 4 2} -lines 5} {{{{0 0 3} {1 0 2}}} {{{1 2 4} {2 0 2}}}}
        example {ztcl::typeset pages {5} -lines 4} {{{{0 0 3}}} {{{0 3 5}}}} -note {The last line does not stay alone: the page 1 gets two lines.}
        example {ztcl::typeset pages {} -lines 5} {}
        error {ztcl::typeset pages {3}} {wrong # args: should be "ztcl::typeset pages counts -lines n ?-columns c? ?-gap lines?"} {TCL WRONGARGS}
        error {ztcl::typeset pages {x} -lines 3} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {ztcl::typeset pages {-1} -lines 3} {a line count is 0 to 1,000,000} {ZTCL TYPESET VALUE}
        error {ztcl::typeset pages {3} -lines 3 -bogus 1} {unknown option "-bogus": the options are -lines, -columns, -gap} {TCL LOOKUP INDEX option -bogus}
        option -lines {
            value N
            type {integer, 1 to 10,000}
            summary {The count of lines of a column.}
            description {The option is required.}
            example {ztcl::typeset pages {2 1} -lines 2} {{{{0 0 2}}} {{{1 0 1}}}}
            error {ztcl::typeset pages {3} -lines 0} {-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100} {ZTCL TYPESET VALUE}
        }
        option -columns {
            value C
            type {integer, 1 to 100}
            default 1
            summary {The count of columns of a page.}
            description {The columns of a page fill from the first to the last.}
            example {ztcl::typeset pages {3 4 2} -lines 5 -columns 2} {{{{0 0 3} {1 0 2}} {{1 2 4} {2 0 2}}}}
            error {ztcl::typeset pages {3} -lines 3 -columns 0} {-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100} {ZTCL TYPESET VALUE}
        }
        option -gap {
            value G
            type {integer, 0 to 100}
            default 0
            summary {The count of empty lines between two paragraphs.}
            description {The empty lines count toward the lines of a column.}
            example {ztcl::typeset pages {3 4 2} -lines 5 -gap 1} {{{{0 0 3}}} {{{1 0 4}}} {{{2 0 2}}}}
            error {ztcl::typeset pages {3} -lines 3 -gap 101} {-lines is 1 to 10000, -columns 1 to 100, -gap 0 to 100} {ZTCL TYPESET VALUE}
        }
    }

    subcommand {font load} {
        synopsis {ztcl::typeset font load BYTES}
        summary {Loads a TrueType or OpenType font from the bytes of its file and gives its handle.}
        description {
            Reads a TrueType or OpenType font for `break`, `svg`, `font metrics`, and `font measure`. A font with CFF2 outlines, a font collection, or a variable font gives the error `ZTCL PDF UNSUPPORTED`. The font is not a font of a PDF document: `markdown` and `book` take fonts of `ztcl::pdf font`.
        }
        returns {The handle of the font, such as `font1`.}
        see {{ztcl::typeset font metrics} {ztcl::pdf font}}
        argument BYTES {
            type {byte string}
            summary {The bytes of a .ttf or .otf file.}
        }
        example {ztcl::typeset font load $serif} font1 -note {The setup loaded font0.}
        error {ztcl::typeset font load abc} {the font is not a valid TrueType or OpenType font} {ZTCL PDF FONT}
        error {ztcl::typeset font load} {wrong # args: should be "ztcl::typeset font load bytes | metrics font size | measure font size string"} {TCL WRONGARGS}
    }

    subcommand {font metrics} {
        synopsis {ztcl::typeset font metrics FONT SIZE}
        summary {Gives a dict of the metrics of a font at a size.}
        description {
            Gives the metrics in points at SIZE:

            - `family` and `name`: the family name and the PostScript name;
            - `ascent`, `descent`, and `linegap`: the height above the baseline, the depth below it as a number below 0, and the gap between two lines;
            - `capheight` and `xheight`: the height of a capital letter and of a lowercase x;
            - `unitsperem` and `glyphs`: the units of the em square and the count of glyphs, which do not change with SIZE;
            - `fixed`: 1 for a font with one width for each glyph.
        }
        returns {A dict.}
        see {{ztcl::typeset font measure} {ztcl::typeset font load}}
        argument FONT {
            type handle
            summary {A font of `font load`.}
        }
        argument SIZE {
            type number
            summary {The size in points.}
        }
        example {ztcl::typeset font metrics $font 10} {family {Source Serif 4 10pt} name SourceSerif410pt-Regular ascent 10.36 descent -3.35 linegap 0.0 capheight 6.7 xheight 4.75 unitsperem 1000 glyphs 1035 fixed 0}
        example {dict get [ztcl::typeset font metrics $font 20] ascent} 20.72
        error {ztcl::typeset font metrics nofont 10} {can not find font "nofont"} {ZTCL TYPESET HANDLE}
        error {ztcl::typeset font metrics $font x} {expected number but got "x"} NONE
        error {ztcl::typeset font metrics $font} {wrong # args: should be "ztcl::typeset font metrics font size"} {TCL WRONGARGS}
    }

    subcommand {font measure} {
        synopsis {ztcl::typeset font measure FONT SIZE STRING}
        summary {Gives the width of a string in a font, in points.}
        description {
            Gives the width of STRING at SIZE points, with the kerning and the ligatures of the font. It gives the same width as `ztcl::pdf measure` for the same font file.
        }
        returns {The width in points, a float.}
        see {{ztcl::pdf measure} {ztcl::typeset font metrics}}
        argument FONT {
            type handle
            summary {A font of `font load`.}
        }
        argument SIZE {
            type number
            summary {The size in points.}
        }
        argument STRING {
            type string
            summary {The text.}
        }
        example {ztcl::typeset font measure $font 12 Hello} 31.764
        example {ztcl::typeset font measure $font 12 office} 32.508
        example {ztcl::typeset font measure $font 12 ""} 0.0
        error {ztcl::typeset font measure nofont 10 abc} {can not find font "nofont"} {ZTCL TYPESET HANDLE}
        error {ztcl::typeset font measure $font x Hi} {expected number but got "x"} NONE
        error {ztcl::typeset font measure $font 10} {wrong # args: should be "ztcl::typeset font measure font size string"} {TCL WRONGARGS}
    }

    subcommand epub {
        synopsis {ztcl::typeset epub CHAPTERS ?-front FRONT? ?-fonts FONTS?}
        summary {Writes a list of Markdown chapters as the bytes of an EPUB 3 archive.}
        description {
            Reads CHAPTERS, a list in the form of `book`: each chapter is a list of a name, a number, the Markdown text, and an optional dict of the path of each figure and the bytes of its file. Each block becomes an element of XHTML: a heading with its id, a paragraph, a code block in `pre`, a list, an aside with the class of its kind, a figure with its caption, and a table. A cross reference `[](#id)` is a link to the target, with the text of the target.

            The archive has the entry `mimetype` first and stored, `META-INF/container.xml`, the package file `OEBPS/content.opf`, the navigation document `OEBPS/nav.xhtml` with each chapter and each heading of level 2 that has an id, one file `OEBPS/text/chN.xhtml` for each chapter, a style sheet, the figures in `OEBPS/images/`, and the fonts of `-fonts` in `OEBPS/fonts/`. A cross reference to another chapter names its file. The same chapters give the same bytes.
        }
        returns {The bytes of the archive.}
        see {{ztcl::typeset book} {ztcl::typeset html}}
        argument CHAPTERS {
            type list
            summary {A list of chapters: {name number text ?images? ?kind?}.}
        }
        example {string range [ztcl::typeset epub {{One 1 "# One\n\nText."}}] 30 37} mimetype
        error {ztcl::typeset epub} {wrong # args: should be "ztcl::typeset epub chapters ?-front dict? ?-fonts dict?"} {TCL WRONGARGS}
        error {ztcl::typeset epub {} -front {x 1}} {unknown front key "x"} {TCL LOOKUP INDEX {front key} x}
        option -fonts {
            value FONTS
            type dict
            summary {The font files of the faces, which go in the archive.}
            description {
                A dict from a face to the bytes of a font file: TrueType, OpenType, WOFF, or WOFF2. The faces are `serif`, `italic`, `bold`, and `bolditalic` for the text, `sans` and `sansbold` for headings, and `mono` and `monobold` for code. Each one is optional. With no font for the text, the headings, or the code, the reading program chooses one.

                Each file goes in the archive whole and as it is, so use fonts whose license allows that.
            }
            example {string match "*url(fonts/serif.otf)*" [ztcl::typeset epub {{One 1 "Text."}} -fonts {serif OTTO}]} 1
            error {ztcl::typeset epub {} -fonts {serif abc}} {the font of the face serif is no TrueType, OpenType, WOFF, or WOFF2 file} {ZTCL TYPESET VALUE}
            error {ztcl::typeset epub {} -fonts {title x}} {unknown face "title": must be serif, italic, bold, bolditalic, sans, sansbold, mono, or monobold} {TCL LOOKUP INDEX face title}
        }
        option -front {
            value FRONT
            type dict
            summary {The metadata: title, author, and lang.}
            description {
                A dict with the keys `title`, `author`, `lang` (a language tag, `en` by default), and `modified` (the date of `dcterms:modified`). The other keys of the front matter of `book` are allowed and have no use here.
            }
        }
    }
    subcommand html {
        synopsis {ztcl::typeset html CHAPTERS ?-front FRONT?}
        summary {Writes a list of Markdown chapters as one XHTML document.}
        description {
            Reads CHAPTERS, a list in the form of `book`: each chapter is a list of a name, a number, the Markdown text, and an optional dict of the path of each figure and the bytes of its file. Each block becomes an element of XHTML: a heading with its id, a paragraph, a code block in `pre`, a list, an aside with the class of its kind, a figure with its caption, and a table. A cross reference `[](#id)` is a link to the target, with the text of the target.

            The document has each chapter in a `section` and a style sheet in its head. A figure keeps its path.
        }
        returns {The XHTML text.}
        see {{ztcl::typeset book} {ztcl::typeset epub}}
        argument CHAPTERS {
            type list
            summary {A list of chapters: {name number text ?images? ?kind?}.}
        }
        example {regexp {<h1>One</h1>} [ztcl::typeset html {{One 1 "# One\n\nText."}}]} 1
        error {ztcl::typeset html} {wrong # args: should be "ztcl::typeset html chapters ?-front dict?"} {TCL WRONGARGS}
        error {ztcl::typeset html {} -front {x 1}} {unknown front key "x"} {TCL LOOKUP INDEX {front key} x}
        option -front {
            value FRONT
            type dict
            summary {The metadata: title, author, and lang.}
            description {
                A dict with the keys `title`, `author`, `lang` (a language tag, `en` by default), and `modified` (the date of `dcterms:modified`). The other keys of the front matter of `book` are allowed and have no use here.
            }
        }
    }
    subcommand markdown {
        synopsis {ztcl::typeset markdown DOC TEXT -fonts FONTS ?-style STYLE? ?-run PREFIX?}
        summary {Lays out Markdown text into new pages of a PDF document and gives a dict of counts.}
        description {
            Lays out TEXT into new pages at the end of the `ztcl::pdf` document DOC, with justified and hyphenated paragraphs. The Markdown has headings, paragraphs, emphasis, code, links, lists, code blocks, and block quotes, and these additions:

            - `> [!NOTE]`, `> [!HINT]`, `> [!WARNING]`, and `> [!MISSING]` start an aside with a label;
            - `{#id}` at the end of a heading names it, and `[](#id)` is a cross reference with the number of the target;
            - `{^term}` is an entry of the index, and the index pages come after the text;
            - a code block with the info string `tcl run` or `sh run` runs through `-run`.
            - inline HTML: `<kbd>` is a key in a frame, `<sup>` and `<sub>` are smaller raised or lowered text, `<br>` is a line break, and `<code>`, `<em>`, `<i>`, `<strong>`, and `<b>` are the spans of those names; another tag goes away with a message, and its text stays;
            - a list in a list in a list keeps each level.

            The result is a dict: `pages`, `lines`, `hyphens`, `overfull` (lines wider than the text), `loose` (lines with a ratio above 1), `code_wide` (code lines wider than the text after the wrap), `short_pages` (pages that end 4 or more lines short inside a chapter), `ragged` (lines of a justified paragraph set ragged because they were too loose), `checked` (the blocks that ran), `widest_code`, and `messages`, a list of text lines such as the report of a failed block. An empty TEXT adds no page.
        }
        returns {A dict of counts and messages.}
        see {{ztcl::typeset book} ztcl::pdf}
        argument DOC {
            type handle
            summary {A document of `ztcl::pdf create`.}
        }
        argument TEXT {
            type string
            summary {The Markdown text.}
        }
        example {dict get [ztcl::typeset markdown $doc "# Title\n\nA paragraph of *text*." -fonts $fonts] pages} 1
        example {ztcl::pdf pages $doc} 1
        example {dict get [ztcl::typeset markdown $doc "" -fonts $fonts] pages} 0
        error {ztcl::typeset markdown $doc "Hi"} {wrong # args: should be "ztcl::typeset markdown doc text -fonts dict ?-style dict? ?-run prefix?"} {TCL WRONGARGS}
        error {ztcl::typeset markdown nodoc "Hi" -fonts $fonts} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::typeset markdown $doc "Hi" -fonts $fonts -bogus 1} {unknown option "-bogus": the options are -fonts, -style, -run} {TCL LOOKUP INDEX option -bogus}
        option -fonts {
            value FONTS
            type dict
            summary {The fonts of the faces: fonts of the PDF document.}
            description {
                A dict from a face to a font number of `ztcl::pdf font` of DOC. The faces are `serif`, `italic`, `bold`, `bolditalic`, `sans`, `sansbold`, `mono`, and `monobold`. Only `serif` is required, and each other face falls back to a near face. The option is required.
            }
            example {dict get [ztcl::typeset markdown $doc "Text." -fonts $fonts] lines} 1
            error {ztcl::typeset markdown $doc "Hi" -fonts {}} {-fonts needs at least the key serif} {ZTCL TYPESET FONTS}
            error {ztcl::typeset markdown $doc "Hi" -fonts notadict} {the -fonts value is not a dict} {ZTCL TYPESET VALUE}
            error {ztcl::typeset markdown $doc "Hi" -fonts {serif 9}} {there is no font 9} {ZTCL PDF INDEX}
        }
        option -style {
            value STYLE
            type dict
            summary {Changes the size of the page, the margins, and the sizes of the text.}
            description {
                A dict with any of these keys, in points where a key is a size: `page_w`, `page_h`, `inner`, `outer`, `top` (to the first baseline), `lines` (on a page, from 4 to 200), `leading`, `size`, `indent`, `code_size`, `code_leading`, `code_pad`, `mono_scale`, `h1_size`, `h2_size`, `h3_size`, `head_size`, `tolerance`, `hyphen_penalty`, `expansion` (the share of its width that a word of the text font can get wider or narrower to fill a line, 0 by default and at most 0.1; 0.02 is a good value), `first_folio`, and `chapter_word`.
            }
            example {dict get [ztcl::typeset markdown $doc "Hi" -fonts $fonts -style {size 12}] pages} 1
            error {ztcl::typeset markdown $doc "Hi" -fonts $fonts -style {bogus 1}} {unknown style key "bogus"} {TCL LOOKUP INDEX {style key} bogus}
            error {ztcl::typeset markdown $doc "Hi" -fonts $fonts -style {lines 0}} {lines is from 4 to 200} {ZTCL TYPESET VALUE}
            error {ztcl::typeset markdown $doc "Hi" -fonts $fonts -style notadict} {the -style value is not a dict} {ZTCL TYPESET VALUE}
        }
        option -run {
            value PREFIX
            type {command prefix}
            summary {Runs the code blocks of tcl run and sh run, and checks their output.}
            description {
                For each code block with the info string `tcl run` or `sh run`, the command PREFIX runs with two more words, the language and the code, and its result is the output. A `tcl run` block compares its output with the `output` block after it, and a `sh run` block compares the output of each `$ ` line with the lines after it. Add `glob` to the info string to make `*` match any text. A difference or an error of PREFIX goes in `messages`. With no `-run` the blocks do not run.
            }
            example {proc run {lang code} { return "[uplevel #0 $code]\n" }; dict get [ztcl::typeset markdown $doc "```tcl run\nexpr {1+1}\n```\n\n```output\n3\n```\n" -fonts $fonts -run run] messages} {{markdown:1: the output of the tcl block differs.} {--- expected} 3 {--- got} 2}
            example {dict get [ztcl::typeset markdown $doc "```tcl run\nexpr {1+1}\n```\n\n```output\n2\n```\n" -fonts $fonts -run run] checked} 1
            error {ztcl::typeset markdown $doc "Hi" -fonts $fonts -run} {wrong # args: should be "ztcl::typeset markdown doc text -fonts dict ?-style dict? ?-run prefix?"} {TCL WRONGARGS}
        }
    }

    subcommand book {
        synopsis {ztcl::typeset book DOC CHAPTERS -fonts FONTS ?-style STYLE? ?-run PREFIX? ?-front FRONT? ?-pdfa LEVEL?}
        summary {Lays out a list of Markdown chapters into new pages of a PDF document.}
        description {
            The same as `markdown` for a list of chapters. Each chapter is a list `{name number text ?images? ?kind?}`: the name for the messages, the chapter number (0 for none), and the Markdown text. A fifth element, `kind`, is `chapter` (the default) or `part`. A part is one page with "PART" and its number in roman numerals, and its text is the title of the part. The chapters after it are inside the part in the contents and in the bookmarks. A fourth element, `images`, is a dict of the path of each figure in the Markdown (`![caption](path)` alone on a line) and the bytes of its file: PNG, JPEG, or SVG. A figure is set at its natural size (1 px is 0.75 pt), no wider than the text and no taller than half the text of a page, with the caption "Figure N.M" and the text of the Markdown. An SVG figure is drawn as vectors: the reader takes `rect`, `line`, `circle`, `path` (M, L, H, V, C, Z), `text`, `g`, and an `image` with a PNG or a JPEG in a `data:` address. A `style` sheet has rules for a tag or for one class, such as `.name { fill: #fff }`, and a `clip-path` takes the same shapes. A tag, an attribute, a color, or a rule that the page does not show is a message with the line, the file, and its name. A figure with no file is a message too. Each chapter starts on a new page, and the cross references work across the chapters. A link to the file of another chapter, such as `[text](two.md)`, or to a heading of it, `two.md#slug` or `#id`, goes to its place in the book with "(page N)" after its text. A link to nothing in the book is a message. A link outside the book shows its URL after its text when the text is not the URL. A heading never ends a page: it stays with the first lines after it. An unknown cross reference goes in `messages`.

            The options are the ones of `markdown`, `-front`, and `-pdfa`. `-front` is a dict with the keys `title`, `subtitle`, `author`, `publisher`, `edition`, and `notice`. With it, the book starts with 4 pages: the half title, a blank page, the title page, and the copyright page with the lines of `notice` at its foot. The style key `recto 1` starts each part and each chapter on a right-hand page (an odd folio), with a blank page before it when necessary. The book of ztcl (`book/build.tcl`) is made with this command.
        }
        returns {A dict of counts and messages, as for `markdown`.}
        see {{ztcl::typeset markdown} ztcl::pdf}
        argument DOC {
            type handle
            summary {A document of `ztcl::pdf create`.}
        }
        argument CHAPTERS {
            type list
            summary {A list of chapters, each a list `{name number text ?images? ?kind?}`.}
        }
        example {dict get [ztcl::typeset book $doc {{intro 1 "# Intro\n\nText."} {more 2 "# More\n\nText."}} -fonts $fonts] pages} 2
        example {dict get [ztcl::typeset book $doc {{a 1 "# A\n\nSee [](#zzz)."}} -fonts $fonts] messages} {{unknown cross reference "#zzz"}}
        example {dict get [ztcl::typeset book $doc {} -fonts $fonts] pages} 0
        error {ztcl::typeset book $doc {{intro 1}} -fonts $fonts} {a chapter is a list of {name number text ?images? ?kind?}} {ZTCL TYPESET VALUE}
        error {ztcl::typeset book $doc {{x 0 T {} volume}} -fonts $fonts} {the kind of a chapter is chapter or part} {ZTCL TYPESET VALUE}
        error {ztcl::typeset book $doc {} -fonts $fonts -front {isbn 1}} {unknown front key "isbn"} {TCL LOOKUP INDEX {front key} isbn}
        example {dict get [ztcl::typeset book $doc {{p 0 Start {} part} {a 1 "# A\n\nText."}} -fonts $fonts -style {recto 1}] pages} 3
        error {ztcl::typeset book $doc {{intro x "Hi"}} -fonts $fonts} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {ztcl::typeset book $doc {{a 1 "# A"}} -fonts {}} {-fonts needs at least the key serif} {ZTCL TYPESET FONTS}
        error {ztcl::typeset book $doc} {wrong # args: should be "ztcl::typeset book doc chapters -fonts dict ?-style dict? ?-run prefix? ?-front dict? ?-pdfa level?"} {TCL WRONGARGS}
        option -style {
            type {dict}
            summary {Changes the size of the page, the margins, and the sizes of the text.}
        }
        option -run {
            type {flag}
            summary {Runs the code blocks of tcl run and sh run, and checks their output.}
        }
        option -front {
            type {dict}
            summary {Sets the front matter: the keys `title`, `subtitle`, `author`, `publisher`, `edition`, and `notice`.}
        }
        option -pdfa {
            value LEVEL
            type string
            summary {Makes the document a PDF/A file, as the option of `ztcl::pdf bytes` does.}
            description {
                LEVEL is `2b`. Each later `ztcl::pdf bytes` of the document writes PDF/A-2b.
            }
            error {ztcl::typeset book $doc {} -fonts $fonts -pdfa 3} {unknown PDF/A level "3": the level is 2b} {TCL LOOKUP INDEX level 3}
        }
    }
}
