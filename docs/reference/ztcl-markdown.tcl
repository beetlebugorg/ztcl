# The command reference: ztcl::markdown. The format is in
# docs/dev/reference-format.md.

command ztcl::markdown {
    area ztcl
    since 1.0.0-beta.8
    setup {package require ztcl::markdown}
    synopsis {ztcl::markdown SUBCOMMAND ?ARG ...?}
    summary {Reads Markdown (CommonMark 0.31.2 with the GFM extensions) and gives its HTML, its events, or its tree.}
    description {
        The commands of the Markdown reader. The syntax is CommonMark 0.31.2 with the extensions of GitHub Flavored Markdown: tables, task lists, strike text, extended autolinks, and the filter of raw HTML tags. `html` gives the HTML, `events` gives a flat list of the blocks and the inlines with their byte ranges in the source, and `tree` gives the same data as nested lists.

        Load the module with `package require ztcl::markdown`. It needs no capability, and its output depends only on its arguments. Each subcommand is also the command `ztcl::markdown::NAME`, such as `ztcl::markdown::html`, and a unique prefix of a subcommand is the subcommand.

        A read counts in the memory limit, and it stops with the error `ZTCL MARKDOWN NESTING` when the blocks or the inlines nest deeper than the nesting limit of scripts.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 256 bytes of the text in each of the two passes, and one for each step of the work of the delimiters and the brackets.}
    page modules/markdown/
    names {ztcl::markdown::html ztcl::markdown::events ztcl::markdown::tree}
    see {{ztcl::text graphemes}}
    example {ztcl::markdown html "# Launch"} "<h1>Launch</h1>\n"
    example {llength [ztcl::markdown events "*a*"]} 7
    error {ztcl::markdown bogus} {unknown or ambiguous subcommand "bogus": must be events, html, or tree} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::markdown} {wrong # args: should be "ztcl::markdown subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand html {
        synopsis {ztcl::markdown html TEXT ?-gfm VALUE? ?-html escape|keep? ?-ids BOOLEAN? ?-fence CMD? ?-link CMD? ?-heading CMD?}
        summary {Gives the HTML of a Markdown text.}
        description {Gives the HTML of TEXT in the form of the reference implementation of CommonMark: each block on its own line, `<hr />` and `<br />`, and the paragraphs of a tight list with no `<p>`. Raw HTML in TEXT goes out as text unless `-html keep` is given. The hooks `-fence`, `-link`, and `-heading` are command prefixes that run in the interpreter during the render, and an error of a hook is the error of the command.}
        returns {A string of HTML.}
        see {{ztcl::markdown events}}
        argument TEXT {
            type string
            summary {The Markdown text.}
        }
        option -gfm {
            type {boolean or list}
            value VALUE
            default 1
            summary {Turns the GFM extensions on or off.}
            description {A true boolean turns on each extension, and a false one or an empty list gives plain CommonMark. A list of names turns on only those extensions: `table`, `tasklist`, `strike`, `autolink`, and `tagfilter`.}
            example {ztcl::markdown html "~~x~~ www.a.org" -gfm strike} "<p><del>x</del> www.a.org</p>\n"
            example {ztcl::markdown html "~~x~~" -gfm 0} "<p>~~x~~</p>\n"
            error {ztcl::markdown html x -gfm {table nope}} {bad extension "nope": must be table, tasklist, strike, autolink, or tagfilter} {TCL LOOKUP INDEX value}
        }
        option -html {
            type string
            value escape|keep
            default escape
            summary {Writes raw HTML of the text as text or as HTML.}
            description {With `escape`, the raw HTML of TEXT goes out with `<`, `>`, `&`, and `"` as character references. With `keep`, it goes out as it is, and with the GFM extension `tagfilter` the `<` of the tags `title`, `textarea`, `style`, `xmp`, `iframe`, `noembed`, `noframes`, `script`, and `plaintext` becomes `&lt;`.}
            example {ztcl::markdown html "a <b>c</b>"} "<p>a &lt;b&gt;c&lt;/b&gt;</p>\n"
            example {ztcl::markdown html "a <b>c</b>" -html keep} "<p>a <b>c</b></p>\n"
            error {ztcl::markdown html x -html raw} {bad value "raw": must be escape or keep} {TCL LOOKUP INDEX value}
        }
        option -ids {
            type boolean
            value BOOLEAN
            default 0
            summary {Gives each heading an id from its text.}
            description {The id is the slug of the text of the heading: lower case, only letters, digits, `_`, `-`, and spaces, and each run of spaces as one `-`. A slug that came before gets `-1`, `-2`, and so on. The rule is the rule of the anchors of the ztcl site.}
            example {ztcl::markdown html "## Fuel and crew\n\n## Fuel and crew" -ids 1} "<h2 id=\"fuel-and-crew\">Fuel and crew</h2>\n<h2 id=\"fuel-and-crew-1\">Fuel and crew</h2>\n"
            error {ztcl::markdown html x -ids maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        option -fence {
            type {command prefix}
            value CMD
            summary {Runs a command for each fenced code block.}
            description {CMD runs with two more words: the info string of the block and its text. A result other than the empty string replaces the HTML of the block.}
            example {ztcl::markdown html "```dot\na\n```" -fence {apply {{info text} {return "<svg>$info</svg>"}}}} "<svg>dot</svg>\n"
            error {ztcl::markdown html "```\na\n```" -fence {apply {args {error boom}}}} boom NONE
        }
        option -link {
            type {command prefix}
            value CMD
            summary {Runs a command for the URL of each link and image.}
            description {CMD runs with the URL as one more word, and its result is the URL to write.}
            example {ztcl::markdown html {[the pad](pad.md)} -link {string map {.md .html}}} "<p><a href=\"pad.html\">the pad</a></p>\n"
            error {ztcl::markdown html {[a](/x)} -link {error boom}} boom NONE
        }
        option -heading {
            type {command prefix}
            value CMD
            summary {Runs a command for each heading, and its result is the id of the heading.}
            description {CMD runs with three more words: the level, the text, and the id that `-ids` gives. Each heading gets the result as its `id`, with or without `-ids`.}
            example {ztcl::markdown html "## Two words" -heading {apply {{level text id} {return h$level-$id}}}} "<h2 id=\"h2-two-words\">Two words</h2>\n"
            error {ztcl::markdown html "# a" -heading {apply {args {error no}}}} no NONE
        }
        example {ztcl::markdown html "The pad is *clear*."} "<p>The pad is <em>clear</em>.</p>\n"
        example {ztcl::markdown html "- \[x\] fuel"} "<ul>\n<li><input checked=\"\" disabled=\"\" type=\"checkbox\"> fuel</li>\n</ul>\n"
        error {ztcl::markdown html} {wrong # args: should be "ztcl::markdown html text ?-gfm value? ?-html escape|keep? ?-ids bool? ?-fence cmd? ?-link cmd? ?-heading cmd?"} {TCL WRONGARGS}
        error {ztcl::markdown html x -bogus 1} {bad option "-bogus": must be -gfm, -html, -ids, -fence, -link, or -heading} {TCL LOOKUP INDEX option}
    }

    subcommand events {
        synopsis {ztcl::markdown events TEXT ?-gfm VALUE? ?-positions chars|bytes|lines? ?-ids BOOLEAN?}
        summary {Gives the blocks and the inlines of a Markdown text as a flat list of events.}
        description {
            Gives a list of events in the order of the text. An event is one of four forms:

            - `enter KIND START END ATTRIBUTES`: the start of a block or an inline, with its range in the source and a dict of its attributes.
            - `exit KIND`: its end.
            - `text START END ?BYTES?`: text. BYTES is there when the text is not the bytes of its range: an escape, a character reference, or the text of a code block without the prefixes of its containers.
            - `break START END soft|hard`: a line break.

            The kinds are `document`, `quote`, `list`, `item`, `task`, `paragraph`, `heading`, `code`, `html`, `rule`, `table`, `row`, `cell`, `emphasis`, `strong`, `strike`, `codespan`, `htmlspan`, `link`, and `image`. START is the first byte and END the byte after the last one, as offsets of the UTF-8 bytes of TEXT. A code block, an HTML block, a code span, and raw HTML have their text as one `text` between their enter and their exit. The attributes are `level` (and `id` with `-ids`) of a heading; `type`, `marker`, `start`, and `tight` of a list; `checked` of a task; `fenced` and `info` of a code block; `url` and `title` of a link and an image; `head` of a row; and `align` of a cell.
        }
        returns {A list of events.}
        see {{ztcl::markdown tree} {ztcl::markdown html}}
        argument TEXT {
            type string
            summary {The Markdown text.}
        }
        option -gfm {
            type {boolean or list}
            value VALUE
            default 1
            summary {Turns the GFM extensions on or off, as `-gfm` of `html`.}
            description {A true boolean turns on each extension, a false one gives plain CommonMark, and a list of names turns on only those: `table`, `tasklist`, `strike`, `autolink`, and `tagfilter`.}
            example {lindex [ztcl::markdown events "~~a~~" -gfm 0] 2} {text 0 5}
            error {ztcl::markdown events x -gfm x} {bad extension "x": must be table, tasklist, strike, autolink, or tagfilter} {TCL LOOKUP INDEX value}
        }
        option -positions {
            type string
            value chars|bytes|lines
            default chars
            summary {Gives each position as a character index, a byte offset, or a line and a column.}
            description {With `chars`, a position is an index of the characters of the text, as `string range` takes it. With `bytes`, it is an offset of the UTF-8 bytes of the text, and with `lines` a list of the line and the column, both from 1, where the column counts characters.}
            example {lindex [ztcl::markdown events "a\nb" -positions lines] 3} {break {1 2} {2 1} soft}
            example {lindex [ztcl::markdown events "é *b*"] 3} {enter emphasis 2 5 {}}
            example {lindex [ztcl::markdown events "é *b*" -positions bytes] 3} {enter emphasis 3 6 {}}
            error {ztcl::markdown events x -positions words} {bad value "words": must be chars, bytes, or lines} {TCL LOOKUP INDEX value}
        }
        option -ids {
            type boolean
            value BOOLEAN
            default 0
            summary {Gives each heading the attribute `id`, as `-ids` of `html`.}
            description {The id is the slug of the text of the heading, with `-1`, `-2`, and so on after a slug that came before.}
            example {lindex [ztcl::markdown events "# Go" -ids 1] 1} {enter heading 0 4 {level 1 id go}}
            error {ztcl::markdown events x -ids maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        example {ztcl::markdown events "## Pad *A*"} {{enter document 0 10 {}} {enter heading 0 10 {level 2}} {text 3 7} {enter emphasis 7 10 {}} {text 8 9} {exit emphasis} {exit heading} {exit document}}
        example {lindex [ztcl::markdown events "a &amp; b"] 2} {text 0 9 {a & b}}
        error {ztcl::markdown events} {wrong # args: should be "ztcl::markdown events text ?-gfm value? ?-positions chars|bytes|lines? ?-ids bool?"} {TCL WRONGARGS}
        error {ztcl::markdown events x -html keep} {bad option "-html": must be -gfm, -positions, or -ids} {TCL LOOKUP INDEX option}
    }

    subcommand tree {
        synopsis {ztcl::markdown tree TEXT ?-gfm VALUE? ?-positions chars|bytes|lines? ?-ids BOOLEAN?}
        summary {Gives the blocks and the inlines of a Markdown text as nested lists.}
        description {Gives the `document` node. A node is a list of five elements: the kind, the dict of attributes, the start, the end, and the list of its children. A text and a break have the form of their event in `events`. The options are those of `events`.}
        returns {A nested list.}
        see {{ztcl::markdown events}}
        argument TEXT {
            type string
            summary {The Markdown text.}
        }
        option -gfm {
            type {boolean or list}
            value VALUE
            default 1
            summary {Turns the GFM extensions on or off, as `-gfm` of `html`.}
            description {A true boolean turns on each extension, a false one gives plain CommonMark, and a list of names turns on only those: `table`, `tasklist`, `strike`, `autolink`, and `tagfilter`.}
            example {lindex [ztcl::markdown tree "~~a~~" -gfm strike] 4 0 4 0 0} strike
            error {ztcl::markdown tree x -gfm x} {bad extension "x": must be table, tasklist, strike, autolink, or tagfilter} {TCL LOOKUP INDEX value}
        }
        option -positions {
            type string
            value chars|bytes|lines
            default chars
            summary {Gives each position as a character index, a byte offset, or a line and a column, as `-positions` of `events`.}
            description {With `chars`, a position is an index of the characters of the text. With `bytes`, it is an offset of the UTF-8 bytes of the text, and with `lines` a list of the line and the column, both from 1.}
            example {lrange [ztcl::markdown tree "é" -positions lines] 2 3} {{1 1} {1 2}}
            error {ztcl::markdown tree x -positions words} {bad value "words": must be chars, bytes, or lines} {TCL LOOKUP INDEX value}
        }
        option -ids {
            type boolean
            value BOOLEAN
            default 0
            summary {Gives each heading the attribute `id`, as `-ids` of `html`.}
            description {The id is the slug of the text of the heading, with `-1`, `-2`, and so on after a slug that came before.}
            example {lindex [ztcl::markdown tree "# Go" -ids 1] 4 0 1} {level 1 id go}
            error {ztcl::markdown tree x -ids maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        example {ztcl::markdown tree {Go &amp; [see](/pad)}} {document {} 0 20 {{paragraph {} 0 20 {{text 0 9 {Go & }} {link {url /pad title {}} 9 20 {{text 10 13}}}}}}}
        error {ztcl::markdown tree} {wrong # args: should be "ztcl::markdown tree text ?-gfm value? ?-positions chars|bytes|lines? ?-ids bool?"} {TCL WRONGARGS}
    }
}
