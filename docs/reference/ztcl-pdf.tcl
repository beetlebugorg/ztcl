# The command reference: ztcl::pdf. The format is in
# docs/dev/reference-format.md.

command ztcl::pdf {
    area ztcl
    since 1.0.0-beta.1
    flags {--allow file,channels,random}
    setup {
        package require ztcl::pdf
        # The check runs in a folder zig-out/refdoc-run/N of the repository,
        # so the fonts and images of the repository are three folders up.
        proc slurp {path} { set f [open $path rb]; set data [read $f]; close $f; return $data }
        set serif [slurp ../../../book/fonts/SourceSerif4-Regular.ttf]
        # A variable font of four glyphs, with the axis wght from 100 to 900.
        set vary [slurp ../../../src/typeset/data/vary-test.ttf]
        # A font of nine glyphs with CFF outlines.
        set otf [slurp ../../../src/typeset/data/cff-test.otf]
        set png [slurp ../../../docs/images/pdf/labels.png]
        set doc [ztcl::pdf create]
        set font [ztcl::pdf font $doc $serif]
        set page [ztcl::pdf page $doc]
        # A file to read: two pages, text, a link, and a title.
        set w [ztcl::pdf create]
        set p0 [ztcl::pdf page $w 300 200]
        ztcl::pdf page $w
        set wf [ztcl::pdf font $w $serif]
        ztcl::pdf text $w $p0 $wf 14 20 160 "Field notes"
        ztcl::pdf text $w $p0 $wf 10 20 130 "The river was high in May." -color {0 0 1}
        ztcl::pdf link $w $p0 10 10 60 30 -uri https://example.com/
        ztcl::pdf info $w Title "Field notes"
        set file [ztcl::pdf bytes $w]
        set rd [ztcl::pdf open $file]
    }
    synopsis {ztcl::pdf SUBCOMMAND ?ARG ...?}
    summary {Makes a PDF document with pages, text in embedded TrueType and OpenType fonts, paths, clips, transforms, gradients, transparency, images, links, an outline, and the document information, and reads the objects, pages, and streams of a PDF file.}
    description {
        Makes PDF 1.7 files in memory. A script makes a document with `create`, adds fonts, pages, and images, draws on the pages, and gets the bytes of the file with `bytes`. Load the module with `package require ztcl::pdf`.

        Reads PDF files of each version from 1.0 to 2.0 with `open`. A script gets the facts of the file with `status`, the size and the boxes of a page with `pageinfo`, any object with `get`, and the data of a stream with `stream`. The reader repairs a file with a damaged table of cross references, as other readers do. An encrypted file of the standard security handler opens with its password: RC4 of 40 to 128 bits, AES-128, and AES-256. A document of `open` changes with `set`, `new`, and the commands of the pages, and `bytes` writes it in full or as an incremental update. The commands that draw, such as `text`, `rect`, and `place`, draw on the pages of a file of `open` too, and `page` adds a page at its end. A document of `create` takes the form of a file at its first command of `open`, such as `set` or `extract`. Then it changes as a file of `open`, and `dest`, `outline`, a link to a name, and `ztcl::typeset book` need a document of `create` that no such command changed.

        The reader is made for files from anywhere. It runs no script of a file and opens no other file. Each document keeps its objects until `delete`, a stream has at most 1 GiB once decoded, and the nesting of arrays and dictionaries has a limit. A damaged file gives a document or an error, never a crash: the reader is fuzzed with damaged files.

        The module needs no capability, except `random` for the keys of an encrypted file of `bytes`, and reads or writes no file: a script gives it the bytes of each font and image, and writes the bytes of the PDF to a channel of its own. The native builds and `ztcl-shell.wasm` have the module, and `ztcl.wasm` does not.

        A document has a handle such as `pdf0`, of `create` or of `open`. A page, a font, and an image have a number in their document, from 0. The commands that draw take that number of a page, and the commands of `open`, such as `pageinfo` and `extract`, take the number of a page from 1. The coordinates are in points (1/72 inch) from the lower-left corner of the page. A text position is the left end of the baseline. A color is a list of three numbers from 0 to 1, red, green, and blue: `{0.1 0.2 0.5}`.

        Each font goes into the file as a subset with only the glyphs that the document uses, with the widths and a map back to Unicode, so a reader can copy and search the text. The streams are compressed with Flate unless `create -compress 0`. The same calls give the same bytes.

        A font or an image has at most 64 MiB, and a document has at most 100,000 pages. The glyphs of a font with CFF outlines run at most 65,536 charstring operators and 64 for each byte of its font program in one file. A subcommand name has no short form.

        The examples of this page run with `--allow file,channels,random`. The setup reads a font and an image of the repository, and makes the document `$doc` with the font `$font` and the page `$page`.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 4,096 bytes of a font, an image, or the output, one for each 256 bytes of text, and one for each 64 charstring operators and each 64 bytes of the tables of a font with CFF outlines.}
    page modules/pdf/
    see {ztcl::typeset binary}
    example {ztcl::pdf text $doc $page $font 24 72 760 "Hello, PDF"} 124.056
    example {string range [ztcl::pdf bytes $doc] 0 7} %PDF-1.7
    example {ztcl::pdf pages $doc} 1
    example {ztcl::pdf pages $rd} 2
    error {ztcl::pdf crea} {unknown subcommand "crea": must be annotate, annotations, annotdelete, annotset, bytes, clip, create, delete, dest, display, extract, font, get, group, image, info, insert, line, link, mask, measure, metadata, move, new, open, outline, page, pageinfo, pages, pageset, path, place, rect, remove, restore, save, search, set, shading, status, stream, text, or transform} {TCL LOOKUP SUBCOMMAND crea} -note {A subcommand has no short form.}
    error {ztcl::pdf} {wrong # args: should be "ztcl::pdf create|open|font|page|text|measure|rect|line|path|save|restore|transform|clip|shading|group|mask|image|place|link|dest|outline|info|bytes|pages|pageinfo|status|get|stream|extract|display|search|set|new|insert|remove|move|pageset|metadata|annotations|annotate|annotset|annotdelete|delete ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::pdf pages nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}
    error {ztcl::pdf dest $rd top 0 1 1} {the document "pdf2" is in the form of a file, and the command needs a document of create that no command of open changed} {ZTCL PDF READONLY}

    subcommand create {
        synopsis {ztcl::pdf create ?-compress BOOLEAN?}
        summary {Makes a new empty document and gives its handle.}
        description {
            Makes a document with no page, no font, and no image. The handle is `pdf` and a number that goes up with each new document of the interpreter. Free the document with `delete`.
        }
        returns {The handle of the document, such as `pdf1`.}
        see {{ztcl::pdf delete} {ztcl::pdf bytes}}
        example {set d [ztcl::pdf create]; ztcl::pdf pages $d} 0
        example {string match pdf* $d} 1
        error {ztcl::pdf create -bogus 1} {unknown option "-bogus": the options are -compress} {TCL LOOKUP INDEX option -bogus}
        error {ztcl::pdf create -compress} {wrong # args: should be "ztcl::pdf create ?-compress bool?"} {TCL WRONGARGS}
        option -compress {
            value BOOLEAN
            type boolean
            default 1
            summary {Compresses the streams of the file with Flate.}
            description {
                With a false value the streams of the file stay as plain text, to read the file in a text editor. With a true value each stream of more than 64 bytes is compressed. The value is a boolean of Tcl, so `no`, `false`, and `off` are false too.
            }
            example {set u [ztcl::pdf create -compress 0]; ztcl::pdf page $u; regexp FlateDecode [ztcl::pdf bytes $u]} 0
            example {regexp FlateDecode [ztcl::pdf bytes $w]} 1 -note {A stream of 64 bytes or less stays plain: Flate makes a short stream longer.}
            error {ztcl::pdf create -compress maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
    }

    subcommand font {
        synopsis {ztcl::pdf font DOC BYTES ?-axes LIST?}
        summary {Adds a TrueType or OpenType font to a document and gives its number.}
        description {
            Reads a TrueType or OpenType font from the bytes of its file and adds it to the document. The first font has the number 0. The outlines are those of TrueType (a `.ttf` file) or of CFF, the PostScript outlines (an `.otf` file). A font with CFF2 outlines or a font collection gives the error `ZTCL PDF UNSUPPORTED`.

            A variable font, such as Inter, gives one instance of its design space: by default the default instance of the font, and with `-axes` the instance at the values of its axes. The document embeds the instance as a font with no variations, with the outlines and the advances of that point.

            Read the file with a channel in binary mode, such as `open $path rb`. The same bytes added twice give two fonts.
        }
        returns {The number of the font in the document.}
        see {{ztcl::pdf text} {ztcl::pdf measure} {ztcl::typeset font load}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument BYTES {
            type {byte string}
            summary {The bytes of a .ttf or .otf file.}
        }
        option -axes {
            value LIST
            type list
            summary {The values of the axes of a variable font, as pairs of a tag and a number.}
            description {
                Each pair names an axis of the fvar table of the font, such as `wght` for the weight or `wdth` for the width, and gives a value in the units of the axis, such as 700. A value outside the range of the axis takes the nearest end. An axis that LIST leaves out keeps its default. A font with no variations takes no axes.
            }
            example {set bold [ztcl::pdf font $doc $vary -axes {wght 900}]; ztcl::pdf measure $doc $bold 10 A} 6.8 -note {The A of the font has an advance of 600 units at the default weight and 680 at 900.}
            error {ztcl::pdf font $doc $vary -axes {wdth 50}} {an axis of -axes is not an axis of the font} {ZTCL PDF AXIS}
            error {ztcl::pdf font $doc $serif -axes {wght 700}} {an axis of -axes is not an axis of the font} {ZTCL PDF AXIS}
            error {ztcl::pdf font $doc $vary -axes wght} {the axes are a list of tags and values, such as {wght 700}} {ZTCL PDF AXIS}
        }
        example {ztcl::pdf font $doc $serif} 1 -note {The setup added the font 0.}
        example {set cff [ztcl::pdf font $doc $otf]; ztcl::pdf measure $doc $cff 10 A} 6.0 -note {A font with CFF outlines. Its A has an advance of 600 units of 1,000.}
        error {ztcl::pdf font $doc abc} {the font is not a valid TrueType or OpenType font} {ZTCL PDF FONT}
        error {ztcl::pdf font nodoc $serif} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::pdf font $doc} {wrong # args: should be "ztcl::pdf font doc bytes ?-axes list?"} {TCL WRONGARGS}
    }

    subcommand page {
        synopsis {ztcl::pdf page DOC ?WIDTH HEIGHT?}
        summary {Adds a page to a document and gives its number.}
        description {
            Adds a page at the end of the document. The first page has the number 0. On a file of `open` the page goes at the end of its page tree. With no size the page is A4, 595.276 by 841.89 points. US Letter is 612 by 792. Each side is from 1 to 14,400 points.
        }
        returns {The number of the page.}
        see {{ztcl::pdf pages}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument WIDTH {
            type number
            optional
            default 595.276
            summary {The width in points.}
        }
        argument HEIGHT {
            type number
            optional
            default 841.89
            summary {The height in points.}
        }
        example {ztcl::pdf page $doc} 1 -note {The setup added the page 0.}
        example {ztcl::pdf page $doc 612 792} 2
        example {ztcl::pdf pages $doc} 3
        error {ztcl::pdf page $doc 0 792} {a page side is from 1 to 14400 points} {ZTCL PDF NUMBER}
        error {ztcl::pdf page $doc 1e9 792} {the number 1000000000 is outside the range of a PDF} {ZTCL PDF NUMBER}
        error {ztcl::pdf page $doc 612} {wrong # args: should be "ztcl::pdf page doc ?width height?"} {TCL WRONGARGS}
    }

    subcommand text {
        synopsis {ztcl::pdf text DOC PAGE FONT SIZE X Y STRING ?-color RGB? ?-ligatures BOOLEAN?}
        summary {Shows a line of text on a page and gives its width.}
        description {
            Shows STRING in FONT at SIZE points, with the left end of its baseline at X and Y. The text has the kerning of the font, and its ligatures such as `fi` and `fl` unless `-ligatures 0`. The width is the same as the result of `measure`.

            The text is one line: `text` does not break it. Use `ztcl::typeset break` for a paragraph. An empty STRING gives 0.0.

            On a file of `open`, PAGE is the number of a page of the file from 0, and the text goes on that page over its content. The next command of `open`, such as `extract` or `bytes`, puts it in the objects of the file, with a subset of the glyphs of each font since the last such command.
        }
        returns {The width of the text in points.}
        see {{ztcl::pdf measure} {ztcl::typeset break}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument FONT {
            type integer
            summary {A font number of the document.}
        }
        argument SIZE {
            type number
            summary {The size of the font in points.}
        }
        argument X {
            type number
            summary {The x of the left end of the baseline.}
        }
        argument Y {
            type number
            summary {The y of the baseline.}
        }
        argument STRING {
            type string
            summary {The text.}
        }
        example {ztcl::pdf text $doc $page $font 12 72 700 Hello} 31.764
        example {ztcl::pdf text $doc $page $font 12 72 700 ""} 0.0
        example {set e [ztcl::pdf open $file]; ztcl::pdf text $e 0 [ztcl::pdf font $e $serif] 12 20 40 Added; string match *Added [ztcl::pdf extract $e 1]} 1
        error {ztcl::pdf text $doc 9 $font 12 72 700 Hi} {there is no page 9} {ZTCL PDF INDEX}
        error {ztcl::pdf text $doc $page 9 12 72 700 Hi} {there is no font 9} {ZTCL PDF INDEX}
        error {ztcl::pdf text $doc x $font 12 72 700 Hi} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {ztcl::pdf text $doc $page $font 12 72 700 Hi -bogus 1} {unknown option "-bogus": the options are -color, -ligatures} {TCL LOOKUP INDEX option -bogus}
        error {ztcl::pdf text $doc $page $font 12 72} {wrong # args: should be "ztcl::pdf text doc page font size x y string ?-color rgb? ?-ligatures bool?"} {TCL WRONGARGS}
        option -color {
            value RGB
            type {list of 3 numbers from 0 to 1}
            default {0 0 0}
            summary {The color of the text.}
            description {Red, green, and blue, each from 0 to 1. The default is black.}
            example {ztcl::pdf text $doc $page $font 12 72 680 Hi -color {0.8 0 0}} 14.172
            error {ztcl::pdf text $doc $page $font 12 72 700 Hi -color {2 0 0}} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
            error {ztcl::pdf text $doc $page $font 12 72 700 Hi -color {1 0}} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
        }
        option -ligatures {
            value BOOLEAN
            type boolean
            default 1
            summary {Uses the ligatures of the font, such as fi and fl.}
            description {With a false value each letter is its own glyph. The width can change, since a ligature has its own width.}
            example {ztcl::pdf text $doc $page $font 12 72 660 office} 32.508
            example {ztcl::pdf text $doc $page $font 12 72 640 office -ligatures 0} 33.78
            error {ztcl::pdf text $doc $page $font 12 72 700 Hi -ligatures x} {expected boolean value but got "x"} {TCL VALUE NUMBER}
        }
    }

    subcommand measure {
        synopsis {ztcl::pdf measure DOC FONT SIZE STRING}
        summary {Gives the width of a string in a font of a document.}
        description {
            Gives the width of STRING in FONT at SIZE points, with the kerning and the ligatures of `text`. It draws no text. The width is in proportion to SIZE. A script uses it to place text, such as at the right edge or in the middle of a line.
        }
        returns {The width in points, a float.}
        see {{ztcl::pdf text} {ztcl::typeset font measure}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument FONT {
            type integer
            summary {A font number of the document.}
        }
        argument SIZE {
            type number
            summary {The size in points.}
        }
        argument STRING {
            type string
            summary {The text.}
        }
        example {ztcl::pdf measure $doc $font 12 Hello} 31.764
        example {ztcl::pdf measure $doc $font 24 Hello} 63.528
        example {ztcl::pdf measure $doc $font 12 ""} 0.0
        example {set w [ztcl::pdf measure $doc $font 12 Total]; ztcl::pdf text $doc $page $font 12 [expr {523 - $w}] 100 Total} 29.928 -note {Text that ends at the right margin, x = 523.}
        error {ztcl::pdf measure $doc 5 12 Hi} {there is no font 5} {ZTCL PDF INDEX}
        error {ztcl::pdf measure $doc $font x Hi} {expected number but got "x"} NONE
        error {ztcl::pdf measure $doc $font} {wrong # args: should be "ztcl::pdf measure doc font size string"} {TCL WRONGARGS}
    }

    subcommand rect {
        synopsis {ztcl::pdf rect DOC PAGE X Y WIDTH HEIGHT ?-fill RGB?}
        summary {Fills a rectangle on a page.}
        description {
            Fills the rectangle with its lower-left corner at X and Y. The rectangle has no outline: draw one with `path` and `-stroke`. A shape drawn later goes over the ones before it, so a background goes first.
        }
        returns {An empty string.}
        see {{ztcl::pdf line} {ztcl::pdf path}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument X {
            type number
            summary {The x of the lower-left corner.}
        }
        argument Y {
            type number
            summary {The y of the lower-left corner.}
        }
        argument WIDTH {
            type number
            summary {The width in points.}
        }
        argument HEIGHT {
            type number
            summary {The height in points.}
        }
        example {ztcl::pdf rect $doc $page 72 72 100 50} {}
        error {ztcl::pdf rect $doc $page 72 72 100} {wrong # args: should be "ztcl::pdf rect doc page x y width height ?-fill rgb?"} {TCL WRONGARGS}
        error {ztcl::pdf rect $doc $page 72 72 100 50 -stroke {0 0 0}} {unknown option "-stroke": the options are -fill} {TCL LOOKUP INDEX option -stroke}
        error {ztcl::pdf rect $doc 5 72 72 100 50} {there is no page 5} {ZTCL PDF INDEX}
        option -fill {
            value RGB
            type {list of 3 numbers from 0 to 1}
            default {0 0 0}
            summary {The color of the rectangle.}
            description {Red, green, and blue, each from 0 to 1. The default is black.}
            example {ztcl::pdf rect $doc $page 72 700 451 20 -fill {0.9 0.9 0.9}} {}
            error {ztcl::pdf rect $doc $page 72 72 100 50 -fill red} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
        }
    }

    subcommand line {
        synopsis {ztcl::pdf line DOC PAGE X0 Y0 X1 Y1 ?-width W? ?-color RGB?}
        summary {Strokes a straight line on a page.}
        description {
            Strokes a line from X0, Y0 to X1, Y1.
        }
        returns {An empty string.}
        see {{ztcl::pdf rect}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument X0 {
            type number
            summary {The x of the start.}
        }
        argument Y0 {
            type number
            summary {The y of the start.}
        }
        argument X1 {
            type number
            summary {The x of the end.}
        }
        argument Y1 {
            type number
            summary {The y of the end.}
        }
        example {ztcl::pdf line $doc $page 72 100 523 100} {}
        error {ztcl::pdf line $doc $page 72 100 523} {wrong # args: should be "ztcl::pdf line doc page x0 y0 x1 y1 ?-width w? ?-color rgb?"} {TCL WRONGARGS}
        error {ztcl::pdf line $doc 5 72 100 523 100} {there is no page 5} {ZTCL PDF INDEX}
        option -width {
            value W
            type number
            default 1
            summary {The width of the line in points.}
            description {The width of the stroke, 0 or more. A width of 0 is the thinnest line that the reader can show.}
            example {ztcl::pdf line $doc $page 72 90 523 90 -width 0.5} {}
            example {ztcl::pdf line $doc $page 72 80 523 80 -width 0} {}
            error {ztcl::pdf line $doc $page 72 100 523 100 -width -1} {a line width is 0 or more} {ZTCL PDF NUMBER}
        }
        option -color {
            value RGB
            type {list of 3 numbers from 0 to 1}
            default {0 0 0}
            summary {The color of the line.}
            description {Red, green, and blue, each from 0 to 1. The default is black.}
            example {ztcl::pdf line $doc $page 72 70 523 70 -color {0 0 1}} {}
            error {ztcl::pdf line $doc $page 72 70 523 70 -color {0 0}} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
        }
    }

    subcommand path {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf path DOC PAGE DATA ?-fill RGB? ?-stroke RGB? ?-width W? ?-cap CAP? ?-join JOIN? ?-miter LIMIT? ?-dash LIST? ?-dashoffset N? ?-rule RULE? ?-opacity A? ?-fillopacity A? ?-strokeopacity A? ?-blend MODE? ?-paint SHADING?}
        summary {Fills or strokes a path of SVG path data on a page.}
        description {
            DATA is the path data of SVG: the commands `M`, `L`, `H`, `V`, `C`, `S`, `Q`, `T`, `A`, and `Z`, and their relative forms in lower case. The points are in the coordinates of the page, with y up, through the matrix of `transform`. A quadratic curve and an arc go into the file as cubic curves of the same shape.

            The path fills with `-fill` or with a gradient of `-paint`, strokes with `-stroke`, or does both, with the fill under the stroke. With none of them, it fills in black. Each option holds for this path only: the path is drawn between `q` and `Q`. An empty DATA draws nothing.
        }
        returns {An empty string.}
        see {{ztcl::pdf clip} {ztcl::pdf transform} {ztcl::pdf shading} {ztcl::pdf rect}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument DATA {
            type {SVG path data}
            summary {The path, such as `M 72 72 L 200 72 L 136 180 Z`.}
        }
        example {ztcl::pdf path $doc $page {M 72 72 L 200 72 L 136 180 Z} -fill {0 0.5 1}} {}
        example {ztcl::pdf path $doc $page {M 300 100 a 50 50 0 1 1 100 0 a 50 50 0 1 1 -100 0 z} -stroke {0 0 0} -width 2} {} -note {A circle as two arcs.}
        example {ztcl::pdf path $doc $page {}} {}
        error {ztcl::pdf path $doc $page {M 72 72 L 200}} {the path data is not valid at index 13} {ZTCL PDF PATH}
        error {ztcl::pdf path $doc $page {L 72 72}} {the path data is not valid at index 0} {ZTCL PDF PATH} -note {A path starts with a move.}
        error {ztcl::pdf path $doc $page {M 1e9 0}} {a number of the path data at index 7 is outside the range of a PDF} {ZTCL PDF NUMBER}
        error {ztcl::pdf path $doc $page} {wrong # args: should be "ztcl::pdf path doc page data ?-fill rgb? ?-stroke rgb? ?-width w? ?-cap butt|round|square? ?-join miter|round|bevel? ?-miter limit? ?-dash list? ?-dashoffset n? ?-rule nonzero|evenodd? ?-opacity a? ?-fillopacity a? ?-strokeopacity a? ?-blend mode? ?-paint shading?"} {TCL WRONGARGS}
        error {ztcl::pdf path $doc 5 {M 0 0}} {there is no page 5} {ZTCL PDF INDEX}
        option -fill {
            value RGB
            type {list of 3 numbers from 0 to 1}
            summary {The color of the inside of the path.}
            description {Red, green, and blue, each from 0 to 1. An open subpath fills as if it were closed.}
            example {ztcl::pdf path $doc $page {M 72 300 H 172 V 400 Z} -fill {1 0 0}} {}
            error {ztcl::pdf path $doc $page {M 0 0} -fill red} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
        }
        option -stroke {
            value RGB
            type {list of 3 numbers from 0 to 1}
            summary {The color of the outline of the path.}
            description {Red, green, and blue, each from 0 to 1. With `-stroke` and no `-fill` the path has no fill.}
            example {ztcl::pdf path $doc $page {M 72 300 H 172 V 400 Z} -stroke {0 0 1}} {}
            error {ztcl::pdf path $doc $page {M 0 0} -stroke {0 0}} {a color is a list of 3 numbers from 0 to 1} {ZTCL PDF COLOR}
        }
        option -width {
            value W
            type number
            default 1
            summary {The width of the stroke in points.}
            description {0 or more. A width of 0 is the thinnest line that the reader can show.}
            example {ztcl::pdf path $doc $page {M 72 500 H 300} -stroke {0 0 0} -width 4} {}
            error {ztcl::pdf path $doc $page {M 0 0} -width -1} {a line width is 0 or more} {ZTCL PDF NUMBER}
        }
        option -cap {
            value CAP
            type word
            default butt
            summary {The shape of the ends of an open stroke.}
            description {`butt` ends at the end point, `round` adds a half circle, and `square` adds a half square.}
            choice butt {The stroke ends at the end point.}
            choice round {A half circle around the end point.}
            choice square {A half square around the end point.}
            example {ztcl::pdf path $doc $page {M 72 520 H 300} -stroke {0 0 0} -width 8 -cap round} {}
            error {ztcl::pdf path $doc $page {M 0 0} -cap flat} {bad cap "flat": must be butt, round, or square} {TCL LOOKUP INDEX cap flat}
        }
        option -join {
            value JOIN
            type word
            default miter
            summary {The shape of the corners of a stroke.}
            description {A `miter` corner is sharp up to the limit of `-miter`, a `round` corner is round, and a `bevel` corner is cut flat.}
            choice miter {A sharp corner.}
            choice round {A round corner.}
            choice bevel {A corner cut flat.}
            example {ztcl::pdf path $doc $page {M 72 560 L 120 600 L 168 560} -stroke {0 0 0} -width 8 -join round} {}
            error {ztcl::pdf path $doc $page {M 0 0} -join sharp} {bad join "sharp": must be miter, round, or bevel} {TCL LOOKUP INDEX join sharp}
        }
        option -miter {
            value LIMIT
            type number
            default 10
            summary {The limit of a sharp corner.}
            description {The ratio of the length of the point of a `miter` corner to the width of the stroke, 1 or more. A corner with a longer point is cut flat.}
            example {ztcl::pdf path $doc $page {M 72 620 L 120 640 L 168 620} -stroke {0 0 0} -width 6 -miter 2} {}
            error {ztcl::pdf path $doc $page {M 0 0} -miter 0.5} {a miter limit is 1 or more} {ZTCL PDF NUMBER}
        }
        option -dash {
            value LIST
            type {list of numbers}
            summary {The lengths of the dashes and the gaps of the stroke.}
            description {The lengths in points, in turn a dash and a gap, from the start of each subpath: at most 16 lengths of 0 or more, not all 0. An empty list is a solid stroke.}
            example {ztcl::pdf path $doc $page {M 72 680 H 300} -stroke {0 0 0} -dash {6 3}} {}
            error {ztcl::pdf path $doc $page {M 0 0} -dash {0 0}} {a dash is a list of at most 16 lengths of 0 or more, not all 0} {ZTCL PDF DASH}
        }
        option -dashoffset {
            value N
            type number
            default 0
            summary {How far into the dashes the stroke starts.}
            description {A length in points into the pattern of `-dash`.}
            example {ztcl::pdf path $doc $page {M 72 690 H 300} -stroke {0 0 0} -dash {6 3} -dashoffset 3} {}
            error {ztcl::pdf path $doc $page {M 0 0} -dashoffset x} {expected number but got "x"} {NONE}
        }
        option -rule {
            value RULE
            type word
            default nonzero
            summary {The rule for the inside of a path that crosses itself.}
            description {With `nonzero` a point is inside when the path goes around it more times one way than the other. With `evenodd` a point is inside when a ray from it crosses the path an odd number of times, so a shape inside another one is a hole.}
            choice nonzero {The nonzero winding rule.}
            choice evenodd {The even-odd rule.}
            example {ztcl::pdf path $doc $page {M 350 300 h 100 v 100 h -100 z M 375 325 h 50 v 50 h -50 z} -rule evenodd} {}
            error {ztcl::pdf path $doc $page {M 0 0} -rule odd} {bad rule "odd": must be nonzero or evenodd} {TCL LOOKUP INDEX rule odd}
        }
        option -opacity {
            value A
            type {number from 0 to 1}
            default 1
            summary {The opacity of the fill and of the stroke.}
            description {0 is clear and 1 is solid. `-fillopacity` and `-strokeopacity` after it set one of the two.}
            example {ztcl::pdf path $doc $page {M 350 450 h 100 v 100 h -100 z} -fill {1 0 0} -opacity 0.5} {}
            error {ztcl::pdf path $doc $page {M 0 0} -opacity 2} {an opacity is a number from 0 to 1} {ZTCL PDF NUMBER}
        }
        option -fillopacity {
            value A
            type {number from 0 to 1}
            default 1
            summary {The opacity of the fill.}
            description {0 is clear and 1 is solid.}
            example {ztcl::pdf path $doc $page {M 360 460 h 100 v 100 h -100 z} -fill {0 0 1} -stroke {0 0 0} -fillopacity 0.25} {}
            error {ztcl::pdf path $doc $page {M 0 0} -fillopacity -1} {an opacity is a number from 0 to 1} {ZTCL PDF NUMBER}
        }
        option -strokeopacity {
            value A
            type {number from 0 to 1}
            default 1
            summary {The opacity of the stroke.}
            description {0 is clear and 1 is solid.}
            example {ztcl::pdf path $doc $page {M 360 460 h 100 v 100 h -100 z} -stroke {0 0 0} -width 6 -strokeopacity 0.5} {}
            error {ztcl::pdf path $doc $page {M 0 0} -strokeopacity 1.5} {an opacity is a number from 0 to 1} {ZTCL PDF NUMBER}
        }
        option -blend {
            value MODE
            type word
            default normal
            summary {How the colors of the path mix with the colors under it.}
            description {The names of `mix-blend-mode` of CSS, which are the blend modes of PDF.}
            values {normal multiply screen overlay darken lighten color-dodge color-burn hard-light soft-light difference exclusion hue saturation color luminosity}
            example {ztcl::pdf path $doc $page {M 380 480 h 100 v 100 h -100 z} -fill {1 1 0} -blend multiply} {}
            error {ztcl::pdf path $doc $page {M 0 0} -blend Multiply} {bad blend "Multiply": must be normal, multiply, screen, overlay, darken, lighten, color-dodge, color-burn, hard-light, soft-light, difference, exclusion, hue, saturation, color, or luminosity} {TCL LOOKUP INDEX blend Multiply}
        }
        option -paint {
            value SHADING
            type integer
            summary {A gradient of `shading` that fills the path.}
            description {The number of a shading of the document. It fills the inside of the path in place of `-fill`, with `-rule` and `-fillopacity`. A stroke of `-stroke` goes over it.}
            example {ztcl::pdf path $doc $page {M 72 200 h 200 v 50 h -200 z} -paint [ztcl::pdf shading $doc -coords {72 0 272 0} -stops {0 {0 0 0} 1 {1 1 1}}] -stroke {0 0 0}} {}
            error {ztcl::pdf path $doc $page {M 0 0} -paint 99} {there is no shading 99} {ZTCL PDF INDEX}
        }
    }

    subcommand save {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf save DOC PAGE}
        summary {Saves the graphics state of a page.}
        description {
            Saves the matrix of `transform` and the clip of `clip`, and `restore` gives them back. Saves nest. The end of the page closes each save with no `restore`.
        }
        returns {An empty string.}
        see {{ztcl::pdf restore} {ztcl::pdf transform} {ztcl::pdf clip}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        example {ztcl::pdf save $doc $page; ztcl::pdf transform $doc $page {1 0 0 1 100 100}; ztcl::pdf rect $doc $page 0 0 10 10; ztcl::pdf restore $doc $page} {}
        error {ztcl::pdf save $doc} {wrong # args: should be "ztcl::pdf save doc page"} {TCL WRONGARGS}
        error {ztcl::pdf save $doc 5} {there is no page 5} {ZTCL PDF INDEX}
    }

    subcommand restore {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf restore DOC PAGE}
        summary {Gives back the graphics state of the last save of a page.}
        description {
            Gives back the matrix and the clip of the last `save` of the page that has no `restore` yet.
        }
        returns {An empty string.}
        see {{ztcl::pdf save}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        example {ztcl::pdf save $doc $page; ztcl::pdf restore $doc $page} {}
        error {ztcl::pdf restore $doc $page} {the page 0 has no save to restore} {ZTCL PDF STATE}
        error {ztcl::pdf restore $doc} {wrong # args: should be "ztcl::pdf restore doc page"} {TCL WRONGARGS}
    }

    subcommand transform {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf transform DOC PAGE MATRIX}
        summary {Moves, scales, turns, or skews the drawing that comes next on a page.}
        description {
            MATRIX is the list `a b c d e f`: a point x, y of the drawing that comes next goes to a x + c y + e, b x + d y + f in the coordinates before. `{1 0 0 1 TX TY}` moves, `{SX 0 0 SY 0 0}` scales, and `{cos sin -sin cos 0 0}` turns by an angle. Each matrix goes after the ones before it, up to the `restore` of a `save`. It holds for each command that draws, such as `path`, `text`, and `place`.
        }
        returns {An empty string.}
        see {{ztcl::pdf save} {ztcl::pdf restore}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument MATRIX {
            type {list of 6 numbers}
            summary {The matrix `a b c d e f`.}
        }
        example {ztcl::pdf save $doc $page; ztcl::pdf transform $doc $page {0.866 0.5 -0.5 0.866 300 300}; ztcl::pdf rect $doc $page 0 0 50 20; ztcl::pdf restore $doc $page} {} -note {A turn of 30 degrees around the point 300, 300.}
        error {ztcl::pdf transform $doc $page {1 0 0 1}} {a matrix is a list of 6 numbers: a b c d e f} {ZTCL PDF MATRIX}
        error {ztcl::pdf transform $doc $page} {wrong # args: should be "ztcl::pdf transform doc page matrix"} {TCL WRONGARGS}
    }

    subcommand clip {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf clip DOC PAGE DATA ?-rule RULE?}
        summary {Cuts the drawing that comes next on a page to the inside of a path.}
        description {
            DATA is SVG path data, as for `path`. The drawing after it shows only inside the path and inside each clip before it, up to the `restore` of a `save`, or to the end of the page. An empty DATA hides all the drawing after it.
        }
        returns {An empty string.}
        see {{ztcl::pdf path} {ztcl::pdf save}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument DATA {
            type {SVG path data}
            summary {The path of the clip.}
        }
        example {ztcl::pdf save $doc $page; ztcl::pdf clip $doc $page {M 100 100 a 50 50 0 1 1 100 0 a 50 50 0 1 1 -100 0 z}; ztcl::pdf rect $doc $page 100 100 100 50 -fill {0 0.6 0}; ztcl::pdf restore $doc $page} {} -note {A half disk: the rectangle shows inside the circle.}
        error {ztcl::pdf clip $doc $page {M 0 0 X}} {the path data is not valid at index 6} {ZTCL PDF PATH}
        error {ztcl::pdf clip $doc $page} {wrong # args: should be "ztcl::pdf clip doc page data ?-rule nonzero|evenodd?"} {TCL WRONGARGS}
        option -rule {
            value RULE
            type word
            default nonzero
            summary {The rule for the inside of a path that crosses itself.}
            description {As `-rule` of `path`.}
            choice nonzero {The nonzero winding rule.}
            choice evenodd {The even-odd rule.}
            example {ztcl::pdf save $doc $page; ztcl::pdf clip $doc $page {M 0 0 h 100 v 100 h -100 z M 25 25 h 50 v 50 h -50 z} -rule evenodd; ztcl::pdf restore $doc $page} {}
            error {ztcl::pdf clip $doc $page {M 0 0} -rule odd} {bad rule "odd": must be nonzero or evenodd} {TCL LOOKUP INDEX rule odd}
        }
    }

    subcommand image {
        synopsis {ztcl::pdf image DOC BYTES}
        summary {Adds a PNG or JPEG image to a document and gives its number and size.}
        description {
            Reads a PNG or JPEG image from the bytes of its file and adds it to the document. It does not draw the image: `place` shows it on a page, once or more times. The size of the result is in pixels.

            A PNG has 8 bits for each sample and no interlace. It can be gray, RGB, a palette, or have an alpha channel. A JPEG goes into the file with no change.
        }
        returns {A list of the image number, the width, and the height in pixels.}
        see {{ztcl::pdf place}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument BYTES {
            type {byte string}
            summary {The bytes of a .png or .jpg file.}
        }
        example {ztcl::pdf image $doc $png} {0 510 660}
        example {ztcl::pdf image $doc $png} {1 510 660}
        error {ztcl::pdf image $doc abc} {the image is not a valid PNG or JPEG file} {ZTCL PDF IMAGE}
        error {ztcl::pdf image $doc} {wrong # args: should be "ztcl::pdf image doc bytes"} {TCL WRONGARGS}
    }

    subcommand shading {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf shading DOC ?-type TYPE? -coords LIST -stops LIST ?-extend LIST?}
        summary {Makes a linear or a radial gradient for `path -paint`.}
        description {
            A `linear` shading goes from the point x0, y0 to the point x1, y1 of `-coords`, with the colors of `-stops` across the lines at a right angle to it. A `radial` shading goes from the circle x0, y0, r0 to the circle x1, y1, r1. The coordinates are those of the page where a path paints with it, through the matrix of `transform` at that place.

            The result is the number of the shading in the document, from 0. One shading can paint many paths on many pages. A stop has no opacity: give the path `-fillopacity`, or put it under a `mask`.
        }
        returns {The number of the shading.}
        see {{ztcl::pdf path} {ztcl::pdf mask}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        example {string is integer [ztcl::pdf shading $doc -coords {72 0 272 0} -stops {0 {1 0 0} 1 {0 0 1}}]} 1
        example {ztcl::pdf path $doc $page {M 72 72 h 200 v 100 h -200 z} -paint [ztcl::pdf shading $doc -coords {72 0 272 0} -stops {0 {1 0 0} 0.5 {1 1 0} 1 {0 0 1}}]} {}
        error {ztcl::pdf shading $doc -coords {0 0 1 1} -extend {1 1}} {a shading needs -coords and -stops} {ZTCL PDF SHADING}
        error {ztcl::pdf shading $doc} {wrong # args: should be "ztcl::pdf shading doc ?-type linear|radial? -coords list -stops list ?-extend list?"} {TCL WRONGARGS}
        option -type {
            value TYPE
            type word
            default linear
            summary {A gradient along a line, or between two circles.}
            description {A `linear` shading has the colors in bands at a right angle to its line, as `linearGradient` of SVG. A `radial` shading has them in circles, as `radialGradient` of SVG.}
            choice linear {Shading type 2 of PDF: between two points.}
            choice radial {Shading type 3 of PDF: between two circles.}
            example {ztcl::pdf path $doc $page {M 300 300 a 50 50 0 1 1 100 0 a 50 50 0 1 1 -100 0 z} -paint [ztcl::pdf shading $doc -type radial -coords {350 300 0 350 300 50} -stops {0 {1 1 1} 1 {0 0.4 0}}]} {}
            error {ztcl::pdf shading $doc -type conic -coords {0 0 1 1} -stops {0 {0 0 0}}} {bad type "conic": must be linear or radial} {TCL LOOKUP INDEX type conic}
        }
        option -coords {
            value LIST
            type {list of numbers}
            summary {The two points or the two circles.}
            description {`x0 y0 x1 y1` for a `linear` shading, and `x0 y0 r0 x1 y1 r1` for a `radial` one, with each radius 0 or more. Offset 0 of `-stops` is at the first, and offset 1 at the second.}
            example {string is integer [ztcl::pdf shading $doc -type radial -coords {0 0 0 0 0 10} -stops {0 {1 1 1} 1 {0 0 0}}]} 1
            error {ztcl::pdf shading $doc -coords {0 0 1} -stops {0 {0 0 0}}} {the -coords of a linear shading are x0 y0 x1 y1} {ZTCL PDF SHADING}
            error {ztcl::pdf shading $doc -type radial -coords {0 0 -1 0 0 1} -stops {0 {0 0 0}}} {a radius is 0 or more} {ZTCL PDF SHADING}
        }
        option -stops {
            value LIST
            type {list of offsets and colors}
            summary {The colors of the gradient and where they are.}
            description {An offset from 0 to 1 and a color of 3 numbers from 0 to 1 for each stop, from 1 to 64 stops, with the offsets in order. Two stops at the same offset make a hard edge. Before the first stop the color is the one of the first, and after the last the one of the last.}
            example {string is integer [ztcl::pdf shading $doc -coords {0 0 100 0} -stops {0 {1 0 0} 0.5 {1 0 0} 0.5 {0 0 1} 1 {0 0 1}}]} 1 -note {A hard edge in the middle.}
            error {ztcl::pdf shading $doc -coords {0 0 1 1} -stops {0.5 {0 0 0} 0.25 {1 1 1}}} {-stops is a list of an offset from 0 to 1 and a color for each stop, from 1 to 64 stops, with offsets in order} {ZTCL PDF SHADING}
        }
        option -extend {
            value LIST
            type {list of 2 booleans}
            default {1 1}
            summary {Whether the gradient paints on past each end.}
            description {Two booleans: before the start, and after the end. Past an end that does not extend, the shading paints nothing.}
            example {string is integer [ztcl::pdf shading $doc -coords {0 0 100 0} -stops {0 {1 0 0} 1 {0 0 1}} -extend {0 0}]} 1
            error {ztcl::pdf shading $doc -coords {0 0 1 1} -stops {0 {0 0 0}} -extend 1} {-extend is a list of 2 booleans: before the start and after the end} {ZTCL PDF SHADING}
        }
    }

    subcommand group {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf group DOC PAGE begin ?-opacity A? ?-blend MODE?}
        synopsis {ztcl::pdf group DOC PAGE end}
        summary {Draws a part of a page as one picture with an opacity and a blend mode.}
        description {
            The drawing on the page from `begin` to `end` goes in a transparency group: a form of its own, which `end` paints on the page with `-opacity` and `-blend`. So two shapes of the group that overlap do not show each other through, as they do with an opacity on each one. Groups and masks nest. `bytes` and the commands of `open` fail while a page has a group or a mask with no end.
        }
        returns {An empty string.}
        see {{ztcl::pdf mask} {ztcl::pdf path}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        example {ztcl::pdf group $doc $page begin -opacity 0.5; ztcl::pdf rect $doc $page 72 72 100 100 -fill {1 0 0}; ztcl::pdf rect $doc $page 122 122 100 100 -fill {0 0 1}; ztcl::pdf group $doc $page end} {}
        error {ztcl::pdf group $doc $page end} {the page 0 has no group to end} {ZTCL PDF STATE}
        error {ztcl::pdf group $doc $page start} {bad action "start": must be begin or end} {TCL LOOKUP INDEX action start}
        error {ztcl::pdf group $doc $page} {wrong # args: should be "ztcl::pdf group doc page begin|end ?-opacity a? ?-blend mode?"} {TCL WRONGARGS}
        option -opacity {
            value A
            type {number from 0 to 1}
            default 1
            summary {The opacity of the group as a whole.}
            description {0 is clear and 1 is solid.}
            example {ztcl::pdf group $doc $page begin -opacity 0.25; ztcl::pdf group $doc $page end} {}
            error {ztcl::pdf group $doc $page begin -opacity 3} {an opacity is a number from 0 to 1} {ZTCL PDF NUMBER}
        }
        option -blend {
            value MODE
            type word
            default normal
            summary {How the group mixes with the colors under it.}
            description {A blend mode, as `-blend` of `path`.}
            values {normal multiply screen overlay darken lighten color-dodge color-burn hard-light soft-light difference exclusion hue saturation color luminosity}
            example {ztcl::pdf group $doc $page begin -blend multiply; ztcl::pdf group $doc $page end} {}
            error {ztcl::pdf group $doc $page begin -blend mix} {bad blend "mix": must be normal, multiply, screen, overlay, darken, lighten, color-dodge, color-burn, hard-light, soft-light, difference, exclusion, hue, saturation, color, or luminosity} {TCL LOOKUP INDEX blend mix}
        }
    }

    subcommand mask {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf mask DOC PAGE begin ?-type TYPE?}
        synopsis {ztcl::pdf mask DOC PAGE end}
        summary {Makes a soft mask from a drawing, for the drawing that comes after it.}
        description {
            The drawing on the page from `begin` to `end` makes the mask, and does not show. After `end` the drawing on the page shows as much as the mask at each point: fully where the mask is white (or solid, with `-type alpha`), and not at all where it is black (or clear). The mask holds up to the `restore` of a `save`, so put a `save` before the `begin`. A gradient in the mask fades the drawing.
        }
        returns {An empty string.}
        see {{ztcl::pdf group} {ztcl::pdf shading} {ztcl::pdf save}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        example {ztcl::pdf save $doc $page; ztcl::pdf mask $doc $page begin; ztcl::pdf path $doc $page {M 72 400 h 200 v 100 h -200 z} -paint [ztcl::pdf shading $doc -coords {72 0 272 0} -stops {0 {1 1 1} 1 {0 0 0}}]; ztcl::pdf mask $doc $page end; ztcl::pdf rect $doc $page 72 400 200 100 -fill {0.5 0 0.5}; ztcl::pdf restore $doc $page} {} -note {A rectangle that fades from left to right.}
        error {ztcl::pdf mask $doc $page end} {the page 0 has no mask to end} {ZTCL PDF STATE}
        error {ztcl::pdf mask $doc $page} {wrong # args: should be "ztcl::pdf mask doc page begin|end ?-type luminosity|alpha?"} {TCL WRONGARGS}
        option -type {
            value TYPE
            type word
            default luminosity
            summary {Whether the mask is of the brightness or of the opacity of its drawing.}
            description {With `luminosity` white shows and black hides, and a place with no drawing hides. With `alpha` the opacity of the drawing of the mask is the opacity of the drawing after it, and its colors do not count.}
            choice luminosity {Of the brightness of the drawing.}
            choice alpha {Of the opacity of the drawing.}
            example {ztcl::pdf save $doc $page; ztcl::pdf mask $doc $page begin -type alpha; ztcl::pdf mask $doc $page end; ztcl::pdf restore $doc $page} {}
            error {ztcl::pdf mask $doc $page begin -type red} {bad type "red": must be luminosity or alpha} {TCL LOOKUP INDEX type red}
        }
    }

    subcommand place {
        synopsis {ztcl::pdf place DOC PAGE IMAGE X Y WIDTH HEIGHT}
        summary {Shows an image of a document in a rectangle of a page.}
        description {
            Shows the image IMAGE of `image` in the rectangle with its lower-left corner at X and Y. The image fills the rectangle, so a WIDTH and HEIGHT with another ratio than the image stretch it. To keep the ratio, compute HEIGHT from the size that `image` gives.
        }
        returns {An empty string.}
        see {{ztcl::pdf image}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument IMAGE {
            type integer
            summary {An image number of the document.}
        }
        argument X {
            type number
            summary {The x of the lower-left corner.}
        }
        argument Y {
            type number
            summary {The y of the lower-left corner.}
        }
        argument WIDTH {
            type number
            summary {The width in points.}
        }
        argument HEIGHT {
            type number
            summary {The height in points.}
        }
        example {lassign [ztcl::pdf image $doc $png] img w h; ztcl::pdf place $doc $page $img 72 300 200 [expr {200.0 * $h / $w}]} {}
        error {ztcl::pdf place $doc $page 7 72 400 200 100} {there is no image 7} {ZTCL PDF INDEX}
        error {ztcl::pdf place $doc $page 0 72 400 200} {wrong # args: should be "ztcl::pdf place doc page image x y width height"} {TCL WRONGARGS}
    }

    subcommand link {
        synopsis {ztcl::pdf link DOC PAGE X0 Y0 X1 Y1 -uri URL}
        synopsis {ztcl::pdf link DOC PAGE X0 Y0 X1 Y1 -dest NAME}
        summary {Makes a rectangle of a page a link to a URL or to a named place of the document.}
        description {
            Makes the rectangle from X0, Y0 to X1, Y1 a link, with no border. A click in a reader opens the URL of `-uri`, or goes to the place NAME of `dest`. The link is not visible: draw the text of the link with `text`.

            A link has one of the two options. A NAME with no `dest` is an error of `bytes`, so a `dest` can come after the link. A link to a NAME needs a document of `create` that no command of `open` changed.
        }
        returns {An empty string.}
        see {{ztcl::pdf dest} {ztcl::pdf outline}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument X0 {
            type number
            summary {The x of one corner.}
        }
        argument Y0 {
            type number
            summary {The y of one corner.}
        }
        argument X1 {
            type number
            summary {The x of the other corner.}
        }
        argument Y1 {
            type number
            summary {The y of the other corner.}
        }
        example {ztcl::pdf link $doc $page 72 690 200 715 -uri https://example.com/} {}
        error {ztcl::pdf link $doc $page 72 690 200 715} {wrong # args: should be "ztcl::pdf link doc page x0 y0 x1 y1 -uri url|-dest name"} {TCL WRONGARGS}
        error {ztcl::pdf link $doc $page 0 0 10 10 -uri http://a -dest b} {wrong # args: should be "ztcl::pdf link doc page x0 y0 x1 y1 -uri url|-dest name"} {TCL WRONGARGS}
        option -uri {
            value URL
            type URL
            summary {Links the rectangle to a URL.}
            description {The reader opens URL, such as `https://example.com/` or `mailto:a@example.com`.}
            example {ztcl::pdf link $doc $page 72 600 200 620 -uri mailto:a@example.com} {}
            error {ztcl::pdf link $doc $page 72 690 200 715 -uri} {wrong # args: should be "ztcl::pdf link doc page x0 y0 x1 y1 -uri url|-dest name"} {TCL WRONGARGS}
        }
        option -dest {
            value NAME
            type string
            summary {Links the rectangle to a place of the document that `dest` names.}
            description {The reader goes to the place NAME. The check of the name is in `bytes`.}
            example {ztcl::pdf link $doc $page 72 650 200 670 -dest top; ztcl::pdf dest $doc top $page 72 800; string range [ztcl::pdf bytes $doc] 0 4} %PDF-
            error {set d2 [ztcl::pdf create]; ztcl::pdf page $d2; ztcl::pdf link $d2 0 0 0 10 10 -dest nowhere; ztcl::pdf bytes $d2} {a link names a target that the document does not have} {ZTCL PDF DEST}
        }
    }

    subcommand dest {
        synopsis {ztcl::pdf dest DOC NAME PAGE X Y}
        summary {Names a place of a document, for a link with -dest.}
        description {
            Names the point X, Y of PAGE. A link of `link -dest NAME` goes there. The reader shows the page with that point at the top left. A second `dest` with the same name is no error.
        }
        returns {An empty string.}
        see {{ztcl::pdf link} {ztcl::pdf outline}}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        argument NAME {
            type string
            summary {The name of the place.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument X {
            type number
            summary {The x of the place.}
        }
        argument Y {
            type number
            summary {The y of the place.}
        }
        example {ztcl::pdf dest $doc intro $page 72 800} {}
        error {ztcl::pdf dest $doc top 9 72 800} {there is no page 9} {ZTCL PDF INDEX}
        error {ztcl::pdf dest $doc top $page 72} {wrong # args: should be "ztcl::pdf dest doc name page x y"} {TCL WRONGARGS}
    }

    subcommand outline {
        synopsis {ztcl::pdf outline DOC TITLE LEVEL PAGE Y}
        summary {Adds an entry to the outline of a document: the bookmarks of a reader.}
        description {
            Adds an entry at the end of the outline. LEVEL 1 is the top level, and an entry of a higher level after it is its child. LEVEL is from 1 to 16. A click on the entry goes to the height Y of PAGE.
        }
        returns {An empty string.}
        see {{ztcl::pdf dest} {ztcl::pdf info}}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        argument TITLE {
            type string
            summary {The text of the entry.}
        }
        argument LEVEL {
            type {integer, 1 to 16}
            summary {The depth of the entry: 1 for the top level.}
        }
        argument PAGE {
            type integer
            summary {A page number of the document.}
        }
        argument Y {
            type number
            summary {The height on the page.}
        }
        example {ztcl::pdf outline $doc Introduction 1 $page 800} {}
        example {ztcl::pdf outline $doc Install 2 $page 600} {} -note {A child of Introduction.}
        error {ztcl::pdf outline $doc Bad 0 $page 700} {the level 0 is outside 1 to 16} {ZTCL PDF INDEX}
        error {ztcl::pdf outline $doc Bad 1 9 700} {there is no page 9} {ZTCL PDF INDEX}
        error {ztcl::pdf outline $doc Bad 1 $page} {wrong # args: should be "ztcl::pdf outline doc title level page y"} {TCL WRONGARGS}
    }

    subcommand info {
        synopsis {ztcl::pdf info DOC ?KEY? ?VALUE?}
        summary {Sets the title, the author, the subject, or the keywords of a document, or gives the document information of a file of `open`.}
        description {
            Of a document of `create`, sets one field of the document information, which a reader shows in the properties of the file. KEY is `Title`, `Author`, `Subject`, or `Keywords`, in any case of the letters.

            Of a document of `open`, gives the document information as a dict of its keys and their text, or with KEY the text of one key. A key that the file has not set gives an empty string. A key is in the case of the file, such as `Title` or `CreationDate`. With VALUE, sets the key, which can be any key of 1 to 127 bytes, or removes it for an empty VALUE. `bytes` writes the change.
        }
        returns {An empty string, a dict, or the text of a key.}
        see {{ztcl::pdf outline} {ztcl::pdf get}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        argument KEY {
            type string
            summary {The field.}
            choice Title {The title of the document.}
            choice Author {The author.}
            choice Subject {The subject.}
            choice Keywords {The keywords.}
        }
        argument VALUE {
            type string
            summary {The text of the field.}
        }
        example {ztcl::pdf info $doc Title "A report"} {}
        example {ztcl::pdf info $doc author "A. Writer"} {}
        example {ztcl::pdf info $rd Title} {Field notes}
        example {dict get [ztcl::pdf info $rd] Title} {Field notes}
        example {ztcl::pdf info $rd Author} {}
        example {set e [ztcl::pdf open $file]; ztcl::pdf info $e Producer "My tool"; ztcl::pdf info [ztcl::pdf open [ztcl::pdf bytes $e]] Producer} {My tool}
        error {ztcl::pdf info $doc Creator K} {unknown key "Creator": the keys are Title, Author, Subject, and Keywords} {TCL LOOKUP INDEX key Creator}
        error {ztcl::pdf info $doc Title} {wrong # args: should be "ztcl::pdf info doc key value"} {TCL WRONGARGS}
    }

    subcommand bytes {
        synopsis {ztcl::pdf bytes DOC ?-encrypt METHOD? ?-password TEXT? ?-ownerpassword TEXT? ?-permissions LIST? ?-incremental BOOLEAN? ?-objectstreams BOOLEAN? ?-pdfa LEVEL? ?-compress BOOLEAN?}
        summary {Gives the bytes of the PDF file of a document, with the changes of a file of `open`, or encrypted with a password when an option asks for it.}
        description {
            Gives the whole file as a byte string, from `%PDF-1.7` to `%%EOF`. The document stays, so a script can add more pages and call `bytes` again. Write the bytes to a channel in binary mode, such as `open $path wb`.

            Each of the options `-encrypt`, `-password`, `-ownerpassword`, and `-permissions` encrypts the file with the standard security handler: each string and stream of the file has the encryption, and a reader asks for the password. An encrypted file needs the capability `random` for its keys, and two calls give different bytes. `ztcl-shell.wasm` has no entropy of the system, so an option of encryption gives an error there. A file with none of them has no encryption, and the same document gives the same bytes.

            A link to a name with no `dest` is an error here.

            Of a document of `open`, gives the file with the changes of `set`, `new`, `info`, `metadata`, and the commands of the pages, with the options `-incremental`, `-objectstreams`, and `-compress`. A full write keeps only the objects that the file reaches, so a removed page and what only it used go. An encrypted file stays encrypted, with its keys and passwords; the other options of encryption are for a document of `create`. A document of `create` takes `-objectstreams` and `-pdfa` too.
        }
        returns {A byte string.}
        see {{ztcl::pdf delete} open puts}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        example {string range [ztcl::pdf bytes $doc] 0 7} %PDF-1.7
        example {string trim [string range [ztcl::pdf bytes $doc] end-5 end]} %%EOF
        example {string equal [ztcl::pdf bytes $doc] [ztcl::pdf bytes $doc]} 1
        error {ztcl::pdf bytes nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        example {set e [ztcl::pdf bytes $doc -password secret]; catch {ztcl::pdf open $e}} 1
        example {ztcl::pdf pages [ztcl::pdf open $e -password secret]} 1
        error {ztcl::pdf bytes $doc x} {wrong # args: should be "ztcl::pdf bytes doc ?-encrypt aes256|aes128? ?-password text? ?-ownerpassword text? ?-permissions list? ?-objectstreams bool? ?-pdfa level?"} {TCL WRONGARGS}
        error {ztcl::pdf bytes $doc -x 1} {bad option "-x": must be -encrypt, -objectstreams, -ownerpassword, -password, -pdfa, or -permissions} {TCL LOOKUP INDEX option -x}
        option -pdfa {
            value LEVEL
            type string
            summary {Writes a PDF/A file, for archives and print.}
            description {
                LEVEL is `2b`: PDF/A-2, level B (ISO 19005-2). The file gets XMP metadata with the document information, an sRGB color profile as its output intent, and the flag Print on each link. `bytes` checks the document, and gives an error with the first rule that the document breaks: a character with no glyph in its font, a glyph that is damaged or whose outline has another width than the font tables, a CMYK image, more than 28 levels of `save`, a page side under 3 points, or a text of more than 32,767 bytes.

                The option is for a document of `create` that no command of `open` changed, and it does not go with a password. After `ztcl::typeset book -pdfa 2b`, each `bytes` of the document has the option, and a command of `open`, such as `set`, gives an error, as an edit can break a rule. The check is not a full validator: it does not read each part of the font programs or the samples of the images. The embedding permissions of a font are for the author of the script to check.
            }
            example {regexp <pdfaid:part>2 [ztcl::pdf bytes $doc -pdfa 2b]} 1
            error {ztcl::pdf bytes $doc -pdfa 2b -password x} {the document is not PDF/A-2b: the file is encrypted} {ZTCL PDF PDFA}
            error {ztcl::pdf bytes $doc -pdfa 1a} {unknown PDF/A level "1a": the level is 2b} {TCL LOOKUP INDEX level 1a}
        }
        option -encrypt {
            value METHOD
            type string
            default aes256
            summary {The cipher of the file.}
            choice aes256 {AES with a 256-bit key, revision 6 of PDF 2.0. Readers from Acrobat 9 on open it.}
            choice aes128 {AES with a 128-bit key, revision 4 of PDF 1.6, for older readers.}
            description {
                RC4 is not a choice: it is broken, and the reader opens a file with RC4 but the writer does not make one.
            }
            example {dict get [dict get [ztcl::pdf status [ztcl::pdf open [ztcl::pdf bytes $doc -encrypt aes128]]] security] method} aes128
            error {ztcl::pdf bytes $doc -encrypt rc4} {bad method "rc4": must be aes256 or aes128} {TCL LOOKUP INDEX method rc4}
        }
        option -password {
            value TEXT
            type string
            default {}
            summary {The user password, which a reader asks for to open the file.}
            description {
                An empty password opens the file with no question, and the file keeps its permissions.
            }
            example {catch {ztcl::pdf open [ztcl::pdf bytes $doc -password pw] -password nope}} 1
            noerrors {Each string is a valid password; a wrong one is no error here, since the file is written, not read.}
        }
        option -ownerpassword {
            value TEXT
            type string
            summary {The owner password, which opens the file with each permission.}
            description {
                With no owner password the file has a random one that no one knows, so that each reader keeps the permissions.
            }
            example {dict get [dict get [ztcl::pdf status [ztcl::pdf open [ztcl::pdf bytes $doc -ownerpassword boss] -password boss]] security] owner} 1
            noerrors {Each string is a valid password.}
        }
        option -permissions {
            value LIST
            type list
            default {each permission}
            summary {What a reader with the user password may do.}
            description {
                A list of these names:

                - `print`: print the pages.
                - `print-high`: print at full quality, and not only as a picture of low quality.
                - `modify`: change the content.
                - `copy`: copy the text and the images.
                - `annotate`: add comments and fill the form fields.
                - `fill`: fill the form fields.
                - `assemble`: insert, turn, and delete pages, and make bookmarks.
                - `accessibility`: read the text for a screen reader. Each file has it, as PDF 2.0 says.

                A reader keeps the permissions of its own will: they are a request to the reader, and the user password is what keeps the content secret.
            }
            example {dict get [ztcl::pdf status [ztcl::pdf open [ztcl::pdf bytes $doc -permissions {print copy}]]] permissions} {print copy accessibility}
            error {ztcl::pdf bytes $doc -permissions read} {bad permission "read": must be print, print-high, modify, copy, annotate, fill, assemble, or accessibility} {TCL LOOKUP INDEX permission read}
        }
        option -incremental {
            value BOOLEAN
            type boolean
            default 0
            summary {For a file of `open`: whether to append the changes to the bytes of the file, as an incremental update.}
            description {
                The bytes of the file stay the same, and the changed and new objects come after them, so a signature of the file stays good. A file that the reader repaired has no table for an update to point to, and needs a full write.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf info $e Author Ana; string equal $file [string range [ztcl::pdf bytes $e -incremental 1] 0 [string length $file]-1]} 1
            error {ztcl::pdf bytes $rd -incremental 1 -objectstreams 1} {an incremental update keeps the form of the file: -objectstreams needs a full write} {ZTCL PDF VALUE}
        }
        option -objectstreams {
            value BOOLEAN
            type boolean
            default 0
            summary {Whether to put the objects in object streams, for a smaller file of PDF 1.5.}
            description {
                The objects that are not streams go in compressed object streams of 100 objects, and a cross-reference stream takes the place of the table.
            }
            example {string range [ztcl::pdf bytes $rd -objectstreams 1] 0 7} %PDF-1.7
            example {regexp ObjStm [ztcl::pdf bytes $doc -objectstreams 1]} 1
            noerrors {Each boolean value is valid.}
        }
        option -compress {
            value BOOLEAN
            type boolean
            default 1
            summary {For a file of `open`: whether to compress each stream of more than 64 bytes that has no filter.}
            description {
                A stream with a filter stays as it is.
            }
            example {ztcl::pdf pages [ztcl::pdf open [ztcl::pdf bytes $rd -compress 0]]} 2
            noerrors {Each boolean value is valid.}
        }
    }

    subcommand pages {
        synopsis {ztcl::pdf pages DOC}
        summary {Gives the count of pages of a document.}
        description {
            Gives the count of pages. A new document has 0, and the number of the next page of `page` is this count. Of a document of `open`, gives the count of pages of the file.
        }
        returns {A non-negative integer.}
        see {{ztcl::pdf page} {ztcl::pdf pageinfo}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        example {ztcl::pdf pages $doc} 1
        example {ztcl::pdf pages $rd} 2
        example {ztcl::pdf pages [ztcl::pdf create]} 0
        error {ztcl::pdf pages $doc x} {wrong # args: should be "ztcl::pdf pages doc"} {TCL WRONGARGS}
    }

    subcommand delete {
        synopsis {ztcl::pdf delete DOC}
        summary {Frees a document and its handle.}
        description {
            Frees the document, its fonts, its images, and its pages, or the file and the objects of a document of `open`. A later use of the handle is an error, and the interpreter never gives the same handle again.
        }
        returns {An empty string.}
        see {{ztcl::pdf create} {ztcl::pdf open}}
        argument DOC {
            type handle
            summary {A document of `create` or of `open`.}
        }
        example {set d [ztcl::pdf create]; ztcl::pdf delete $d} {}
        example {catch {ztcl::pdf pages $d}} 1
        error {ztcl::pdf delete nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::pdf delete} {wrong # args: should be "ztcl::pdf create|open|font|page|text|measure|rect|line|path|save|restore|transform|clip|shading|group|mask|image|place|link|dest|outline|info|bytes|pages|pageinfo|status|get|stream|extract|display|search|set|new|insert|remove|move|pageset|metadata|annotations|annotate|annotset|annotdelete|delete ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand open {
        synopsis {ztcl::pdf open BYTES ?-password TEXT?}
        summary {Reads a PDF file and gives the handle of its document.}
        description {
            Reads the bytes of a PDF file, as `read` of a channel in binary mode gives them, and gives a document to read with `status`, `pages`, `pageinfo`, `info`, `get`, and `stream`. The document keeps a copy of the bytes.

            The reader finds the objects with the table of cross references, the cross-reference streams and object streams of PDF 1.5, and the updates that a file adds at its end. When the table is damaged or missing, or an object is not where the table says, the reader finds the objects by a scan of the file, and `status` says `repaired 1`.

            A file with no `%PDF-` header in its first 1,024 bytes is not a PDF file. A file with no document catalog, after the repair, is damaged.

            An encrypted file of the standard security handler opens with its user password or its owner password, and its strings and streams read as in a plain file. A file with no user password opens with no `-password`. A file that encrypts only its attached files opens with no password, and `status` says `locked 1`. A file of another security handler, such as one of certificates, opens, and its streams give an error.
        }
        returns {The handle of the document, such as `pdf2`.}
        see {{ztcl::pdf status} {ztcl::pdf delete} {ztcl::pdf bytes}}
        argument BYTES {
            type bytes
            summary {The bytes of a PDF file, at most 2 GiB.}
        }
        example {set r [ztcl::pdf open $file]; ztcl::pdf pages $r} 2
        example {ztcl::pdf pages [ztcl::pdf open [string map {xref XREF} $file]]} 2
        error {ztcl::pdf open hello} {the data is not a PDF file: it has no %PDF- header} {ZTCL PDF FORMAT}
        error {ztcl::pdf open "%PDF-1.4 1 0 obj"} {the PDF file is damaged: it has no document catalog} {ZTCL PDF DAMAGED}
        example {ztcl::pdf pages [ztcl::pdf open [ztcl::pdf bytes $doc -password pw] -password pw]} 1
        error {ztcl::pdf open [ztcl::pdf bytes $doc -password pw]} {the password does not open the PDF file} {ZTCL PDF PASSWORD}
        error {ztcl::pdf open} {wrong # args: should be "ztcl::pdf open bytes ?-password text?"} {TCL WRONGARGS}
        error {ztcl::pdf open $file -pw x} {bad option "-pw": must be -password} {TCL LOOKUP INDEX option -pw}
        option -password {
            value TEXT
            type string
            default {}
            summary {The user password or the owner password of an encrypted file.}
            description {
                The reader tries the text as the user password, then as the owner password. The owner password gives each permission in `status`. A password of AES-256 goes through SASLprep, as PDF 2.0 says, so a password with a space or a character of another form still opens the file.
            }
            example {dict get [dict get [ztcl::pdf status [ztcl::pdf open [ztcl::pdf bytes $doc -password u -ownerpassword o] -password o]] security] owner} 1
            noerrors {A wrong password is an error of `ztcl::pdf open`, not of this option.}
        }
    }

    subcommand status {
        synopsis {ztcl::pdf status DOC}
        summary {Gives the facts of a file of `open`: its version, its count of pages and of objects, and how it was read.}
        description {
            Gives a dict with these keys:

            - `version`: the version of PDF, such as `1.7`, from the header or from the catalog when that is later.
            - `pages`: the count of pages.
            - `objects`: the count of objects in the cross references.
            - `encrypted`: 1 when the file is encrypted.
            - `security`: for an encrypted file, a dict: `handler` (`Standard`, or the name of another handler), and for the standard handler `revision` (2 to 6), `method` (`rc4`, `aes128`, `aes256`, or `none`), `bits` (the length of the key), `owner` (1 when the password was the owner password), and `locked` (1 when the password did not open the attached files). Empty for a plain file.
            - `permissions`: what the file allows a reader with the password it opened with: a list of `print`, `modify`, `copy`, `annotate`, `fill`, `accessibility`, `assemble`, and `print-high`. A plain file and the owner password have each one.
            - `repaired`: 1 when the reader found the objects by a scan of the file.
            - `tagged`: 1 when the catalog says that the file is a tagged PDF, with the structure of its content for a screen reader.
            - `warnings`: a list of the problems that the reader went past, at most 100.
        }
        returns {A dict.}
        see {{ztcl::pdf open} {ztcl::pdf pageinfo}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        example {dict get [ztcl::pdf status $rd] version} 1.7
        example {dict get [ztcl::pdf status $rd] repaired} 0
        example {dict get [ztcl::pdf status [ztcl::pdf open [string map {xref XREF} $file]]] repaired} 1
        error {ztcl::pdf status $rd x} {wrong # args: should be "ztcl::pdf status doc"} {TCL WRONGARGS}
    }

    subcommand pageinfo {
        synopsis {ztcl::pdf pageinfo DOC PAGE}
        summary {Gives the size, the rotation, the boxes, and the label of a page of a file of `open`.}
        description {
            Gives a dict with these keys:

            - `size`: the width and the height of the page as a reader shows it, in points: the crop box, turned by the rotation.
            - `rotate`: the turn of the page clockwise, 0, 90, 180, or 270.
            - `mediabox`, `cropbox`, `bleedbox`, `trimbox`, `artbox`: the boxes of the page as four numbers, the lower-left and the upper-right corner. A box that the page does not set is the crop box, and the crop box is the media box. Each box is cut to the media box.
            - `label`: the label of the page, such as `iv` or `A-3`, from the page labels of the file, or else the number of the page.
            - `ref`: the reference of the page object, such as `4 0 R`, for `get`.

            A page has the media box, the crop box, the rotation, and the resources of its parents in the page tree when it does not set them.
        }
        returns {A dict.}
        see {{ztcl::pdf pages} {ztcl::pdf get}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        example {dict get [ztcl::pdf pageinfo $rd 1] size} {300.0 200.0}
        example {dict get [ztcl::pdf pageinfo $rd 1] mediabox} {0.0 0.0 300.0 200.0}
        example {dict get [ztcl::pdf pageinfo $rd 2] rotate} 0
        example {dict get [ztcl::pdf pageinfo $rd 2] label} 2
        error {ztcl::pdf pageinfo $rd 3} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
        error {ztcl::pdf pageinfo $rd} {wrong # args: should be "ztcl::pdf pageinfo doc page"} {TCL WRONGARGS}
    }

    subcommand display {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf display DOC PAGE ?-annotations BOOLEAN?}
        summary {Gives the display list of a page: each fill, stroke, image, and glyph that a viewer draws, in order.}
        description {
            Reads the content of the page as a viewer draws it, with the graphics state, the forms, and the appearances of the annotations, and gives what it paints with no pixels. The result is a dict with the keys `items`, `clips`, and `groups`.

            Each item is a dict with the key `type` and its own keys, and the keys `color` (the color as `#rrggbb`), `alpha` (its opacity from 0 to 1), `blend` (the blend mode of PDF, such as `Normal` or `Multiply`), `clip` (the clip that holds it, from 1, or 0 for none), `group` (the innermost group that holds it, from 1, or 0 for the page), and `smask` (the group of its soft mask, or 0 for none). The points are in points from the lower-left corner of the media box, as the boxes of `pageinfo` are, with the transforms of the content applied. A path is SVG path data with `M`, `L`, `C`, and `Z`, as for `path`.

            - `fill`: `path`, and `rule` (`nonzero` or `evenodd`).
            - `stroke`: `path`, `width`, `cap`, `join`, `miter`, `dash`, and `phase`. The width and the dashes are in points of the page: the width of the content times the scale of its transform.
            - `image`: `matrix`, the transform of the unit square of the image to the page; `width` and `height` in pixels; `object`, the reference of the image for `get` and `stream`, empty for an inline image; and `mask`, 1 for an image mask, which paints its color.
            - `glyph`: `font`, the name of the font with no subset tag; `object`, the reference of the font dictionary; `code`, the code of the glyph in the font; `text`, its text; `matrix`, the transform of a glyph of size 1 to the page; `mode`, the render mode of `Tr` (0 fills, 1 strokes, 2 does both, and 4 to 6 also clip); and `path`, the outline of the glyph on the page as SVG path data, from the TrueType, CFF, or Type 1 program of the font, or empty for a font with no program in the file.

            - `shading`: `kind` (`function`, `axial`, `radial`, `triangles`, or `patches`), `matrix` (the space of the shading to the page), and `background` (a color, or empty). An axial or a radial shading has `coords` (`x0 y0 x1 y1`, or `x0 y0 r0 x1 y1 r1` of two circles), `extend` (two booleans for the ends), and `stops`, a list of t from 0 to 1 and its color. A function shading has `domain` (`x0 x1 y0 y1`) and `grid`, 16 rows of 16 colors from y0. A mesh has `triangles`, each the 6 numbers of its corners on the page and their 3 colors, or `patches`, each the 32 numbers of its 4 by 4 points on the page, row by row, and the colors of the corners p00, p03, p33, and p30. `sh` gives a shading in the current clip, and a fill with a shading pattern gives a clip of its path with the shading in it.
            - `pattern`: a fill with a tiling pattern, in a clip of its path. `cell` is the group of the items of one tile, which repeats to fill the clip.

            Each clip is a dict with `parent` (the clip around it, from 1, or 0 for none), `path`, and `rule`. An item shows only inside its clip and each parent of it. A form clips to its box.

            Each group is a dict with `kind` and `parent` (the group around it, from 1, or 0 for the page), and the keys of its kind:

            - `transparency`: a form with a transparency group, which paints as one object. `isolated` and `knockout` are 0 or 1, and `alpha`, `blend`, and `smask` apply to the group as a whole: its items start with none of them.
            - `luminosity` or `alpha`: a soft mask, from the brightness or the opacity of its items, with `backdrop`, the color of a luminosity mask where its items do not paint. An item with the mask in `smask` shows as much as the mask at each point.
            - `tiling`: the cell of a tiling pattern, with `matrix` (the space of the pattern to the page), `bbox` (the box of a tile), and `xstep` and `ystep` (the step from tile to tile in the space of the pattern). The cell of an uncolored pattern paints with the color of its fill.

            The items of a mask and of a cell show only through the item that names them.

            The colors of DeviceGray, DeviceRGB, DeviceCMYK, ICCBased, Indexed, CalGray, CalRGB, and Lab become RGB. A Separation or a DeviceN color goes through its tint transform to its alternate space. A stroke or text with a pattern is mid gray.

            Optional content that is off in the default configuration of the file gives no items: the marked content of a group or a membership dictionary that is off, and a form, an image, or an annotation with one.
        }
        returns {A dict with the keys `items`, `clips`, and `groups`.}
        see {{ztcl::pdf extract} {ztcl::pdf pageinfo}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        example {llength [dict get [ztcl::pdf display $rd 1] items]} 37 -note {A glyph for each character of the two lines of text.}
        example {dict get [lindex [dict get [ztcl::pdf display $rd 1] items] 0] text} F
        example {string range [dict get [lindex [dict get [ztcl::pdf display $rd 1] items] 0] path] 0 0} M -note {The outline of the F, from the TrueType font of the file.}
        example {dict get [lindex [dict get [ztcl::pdf display $rd 1] items] 11] color} {#0000ff}
        example {set g [ztcl::pdf create]; set p [ztcl::pdf page $g 200 100]; ztcl::pdf path $g $p {M 0 0 h 200 v 100 h -200 z} -paint [ztcl::pdf shading $g -coords {0 0 200 0} -stops {0 {1 0 0} 1 {0 0 1}}]; set it [lindex [dict get [ztcl::pdf display [ztcl::pdf open [ztcl::pdf bytes $g]] 1] items] 0]; list [dict get $it kind] [dict get $it stops] [dict get $it clip]} {axial {0 #ff0000 1 #0000ff} 1} -note {A gradient of `path -paint`: the shading in the clip of its path.}
        example {set g [ztcl::pdf create]; set p [ztcl::pdf page $g 200 100]; ztcl::pdf save $g $p; ztcl::pdf mask $g $p begin; ztcl::pdf rect $g $p 0 0 100 100 -fill {1 1 1}; ztcl::pdf mask $g $p end; ztcl::pdf group $g $p begin -opacity 0.5; ztcl::pdf rect $g $p 0 0 50 50 -fill {1 0 0}; ztcl::pdf group $g $p end; ztcl::pdf restore $g $p; set l [ztcl::pdf display [ztcl::pdf open [ztcl::pdf bytes $g]] 1]; list [lmap x [dict get $l groups] {dict get $x kind}] [lmap x [dict get $l items] {dict get $x group}]} {{luminosity transparency} {1 2}} -note {The mask is a group of its own with the white square, and the group of `group` holds the red square.}
        error {ztcl::pdf display $rd 9} {there is no page 9: the document has 2 pages} {ZTCL PDF INDEX}
        error {ztcl::pdf display $rd} {wrong # args: should be "ztcl::pdf display doc page ?-annotations bool?"} {TCL WRONGARGS}
        option -annotations {
            value BOOLEAN
            type boolean
            default 1
            summary {Whether the appearances of the annotations come after the content.}
            description {With a true value, the normal appearance of each annotation that a viewer shows is drawn on its rectangle after the content of the page, as `extract` reads it.}
            example {llength [dict get [ztcl::pdf display $rd 1 -annotations 0] items]} 37
            error {ztcl::pdf display $rd 1 -box 1} {bad option "-box": must be -annotations} {TCL LOOKUP INDEX option -box}
        }
    }

    subcommand extract {
        synopsis {ztcl::pdf extract DOC PAGE ?-format FORMAT? ?-box BOX? ?-annotations BOOLEAN?}
        summary {Gives the text of a page of a file of `open`, as one string or as its lines, words, or characters with their boxes.}
        description {
            Reads the content of the page as a viewer draws it: the fonts with their encodings and their `/ToUnicode` maps, the text matrix, the spacing and the scale of the text, the transforms, and the forms that the page draws. The glyphs then make words, the words make lines, and the lines make blocks.

            Each box is four numbers, the lower-left and the upper-right corner, in points from the lower-left corner of the media box, as the boxes of `pageinfo` are.

            Each format gives:

            - `text`: one string, a line for each line of the page and a blank line between blocks. A word broken by a hyphen at the end of a line is whole again.
            - `lines`: a list of dicts with the keys `text`, `box`, and `block`. `block` is 1 when the line starts a block.
            - `words`: a list of dicts with the keys `text`, `box`, `font`, `size`, and `color`. `font` is the name of the font with no subset tag, `size` is the height of the text in points, and `color` is the fill color as `#rrggbb`. They come from the first character of the word.
            - `chars`: a list of dicts with the same keys, one for each glyph.

            The text of a ligature such as `ﬁ` is its letters. A span of marked content with `/ActualText` gives that text in place of its glyphs.
        }
        returns {A string for the format `text`, else a list of dicts.}
        see {{ztcl::pdf search} {ztcl::pdf pageinfo}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        option -format {
            value FORMAT
            type {text, lines, words, or chars}
            values {text lines words chars}
            default text
            summary {The form of the result.}
            description {
                `text` gives one string. `lines`, `words`, and `chars` give a list of dicts, each with a `text` and a `box`.
            }
            example {llength [ztcl::pdf extract $rd 1 -format lines]} 2
            example {dict get [lindex [ztcl::pdf extract $rd 1 -format chars] 0] text} F
            error {ztcl::pdf extract $rd 1 -format html} {bad format "html": must be text, words, chars, or lines} {TCL LOOKUP INDEX format html}
        }
        option -box {
            value BOX
            type list
            summary {Only the characters with their center in this box: four numbers, `x0 y0 x1 y1`.}
            description {
                The box is in points from the lower-left corner of the media box. The words and the lines are made of the characters in the box alone, so a viewer gets the text of a selection with it.
            }
            example {ztcl::pdf extract $rd 1 -box {0 150 300 200}} {Field notes}
            error {ztcl::pdf extract $rd 1 -box {0 0 1}} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        option -annotations {
            value BOOLEAN
            type boolean
            default 1
            summary {Whether the text of the appearances of the annotations, such as the values of form fields, is part of the page.}
            description {
                A hidden annotation and a pop-up add no text. The text of the annotations comes after the text of the page.
            }
            example {ztcl::pdf extract $rd 1 -annotations 0 -box {0 150 300 200}} {Field notes}
            noerrors {Each boolean value is valid.}
        }
        example {ztcl::pdf extract $rd 1} {Field notes

The river was high in May.}
        example {lmap w [ztcl::pdf extract $rd 1 -format words] {dict get $w text}} {Field notes The river was high in May.}
        example {dict get [lindex [ztcl::pdf extract $rd 1 -format words] 2] color} #0000ff
        example {ztcl::pdf extract $rd 1 -box {0 100 300 140}} {The river was high in May.}
        error {ztcl::pdf extract $rd 3} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
    }

    subcommand search {
        synopsis {ztcl::pdf search DOC PATTERN ?-pages LIST? ?-nocase BOOLEAN? ?-regexp BOOLEAN? ?-limit COUNT?}
        summary {Finds a text or a regular expression in the text of the pages of a file of `open`, and gives each match with its boxes.}
        description {
            Searches the text that `extract` gives for each page, with a space for each line end, so a match such as `river was` can run over the end of a line. PATTERN is plain text unless `-regexp` is set, and then it is a regular expression of `regexp`.

            Gives a list of dicts, one for each match, in the order of the pages, with the keys:

            - `page`: the number of the page, from 1.
            - `text`: the text of the match.
            - `boxes`: a list of boxes, one for each line of the match, in points from the lower-left corner of the media box. A viewer draws them to show the match.
        }
        returns {A list of dicts.}
        see {{ztcl::pdf extract} regexp}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PATTERN {
            type string
            summary {The text, or the regular expression, to find.}
        }
        option -pages {
            value LIST
            type list
            summary {The numbers of the pages to search, from 1, or all the pages when it is not given.}
            description {
                The matches come in the order of this list.
            }
            example {ztcl::pdf search $rd river -pages 2} {}
            error {ztcl::pdf search $rd x -pages {1 3}} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
        }
        option -nocase {
            value BOOLEAN
            type boolean
            default 0
            summary {Whether a capital and a small letter match each other.}
            description {
                It works for a plain text and for a regular expression.
            }
            example {llength [ztcl::pdf search $rd FIELD -nocase 1]} 1
            noerrors {Each boolean value is valid.}
        }
        option -regexp {
            value BOOLEAN
            type boolean
            default 0
            summary {Whether PATTERN is a regular expression.}
            description {
                The expression is of the syntax of `regexp`. A match of no characters is not a match.
            }
            example {lmap m [ztcl::pdf search $rd {in \w+} -regexp 1] {dict get $m text}} {{in May}}
            noerrors {Each boolean value is valid.}
        }
        option -limit {
            value COUNT
            type integer
            default 0
            summary {The most matches to give, or all of them for 0.}
            description {
                The search stops at the limit, so a viewer can show the first match of a large file soon.
            }
            example {llength [ztcl::pdf search $rd e -limit 2]} 2
            error {ztcl::pdf search $rd x -limit -1} {the limit is -1: it must be 0 or more} {ZTCL PDF VALUE}
        }
        example {lmap m [ztcl::pdf search $rd river] {dict get $m page}} 1
        example {llength [dict get [lindex [ztcl::pdf search $rd notes] 0] boxes]} 1
        example {ztcl::pdf search $rd FIELD} {}
        error {ztcl::pdf search $rd {}} {the pattern is empty} {ZTCL PDF VALUE}
    }

    subcommand set {
        synopsis {ztcl::pdf set DOC PATH VALUE ?-data BYTES?}
        summary {Changes a value of a file of `open`: a key of a dictionary, an element of an array, or a whole object.}
        description {
            PATH is a path of `get`: keys and indexes from the trailer, or from a reference such as `{4 0 R}`. The last element of the path is the key or the index that changes. A key that is not there yet is added, and an index one past the end of an array adds an element. The value `null` removes a key. A path of only a reference changes the whole object.

            VALUE is a typed list, as `get` gives it: `{int 3}`, `{real 0.5}`, `{bool true}`, `null`, `{name Page}`, `{string BYTES}`, `{array {ITEM ...}}`, `{dict {KEY ITEM ...}}`, or `{ref 4 0}`. With `-data`, VALUE is a dict or a stream, and the object becomes a stream with the bytes of `-data` and no filter.

            The change goes on the last object of the path that is a reference, as a new version of it. `bytes` writes the changes.
        }
        returns {An empty string.}
        see {{ztcl::pdf get} {ztcl::pdf new} {ztcl::pdf bytes}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PATH {
            type list
            summary {The path of the value to change.}
        }
        argument VALUE {
            type list
            summary {The new value, as a typed list.}
        }
        option -data {
            value BYTES
            type string
            summary {The data of a stream, with no filter.}
            description {
                The writer compresses the data when `bytes` has `-compress 1`, as it has by default.
            }
            example {set e [ztcl::pdf open $file]; set r [ztcl::pdf new $e {dict {}}]; ztcl::pdf set $e $r {dict {}} -data "BT ET"; ztcl::pdf stream $e $r} {BT ET}
            error {ztcl::pdf set $rd {Root Lang} {name x} -data abc} {-data needs a value of the type stream or dict} {ZTCL PDF VALUE}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf set $e {Root Lang} {string en}; ztcl::pdf get $e {Root Lang} -plain 1} en
        example {set e [ztcl::pdf open $file]; ztcl::pdf set $e {Root Pages Kids 0 Rotate} {int 90}; dict get [ztcl::pdf pageinfo $e 1] rotate} 90
        error {ztcl::pdf set $rd {Root Nope Deeper} {int 1}} {the path names no value to change} {ZTCL PDF PATH}
        error {ztcl::pdf set $rd {Root Lang} {text en}} {unknown type "text": must be null, bool, int, real, name, string, array, dict, or ref} {ZTCL PDF VALUE}
    }

    subcommand new {
        synopsis {ztcl::pdf new DOC VALUE ?-data BYTES?}
        summary {Adds an object to a file of `open`, and gives its reference.}
        description {
            VALUE is a typed list, as `set` takes it. The reference, such as `14 0 R`, goes in a value of `set`, as `{ref 14 0}`, or starts a path of `get`. An object that no other object reaches is not in the file that `bytes` writes in full.
        }
        returns {A reference, `N 0 R`.}
        see {{ztcl::pdf set} {ztcl::pdf get}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument VALUE {
            type list
            summary {The object, as a typed list.}
        }
        option -data {
            value BYTES
            type string
            summary {The data of a stream, with no filter.}
            description {
                VALUE is then a dict or a stream, the dictionary of the stream.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf stream $e [ztcl::pdf new $e {dict {Type {name EmbeddedFile}}} -data hello]} hello
            error {ztcl::pdf new $rd {stream {}}} {a stream needs its data with -data} {ZTCL PDF VALUE}
        }
        example {set e [ztcl::pdf open $file]; set r [ztcl::pdf new $e {dict {Type {name Example}}}]; ztcl::pdf get $e [list $r Type] -plain 1} Example
        error {ztcl::pdf new $rd {int}} {a PDF value is a typed list such as {int 3}, {name Page}, or {dict {Type {name Page}}}} {ZTCL PDF VALUE}
    }

    subcommand annotations {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf annotations DOC PAGE}
        summary {Gives the annotations of a page of a file of `open`.}
        description {
            Each annotation is a dict, in the order of the page, with `index` (its number on the page, from 1, for `annotset` and `annotdelete`), `type`, `rect` (its box in points), `contents` (its text), `author`, `color` (as `#rrggbb`, or empty), `opacity`, `flags` (the flags of PDF: 2 hides it, 4 prints it), and `object` (its reference for `get`, or empty for a dictionary in the array of the page).

            The type is `text`, `freetext`, `line`, `square`, `circle`, `polygon`, `polyline`, `highlight`, `underline`, `squiggly`, `strikeout`, `ink`, or `link`, or the subtype of PDF in lowercase for another one, such as `widget` or `popup`. Some types have more keys:

            - `square`, `circle`, `polygon`, and `line`: `width` (of the border) and `interior` (the fill color, or empty).
            - `line`: `line`, the 4 numbers of its ends. `polygon` and `polyline`: `vertices`. `ink`: `ink`, a list of paths of points.
            - `freetext`: `width` and `size` (the size of its text).
            - `highlight`, `underline`, `squiggly`, and `strikeout`: `quads`, 8 numbers for each quadrilateral of text: the upper left, the upper right, the lower left, and the lower right corner.
            - `text`: `icon` (such as `Note`) and `open`.
            - `link`: `uri`, and `page` (the page of its destination, or empty).
        }
        returns {A list of dicts, one for each annotation.}
        see {{ztcl::pdf annotate} {ztcl::pdf annotset} {ztcl::pdf annotdelete} {ztcl::pdf display}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        example {dict get [lindex [ztcl::pdf annotations $rd 1] 0] uri} https://example.com/ -note {The link of the setup.}
        example {dict get [lindex [ztcl::pdf annotations $rd 1] 0] type} link
        example {ztcl::pdf annotations $rd 2} {}
        error {ztcl::pdf annotations $rd 9} {there is no page 9: the document has 2 pages} {ZTCL PDF INDEX}
        error {ztcl::pdf annotations $rd} {wrong # args: should be "ztcl::pdf annotations doc page"} {TCL WRONGARGS}
    }

    subcommand annotate {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf annotate DOC PAGE TYPE ?OPTION VALUE ...?}
        summary {Adds an annotation to a page of a file of `open`, with its appearance.}
        description {
            TYPE is `text` (a note), `freetext` (text in a box on the page), `line`, `square`, `circle`, `polygon`, `polyline`, `highlight`, `underline`, `squiggly`, `strikeout`, `ink` (free-hand paths), or `link`. The annotation goes at the end of the page, and prints.

            Each type but `link` gets an appearance stream, so that each viewer shows it the same: a note is a yellow square with lines, the text of `freetext` is in Helvetica in lines that fit the box, a highlight fills its quadrilaterals with the blend mode Multiply, and the marks of text go under the text, through it, or as a wave under it. A viewer draws the border of a link.

            `-rect` gives the box. A type with points (`line`, `polygon`, `polyline`, `ink`, and the types of text with `-quads`) can leave it out: the box goes around its points and its border, with 1 point more at each side.
        }
        returns {The number of the annotation on the page, from 1.}
        see {{ztcl::pdf annotations} {ztcl::pdf annotset} {ztcl::pdf annotdelete}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        argument TYPE {
            type word
            summary {The type of the annotation.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 square -rect {50 50 150 100} -color {1 0 0} -contents "Check this"} 2 -note {The link of the setup is annotation 1.}
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 highlight -quads {20 170 120 170 20 156 120 156}; dict get [lindex [ztcl::pdf annotations $e 1] end] rect} {18.5 154.5 121.5 171.5} -note {A highlight over the title, with the box from its points.}
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 2 freetext -rect {72 600 272 650} -contents "Reviewed on 3 May." -size 14; llength [ztcl::pdf annotations [ztcl::pdf open [ztcl::pdf bytes $e]] 2]} 1 -note {The annotation stays in the bytes of the file.}
        error {ztcl::pdf annotate [ztcl::pdf open $file] 1 star -rect {0 0 9 9}} {bad type "star": must be circle, freetext, highlight, ink, line, link, polygon, polyline, square, squiggly, strikeout, text, or underline} {TCL LOOKUP INDEX type star}
        error {ztcl::pdf annotate [ztcl::pdf open $file] 1 square} {the annotation needs -rect, or points to make it from} {ZTCL PDF VALUE}
        error {ztcl::pdf annotate $rd 1} {wrong # args: should be "ztcl::pdf annotate doc page type ?option value ...?"} {TCL WRONGARGS}
        option -rect {
            value BOX
            type list
            summary {The box of the annotation: x0 y0 x1 y1 in points.}
            description {
                The four numbers are the corners of the box, in the points of the page from its lower left corner. The box is the `/Rect` of the annotation: a viewer clicks and shows it there. A type with points can leave it out, and the box then goes around the points.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 circle -rect {10 10 60 40}; dict get [lindex [ztcl::pdf annotations $e 1] end] rect} {10.0 10.0 60.0 40.0}
            error {ztcl::pdf annotate $rd 1 circle -rect {0 0 1}} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        option -contents {
            value TEXT
            type string
            summary {The text of the annotation: the note of `text`, and the text that `freetext` shows.}
            description {
                The text goes in `/Contents`. A viewer shows it in the popup of a note and as the tool tip of other types. For `freetext` it is also the text that the appearance draws, in lines that fit the box.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 text -rect {200 150 220 170} -contents "See page 2."; dict get [lindex [ztcl::pdf annotations $e 1] end] contents} {See page 2.}
            noerrors {Any text is a valid value.}
        }
        option -author {
            value TEXT
            type string
            summary {The name of the author.}
            description {
                The name goes in `/T`, which a viewer shows as the author in the list of comments.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 text -rect {200 150 220 170} -author Ana; dict get [lindex [ztcl::pdf annotations $e 1] end] author} Ana
            noerrors {Any text is a valid value; an empty one removes it.}
        }
        option -color {
            value RGB
            type list
            summary {The color of the border, the line, or the mark, as three numbers from 0 to 1, or empty for none.}
            description {
                A square, a circle, or a polygon with no color has no border. A highlight is yellow by default, and a note is light orange. The color of a `freetext` is its background.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 underline -quads {20 170 120 170 20 156 120 156} -color {0 0.5 0}; dict get [lindex [ztcl::pdf annotations $e 1] end] color} {#008000}
            error {ztcl::pdf annotate $rd 1 square -rect {0 0 9 9} -color {2 0 0}} {a color is a list of 3 numbers from 0 to 1, or empty for none} {ZTCL PDF VALUE}
        }
        option -interior {
            value RGB
            type list
            summary {The fill color of a square, a circle, or a polygon, or empty for none.}
            description {
                The color is three numbers from 0 to 1, red, green, and blue, as for `-color`. The appearance fills a square, a circle, and a polygon with it.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 square -rect {50 50 150 100} -interior {1 1 0}; dict get [lindex [ztcl::pdf annotations $e 1] end] interior} {#ffff00}
            error {ztcl::pdf annotate $rd 1 square -rect {0 0 9 9} -interior {1 0}} {a color is a list of 3 numbers from 0 to 1, or empty for none} {ZTCL PDF VALUE}
        }
        option -width {
            value POINTS
            type number
            default 1
            summary {The width of the border or of the line; 0 for none.}
            description {
                The width is in points. It sets the border of a box or a shape, and the stroke of a line, a polygon, a polyline, and an ink path. A link with 0 has no border.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 line -line {10 10 100 60} -width 3; dict get [lindex [ztcl::pdf annotations $e 1] end] width} 3.0
            error {ztcl::pdf annotate $rd 1 line -line {10 10 100 60} -width -1} {the width is a number from 0 to 1000} {ZTCL PDF VALUE}
        }
        option -opacity {
            value ALPHA
            type number
            default 1
            summary {The opacity of the appearance, from 0 to 1.}
            description {
                The value goes in `/CA`: 1, the default, draws the appearance at full strength, and 0.5 draws it half see-through.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 square -rect {50 50 150 100} -color {0 0 1} -opacity 0.5; dict get [lindex [ztcl::pdf annotations $e 1] end] opacity} 0.5
            error {ztcl::pdf annotate $rd 1 square -rect {0 0 9 9} -opacity 2} {the opacity is a number from 0 to 1} {ZTCL PDF VALUE}
        }
        option -quads {
            value POINTS
            type list
            summary {The quadrilaterals of the text of a highlight, an underline, a squiggly line, or a strikeout: 8 numbers each.}
            description {
                The corners of each quadrilateral are the upper left, the upper right, the lower left, and the lower right, as x and y. The boxes of the words of `extract -format words` give them. With no quadrilaterals, the mark covers the box.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 strikeout -quads {20 140 150 140 20 128 150 128}; dict get [lindex [ztcl::pdf annotations $e 1] end] quads} {20 140 150 140 20 128 150 128}
            error {ztcl::pdf annotate $rd 1 highlight -quads {1 2 3}} {the quadrilaterals are 8 numbers each: upper left, upper right, lower left, lower right} {ZTCL PDF VALUE}
        }
        option -line {
            value POINTS
            type list
            summary {The two ends of a line: x1 y1 x2 y2.}
            description {
                The ends are in the points of the page. The box of the annotation goes around them when `-rect` is left out.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 line -line {10 10 100 60}; dict get [lindex [ztcl::pdf annotations $e 1] end] line} {10 10 100 60}
            error {ztcl::pdf annotate $rd 1 line -line {10 10}} {a line is 4 numbers: x1 y1 x2 y2} {ZTCL PDF VALUE}
        }
        option -vertices {
            value POINTS
            type list
            summary {The points of a polygon or a polyline, as x y pairs.}
            description {
                The list has an even count of numbers, two for each point, in the points of the page. A polygon closes its path; a polyline leaves it open.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 polygon -vertices {10 10 60 10 35 50} -color {0 0 0}; dict get [lindex [ztcl::pdf annotations $e 1] end] vertices} {10 10 60 10 35 50}
            error {ztcl::pdf annotate $rd 1 polygon -vertices {10 10 60}} {the vertices are pairs of numbers, at least 2 points} {ZTCL PDF VALUE}
        }
        option -ink {
            value PATHS
            type list
            summary {The paths of an ink annotation: a list of lists of x y pairs.}
            description {
                Each list in the list is one stroke of the pen, as x y pairs in the points of the page. A viewer draws each stroke as its own path.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 ink -ink {{10 10 20 30 30 10} {40 10 50 30}}; llength [dict get [lindex [ztcl::pdf annotations $e 1] end] ink]} 2
            error {ztcl::pdf annotate $rd 1 ink -ink {{10}}} {a path of ink is pairs of numbers} {ZTCL PDF VALUE}
        }
        option -uri {
            value URI
            type string
            summary {The address that a link opens.}
            description {
                The link opens the address with a URI action. A link takes one of `-uri` and `-page`; with both, `-page` counts.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 2 link -rect {72 72 200 90} -uri https://example.org/; dict get [lindex [ztcl::pdf annotations $e 2] 0] uri} https://example.org/
            noerrors {Any text is a valid value.}
        }
        option -page {
            value PAGE
            type integer
            summary {The page that a link goes to, from 1.}
            description {
                The link goes to that page of the same file and fits it to the window. With `-uri` too, `-page` counts. A page that the file does not have is an error.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 link -rect {72 72 200 90} -page 2; dict get [lindex [ztcl::pdf annotations $e 1] end] page} 2
            error {ztcl::pdf annotate $rd 1 link -rect {0 0 9 9} -page 7} {there is no page 7: the document has 2 pages} {ZTCL PDF INDEX}
        }
        option -icon {
            value NAME
            type word
            summary {The name of the icon of a note, such as `Note`, `Comment`, or `Help`, for a viewer that draws its own.}
            description {
                The name goes in `/Name`. The appearance of ztcl draws the same note for each name; a viewer that draws its own icon uses the name.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 text -rect {200 150 220 170} -icon Comment; dict get [lindex [ztcl::pdf annotations $e 1] end] icon} Comment
            error {ztcl::pdf annotate $rd 1 text -rect {0 0 9 9} -icon {}} {an icon is a name of 1 to 127 bytes} {ZTCL PDF VALUE}
        }
        option -open {
            value BOOLEAN
            type boolean
            default false
            summary {Whether a viewer shows the text of a note open at first.}
            description {
                With a true value, a viewer opens the popup of the note when it shows the page. The default is closed.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 text -rect {200 150 220 170} -open 1; dict get [lindex [ztcl::pdf annotations $e 1] end] open} 1
            error {ztcl::pdf annotate $rd 1 text -rect {0 0 9 9} -open maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -size {
            value POINTS
            type number
            default 12
            summary {The size of the text of a `freetext`.}
            description {
                The size is in points, 12 by default. The text is in Helvetica, and its lines fit the width of the box.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 freetext -rect {150 20 290 60} -contents "Draft" -size 18; dict get [lindex [ztcl::pdf annotations $e 1] end] size} 18.0
            error {ztcl::pdf annotate $rd 1 freetext -rect {0 0 9 9} -size 0} {the size is a number above 0, up to 1000} {ZTCL PDF VALUE}
        }
    }

    subcommand annotset {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf annotset DOC PAGE INDEX OPTION VALUE ?OPTION VALUE ...?}
        summary {Changes an annotation of a page of a file of `open`, and draws its appearance again.}
        description {
            The options are those of `annotate`, and each one changes its value only: the other values stay. Each value is checked before the first change. An annotation of a type that `annotate` makes gets a new appearance; another one keeps its appearance.
        }
        returns {An empty string.}
        see {{ztcl::pdf annotate} {ztcl::pdf annotations}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        argument INDEX {
            type integer
            summary {The number of the annotation on the page, from 1, as `annotations` gives it.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotate $e 1 square -rect {50 50 150 100} -contents "Old"; ztcl::pdf annotset $e 1 2 -contents "New" -interior {0.9 0.9 1}; dict get [lindex [ztcl::pdf annotations $e 1] 1] contents} New
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotset $e 1 1 -uri https://example.org/; dict get [lindex [ztcl::pdf annotations $e 1] 0] uri} https://example.org/ -note {The link of the setup goes to a new address.}
        error {ztcl::pdf annotset [ztcl::pdf open $file] 1 5 -contents x} {there is no such annotation on the page} {ZTCL PDF INDEX}
        error {ztcl::pdf annotset $rd 1 1} {wrong # args: should be "ztcl::pdf annotset doc page index option value ?option value ...?"} {TCL WRONGARGS}
    }

    subcommand annotdelete {
        since 1.0.0-beta.17
        synopsis {ztcl::pdf annotdelete DOC PAGE INDEX}
        summary {Removes an annotation from a page of a file of `open`.}
        description {
            The annotations after it move up by one. The popup window of the annotation, if it has one, goes with it.
        }
        returns {An empty string.}
        see {{ztcl::pdf annotations} {ztcl::pdf annotate}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        argument INDEX {
            type integer
            summary {The number of the annotation on the page, from 1.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf annotdelete $e 1 1; llength [ztcl::pdf annotations $e 1]} 0
        error {ztcl::pdf annotdelete [ztcl::pdf open $file] 1 0} {there is no such annotation on the page} {ZTCL PDF INDEX}
        error {ztcl::pdf annotdelete $rd 1} {wrong # args: should be "ztcl::pdf annotdelete doc page index"} {TCL WRONGARGS}
    }

    subcommand pageset {
        synopsis {ztcl::pdf pageset DOC PAGE OPTION VALUE ?OPTION VALUE ...?}
        summary {Sets the rotation or a box of a page of a file of `open`.}
        description {
            Each box is four numbers in points, the lower-left and the upper-right corner. The value is on the page itself, so it stays when the page moves to another document with `insert`. Each value is checked before the first change.
        }
        returns {An empty string.}
        see {{ztcl::pdf pageinfo} {ztcl::pdf set}}
        example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -rotate 90 -mediabox {0 0 100 50}; dict get [ztcl::pdf pageinfo $e 1] size} {50.0 100.0}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGE {
            type integer
            summary {The number of the page, from 1.}
        }
        option -rotate {
            value DEGREES
            type integer
            summary {The turn of the page clockwise, a multiple of 90.}
            description {
                A value of 360 or more, or below 0, is the same turn from 0 to 270.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -rotate -90; dict get [ztcl::pdf pageinfo $e 1] rotate} 270
            error {ztcl::pdf pageset $rd 1 -rotate 45} {the rotation must be a multiple of 90, not 45} {ZTCL PDF VALUE}
        }
        option -mediabox {
            value BOX
            type list
            summary {The media box: the size of the page.}
            description {
                The other boxes of `pageinfo` are cut to it.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -mediabox {0 0 100 50}; dict get [ztcl::pdf pageinfo $e 1] size} {100.0 50.0}
            error {ztcl::pdf pageset $rd 1 -mediabox {0 0 0 0}} {a box must be at least 1 point wide and high} {ZTCL PDF BOX}
        }
        option -cropbox {
            value BOX
            type list
            summary {The crop box: the part of the page that a viewer shows.}
            description {
                `size` of `pageinfo` is the size of the crop box.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -cropbox {10 10 110 60}; dict get [ztcl::pdf pageinfo $e 1] size} {100.0 50.0}
            error {ztcl::pdf pageset $rd 1 -cropbox {0 0 1}} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        option -trimbox {
            value BOX
            type list
            summary {The trim box: the size of the page after the cut in print.}
            description {
                A viewer does not show it.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -trimbox {5 5 295 195}; dict get [ztcl::pdf pageinfo $e 1] trimbox} {5.0 5.0 295.0 195.0}
            error {ztcl::pdf pageset $rd 1 -trimbox x} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        option -bleedbox {
            value BOX
            type list
            summary {The bleed box: the area that a printer fills past the trim box.}
            description {
                A viewer does not show it.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -bleedbox {0 0 300 200}; dict get [ztcl::pdf pageinfo $e 1] bleedbox} {0.0 0.0 300.0 200.0}
            error {ztcl::pdf pageset $rd 1 -bleedbox {a b c d}} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        option -artbox {
            value BOX
            type list
            summary {The art box: the part of the page with its content.}
            description {
                A viewer does not show it.
            }
            example {set e [ztcl::pdf open $file]; ztcl::pdf pageset $e 1 -artbox {20 20 200 180}; dict get [ztcl::pdf pageinfo $e 1] artbox} {20.0 20.0 200.0 180.0}
            error {ztcl::pdf pageset $rd 1 -artbox {}} {a box is a list of four numbers: x0 y0 x1 y1} {ZTCL PDF BOX}
        }
        error {ztcl::pdf pageset $rd 1 -size 1} {bad option "-size": must be -artbox, -bleedbox, -cropbox, -mediabox, -rotate, or -trimbox} {TCL LOOKUP INDEX option -size}
        error {ztcl::pdf pageset $rd 3 -rotate 90} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
    }

    subcommand insert {
        synopsis {ztcl::pdf insert DOC AT SOURCE ?PAGES?}
        summary {Copies pages of a document of `open` into a file of `open`, before a page: a merge of two files.}
        description {
            Each page comes with a copy of all that it uses: its content, its fonts, its images, and its annotations. A link or a destination to a page of SOURCE that is not copied becomes empty. SOURCE can be DOC, to copy pages of the same file.

            The pages go before the page AT. AT one past the count of pages adds them at the end.
        }
        returns {The count of pages of DOC.}
        see {{ztcl::pdf remove} {ztcl::pdf move}}
        argument DOC {
            type handle
            summary {A document of `open`, which gets the pages.}
        }
        argument AT {
            type integer
            summary {The number of the page that the copies go before, from 1.}
        }
        argument SOURCE {
            type handle
            summary {A document of `open`, which gives the pages.}
        }
        argument PAGES {
            type list
            optional
            summary {The numbers of the pages of SOURCE to copy, from 1, in the order to put them: all of them when it is not given.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf insert $e 3 $rd} 4
        example {set e [ztcl::pdf open $file]; ztcl::pdf insert $e 1 $rd {2}; lmap x [dict get [ztcl::pdf pageinfo $e 1] size] {format %g $x}} {595.276 841.89}
        error {ztcl::pdf insert $rd 4 $rd} {there is no page 4 to insert before: the document has 2 pages} {ZTCL PDF INDEX}
        error {ztcl::pdf insert $rd 1 $rd {9}} {there is no page 9: the document has 2 pages} {ZTCL PDF INDEX}
    }

    subcommand remove {
        synopsis {ztcl::pdf remove DOC PAGES}
        summary {Removes pages from a file of `open`.}
        description {
            A link, a destination, or an item of the outline to a removed page becomes empty when `bytes` writes the file in full.
        }
        returns {The count of pages that stay.}
        see {{ztcl::pdf insert} {ztcl::pdf move}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PAGES {
            type list
            summary {The numbers of the pages, from 1.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf remove $e 1} 1
        example {set e [ztcl::pdf open $file]; ztcl::pdf remove $e {1 2}} 0
        error {ztcl::pdf remove $rd 3} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
    }

    subcommand move {
        synopsis {ztcl::pdf move DOC FROM TO}
        summary {Moves a page of a file of `open` to another place.}
        description {
            After the move the page has the number TO, and the pages between move up or down by one.
        }
        returns {An empty string.}
        see {{ztcl::pdf insert} {ztcl::pdf remove}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument FROM {
            type integer
            summary {The number of the page to move, from 1.}
        }
        argument TO {
            type integer
            summary {Its new number, from 1.}
        }
        example {set e [ztcl::pdf open $file]; ztcl::pdf move $e 2 1; dict get [ztcl::pdf pageinfo $e 2] size} {300.0 200.0}
        error {ztcl::pdf move $rd 1 3} {there is no page 3: the document has 2 pages} {ZTCL PDF INDEX}
    }

    subcommand metadata {
        synopsis {ztcl::pdf metadata DOC ?XMP?}
        summary {Gives or sets the XMP metadata of a file of `open`.}
        description {
            With no XMP, gives the XMP packet of the catalog as text, or an empty string for a file with none. With XMP, puts the packet in a new stream of the catalog. A PDF/A file needs XMP that agrees with the document information.
        }
        returns {The XMP text, or an empty string.}
        see {{ztcl::pdf info}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument XMP {
            type string
            optional
            summary {The new XMP packet.}
        }
        example {ztcl::pdf metadata $rd} {}
        example {set e [ztcl::pdf open $file]; ztcl::pdf metadata $e {<x:xmpmeta xmlns:x="adobe:ns:meta/"/>}; ztcl::pdf metadata $e} {<x:xmpmeta xmlns:x="adobe:ns:meta/"/>}
        error {ztcl::pdf metadata $rd a b} {wrong # args: should be "ztcl::pdf metadata doc ?xmp?"} {TCL WRONGARGS}
    }

    subcommand get {
        synopsis {ztcl::pdf get DOC PATH ?-plain BOOLEAN? ?-resolve BOOLEAN?}
        summary {Gives an object of a file of `open`, by its path from the trailer or from a reference.}
        description {
            PATH is a list of keys of dictionaries and indexes of arrays, from the trailer of the file: `{Root Pages Kids 0}` is the first kid of the page tree. A path that starts with a reference such as `{4 0 R}` starts at that object: the `ref` of `pageinfo` is the start of a path to a page. Each step follows a reference. An empty path is the trailer.

            The object is a typed list, so that a script can tell each type of PDF from the others:

            - `null`, `{bool true}`, `{int 3}`, `{real 0.5}`
            - `{name Page}`, `{string BYTES}`
            - `{array {ITEM ...}}`, with each item typed
            - `{dict {KEY ITEM ...}}`, with each item typed
            - `{stream {KEY ITEM ...}}`, the dictionary of a stream, whose data `stream` gives
            - `{ref 4 0}`, a reference to an object
        }
        returns {A typed object, or a plain value with `-plain 1`.}
        see {{ztcl::pdf stream} {ztcl::pdf pageinfo}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PATH {
            type list
            summary {The keys and the indexes from the trailer, or from a first reference.}
        }
        example {ztcl::pdf get $rd {Root Type}} {name Catalog}
        example {lindex [ztcl::pdf get $rd {Root Pages}] 0} ref
        example {ztcl::pdf get $rd {Root Pages Count}} {int 2}
        example {set r [dict get [ztcl::pdf pageinfo $rd 1] ref]; ztcl::pdf get $rd [list $r Annots 0 A URI] -plain 1} https://example.com/
        error {ztcl::pdf get $rd {Root Nope}} {the dictionary at {Root} has no key "Nope"} {ZTCL PDF PATH}
        error {ztcl::pdf get $rd {Root Pages Kids 5}} {the array at {Root Pages Kids} has 2 elements: there is no element 5} {ZTCL PDF PATH}
        error {ztcl::pdf get $rd {Root Type x}} {the object at {Root Type} is not a dictionary or an array} {ZTCL PDF PATH}
        error {ztcl::pdf get $rd {} -x 1} {bad option "-x": must be -plain or -resolve} {TCL LOOKUP INDEX option -x}
        option -plain {
            value BOOLEAN
            type boolean
            default 0
            summary {Gives the object as plain Tcl values with no types.}
            description {
                A number is a number, a name is its text, a string is its text as Unicode, an array is a list, a dictionary or the dictionary of a stream is a dict, a null is an empty string, and a reference is `N G R`. A text string of PDF is UTF-16 with its mark, UTF-8 with its mark, or PDFDocEncoding, and each gives the same text.
            }
            example {ztcl::pdf get $rd {Root Pages Count} -plain 1} 2
            example {ztcl::pdf get $rd {Info Title} -plain 1} {Field notes}
            noerrors {Each boolean value is valid.}
        }
        option -resolve {
            value BOOLEAN
            type boolean
            default 0
            summary {Gives the object that a reference at the end of the path is to.}
            description {
                With a false value a reference at the end of the path stays a reference, so a script can see which objects are shared.
            }
            example {lindex [ztcl::pdf get $rd {Root Pages} -resolve 1] 0} dict
            noerrors {Each boolean value is valid.}
        }
    }

    subcommand stream {
        synopsis {ztcl::pdf stream DOC PATH ?-raw BOOLEAN?}
        summary {Gives the decoded data of a stream of a file of `open`.}
        description {
            PATH is a path as for `get`, to a stream. The data is decoded by the filters of the stream: FlateDecode, LZWDecode, ASCII85Decode, ASCIIHexDecode, and RunLengthDecode, with the predictors of PNG and of TIFF. An image filter ends the decoding: the data of a stream in DCTDecode is a JPEG file, and of JPXDecode a JPEG 2000 file. CCITTFaxDecode and JBIG2Decode give their data too.

            Damaged compressed data gives the data up to the damage. A stream has at most 1 GiB once decoded.
        }
        returns {A byte string.}
        see {{ztcl::pdf get}}
        argument DOC {
            type handle
            summary {A document of `open`.}
        }
        argument PATH {
            type list
            summary {The path of the stream.}
        }
        example {set r [dict get [ztcl::pdf pageinfo $rd 1] ref]; string is ascii [ztcl::pdf stream $rd [list $r Contents]]} 1
        error {ztcl::pdf stream $rd Root} {the object at {Root} is not a stream} {ZTCL PDF TYPE}
        error {ztcl::pdf stream $rd} {wrong # args: should be "ztcl::pdf stream doc path ?-raw bool?"} {TCL WRONGARGS}
        error {ztcl::pdf stream nodoc Root} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        option -raw {
            value BOOLEAN
            type boolean
            default 0
            summary {Gives the data of the stream as the file has it, with no decoding.}
            description {With a false value the data goes through the filters of the stream, such as FlateDecode. With a true value it is the bytes of the file.}
            noerrors {Each boolean value is valid.}
            example {set r [dict get [ztcl::pdf pageinfo $rd 1] ref]; expr {[string length [ztcl::pdf stream $rd [list $r Contents] -raw 1]] > 0}} 1
        }
    }
}
