# The command reference: ztcl::pdf. The format is in
# docs/dev/reference-format.md.

command ztcl::pdf {
    area ztcl
    since 1.0.0-beta.1
    flags {--allow file,channels}
    setup {
        package require ztcl::pdf
        # The check runs in a folder zig-out/refdoc-run/N of the repository,
        # so the fonts and images of the repository are three folders up.
        proc slurp {path} { set f [open $path rb]; set data [read $f]; close $f; return $data }
        set serif [slurp ../../../book/fonts/SourceSerif4-Regular.ttf]
        set png [slurp ../../../docs/images/pdf/labels.png]
        set doc [ztcl::pdf create]
        set font [ztcl::pdf font $doc $serif]
        set page [ztcl::pdf page $doc]
    }
    synopsis {ztcl::pdf SUBCOMMAND ?ARG ...?}
    summary {Makes a PDF document with pages, text in embedded TrueType fonts, rectangles, lines, images, links, an outline, and the document information.}
    description {
        Makes PDF 1.7 files in memory. A script makes a document with `create`, adds fonts, pages, and images, draws on the pages, and gets the bytes of the file with `bytes`. Load the module with `package require ztcl::pdf`.

        The module needs no capability and reads or writes no file: a script gives it the bytes of each font and image, and writes the bytes of the PDF to a channel of its own. The native builds and `ztcl-shell.wasm` have the module, and `ztcl.wasm` does not.

        A document has a handle such as `pdf0`. A page, a font, and an image have a number in their document, from 0. The coordinates are in points (1/72 inch) from the lower-left corner of the page. A text position is the left end of the baseline. A color is a list of three numbers from 0 to 1, red, green, and blue: `{0.1 0.2 0.5}`.

        Each font goes into the file as a subset with only the glyphs that the document uses, with the widths and a map back to Unicode, so a reader can copy and search the text. The streams are compressed with Flate unless `create -compress 0`. The same calls give the same bytes.

        A font or an image has at most 64 MiB, and a document has at most 100,000 pages. A subcommand name has no short form.

        The examples of this page run with `--allow file,channels`. The setup reads a font and an image of the repository, and makes the document `$doc` with the font `$font` and the page `$page`.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 4,096 bytes of a font, an image, or the output, and one for each 256 bytes of text.}
    page modules/pdf/
    see {ztcl::typeset binary}
    example {ztcl::pdf text $doc $page $font 24 72 760 "Hello, PDF"} 124.056
    example {string range [ztcl::pdf bytes $doc] 0 7} %PDF-1.7
    example {ztcl::pdf pages $doc} 1
    error {ztcl::pdf crea} {unknown subcommand "crea": must be bytes, create, delete, dest, font, image, info, line, link, measure, outline, page, pages, place, rect, or text} {TCL LOOKUP SUBCOMMAND crea} -note {A subcommand has no short form.}
    error {ztcl::pdf} {wrong # args: should be "ztcl::pdf create|font|page|text|measure|rect|line|image|place|link|dest|outline|info|bytes|pages|delete ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::pdf pages nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}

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
                With a false value the streams of the file stay as plain text, to read the file in a text editor. The value is a boolean of Tcl, so `no`, `false`, and `off` are false too.
            }
            example {set u [ztcl::pdf create -compress 0]; ztcl::pdf page $u; regexp FlateDecode [ztcl::pdf bytes $u]} 0
            example {regexp FlateDecode [ztcl::pdf bytes $doc]} 1
            error {ztcl::pdf create -compress maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
    }

    subcommand font {
        synopsis {ztcl::pdf font DOC BYTES}
        summary {Adds a TrueType font to a document and gives its number.}
        description {
            Reads a TrueType font from the bytes of its file and adds it to the document. The first font has the number 0. A font with CFF outlines, a font collection, or a variable font gives the error `ZTCL PDF UNSUPPORTED`.

            Read the file with a channel in binary mode, such as `open $path rb`. The same bytes added twice give two fonts.
        }
        returns {The number of the font in the document.}
        see {{ztcl::pdf text} {ztcl::pdf measure} {ztcl::typeset font load}}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        argument BYTES {
            type {byte string}
            summary {The bytes of a .ttf file.}
        }
        example {ztcl::pdf font $doc $serif} 1 -note {The setup added the font 0.}
        error {ztcl::pdf font $doc abc} {the font is not a valid TrueType font} {ZTCL PDF FONT}
        error {ztcl::pdf font nodoc $serif} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::pdf font $doc} {wrong # args: should be "ztcl::pdf font doc bytes"} {TCL WRONGARGS}
    }

    subcommand page {
        synopsis {ztcl::pdf page DOC ?WIDTH HEIGHT?}
        summary {Adds a page to a document and gives its number.}
        description {
            Adds a page at the end of the document. The first page has the number 0. With no size the page is A4, 595.276 by 841.89 points. US Letter is 612 by 792. Each side is from 1 to 14,400 points.
        }
        returns {The number of the page.}
        see {{ztcl::pdf pages}}
        argument DOC {
            type handle
            summary {A document of `create`.}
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
        }
        returns {The width of the text in points.}
        see {{ztcl::pdf measure} {ztcl::typeset break}}
        argument DOC {
            type handle
            summary {A document of `create`.}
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
            summary {A document of `create`.}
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
            Fills the rectangle with its lower-left corner at X and Y. The rectangle has no outline: draw one with four calls of `line`. A shape drawn later goes over the ones before it, so a background goes first.
        }
        returns {An empty string.}
        see {{ztcl::pdf line}}
        argument DOC {
            type handle
            summary {A document of `create`.}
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
            summary {A document of `create`.}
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
            summary {A document of `create`.}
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
            summary {A document of `create`.}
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

            A link has one of the two options. A NAME with no `dest` is an error of `bytes`, so a `dest` can come after the link.
        }
        returns {An empty string.}
        see {{ztcl::pdf dest} {ztcl::pdf outline}}
        argument DOC {
            type handle
            summary {A document of `create`.}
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
        synopsis {ztcl::pdf info DOC KEY VALUE}
        summary {Sets the title, the author, the subject, or the keywords of a document.}
        description {
            Sets one field of the document information, which a reader shows in the properties of the file. KEY is `Title`, `Author`, `Subject`, or `Keywords`, in any case of the letters.
        }
        returns {An empty string.}
        see {{ztcl::pdf outline}}
        argument DOC {
            type handle
            summary {A document of `create`.}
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
        error {ztcl::pdf info $doc Creator K} {unknown key "Creator": the keys are Title, Author, Subject, and Keywords} {TCL LOOKUP INDEX key Creator}
        error {ztcl::pdf info $doc Title} {wrong # args: should be "ztcl::pdf info doc key value"} {TCL WRONGARGS}
    }

    subcommand bytes {
        synopsis {ztcl::pdf bytes DOC}
        summary {Gives the bytes of the PDF file of a document.}
        description {
            Gives the whole file as a byte string, from `%PDF-1.7` to `%%EOF`. The document stays, so a script can add more pages and call `bytes` again. Write the bytes to a channel in binary mode, such as `open $path wb`.

            A link to a name with no `dest` is an error here.
        }
        returns {A byte string.}
        see {{ztcl::pdf delete} open puts}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        example {string range [ztcl::pdf bytes $doc] 0 7} %PDF-1.7
        example {string trim [string range [ztcl::pdf bytes $doc] end-5 end]} %%EOF
        example {string equal [ztcl::pdf bytes $doc] [ztcl::pdf bytes $doc]} 1
        error {ztcl::pdf bytes nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::pdf bytes $doc x} {wrong # args: should be "ztcl::pdf bytes doc"} {TCL WRONGARGS}
    }

    subcommand pages {
        synopsis {ztcl::pdf pages DOC}
        summary {Gives the count of pages of a document.}
        description {
            Gives the count of pages. A new document has 0, and the number of the next page of `page` is this count.
        }
        returns {A non-negative integer.}
        see {{ztcl::pdf page}}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        example {ztcl::pdf pages $doc} 1
        example {ztcl::pdf pages [ztcl::pdf create]} 0
        error {ztcl::pdf pages $doc x} {wrong # args: should be "ztcl::pdf pages doc"} {TCL WRONGARGS}
    }

    subcommand delete {
        synopsis {ztcl::pdf delete DOC}
        summary {Frees a document and its handle.}
        description {
            Frees the document, its fonts, its images, and its pages. A later use of the handle is an error.
        }
        returns {An empty string.}
        see {{ztcl::pdf create}}
        argument DOC {
            type handle
            summary {A document of `create`.}
        }
        example {set d [ztcl::pdf create]; ztcl::pdf delete $d} {}
        example {catch {ztcl::pdf pages $d}} 1
        error {ztcl::pdf delete nodoc} {can not find document "nodoc"} {ZTCL PDF HANDLE}
        error {ztcl::pdf delete} {wrong # args: should be "ztcl::pdf create|font|page|text|measure|rect|line|image|place|link|dest|outline|info|bytes|pages|delete ?arg ...?"} {TCL WRONGARGS}
    }
}
