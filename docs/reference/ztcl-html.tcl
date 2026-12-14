# The command reference: ztcl::html. The format is in
# docs/dev/reference-format.md.

command ztcl::html {
    area ztcl
    since 1.0.0-beta.17
    setup {package require ztcl::html}
    synopsis {ztcl::html SUBCOMMAND ?ARG ...?}
    summary {Parses HTML as a browser does and gives its tree, its HTML, its text, its elements of some names, or its parse errors.}
    description {
        The commands of the HTML parser. The parser follows chapter 13 of the HTML Living Standard: the tokenizer, the tree construction with each insertion mode, foreign content, templates, fragments, and the serialization of 13.3. `tree` gives the tree as nested lists, `html` its HTML, `text` its text, `find` the elements of some names, `errors` the parse errors, and `dump` the tree in the form of the tree-construction tests.

        Load the module with `package require ztcl::html`. It needs no capability, and its output depends only on its arguments. Each subcommand is also the command `ztcl::html::NAME`, such as `ztcl::html::text`, and a unique prefix of a subcommand is the subcommand.

        Each subcommand parses its HTML and gives a plain value, with no handle. The options `-fragment` and `-scripting` are the same for each one. A parse counts in the memory limit and stops with the error `ZTCL HTML SIZE` past 256 bytes of nodes for each byte of input and 1 MiB more. No walk of the tree recurses.
    }
    returns {The result of the subcommand.}
    cost {One compute unit for each 64 bytes of the HTML, and one for each 256 bytes of the result.}
    page modules/html/
    names {ztcl::html::tree ztcl::html::html ztcl::html::text ztcl::html::find ztcl::html::errors ztcl::html::dump}
    see {{ztcl::markdown html}}
    example {ztcl::html text {<p>Pad <b>39A</b>}} {Pad 39A}
    example {ztcl::html html {<p>a<p>b} -fragment div} {<p>a</p><p>b</p>}
    error {ztcl::html bogus} {unknown or ambiguous subcommand "bogus": must be dump, errors, find, html, text, or tree} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::html} {wrong # args: should be "ztcl::html subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand tree {
        synopsis {ztcl::html tree HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?}
        summary {Gives the tree of an HTML text as nested lists.}
        description {Gives `document CHILDREN`, or `fragment CHILDREN` with `-fragment`. Each node is `element NS NAME ATTRIBUTES CHILDREN`, `text TEXT`, `comment TEXT`, `doctype NAME PUBLIC SYSTEM`, or `pi TARGET DATA`. NS is `html`, `svg`, or `math`, and ATTRIBUTES is a dict in the order of the source. The children of a `template` are the nodes of its content. The command stops with the error `ZTCL HTML NESTING` when the elements nest deeper than the nesting limit of scripts.}
        returns {A list: `document` or `fragment`, and the list of the nodes.}
        see {{ztcl::html dump}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        option -fragment {
            type list
            value CONTEXT
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
            description {CONTEXT is a tag name, such as `td` or `textarea`, or `svg NAME` or `math NAME` for an element of SVG or MathML. The context sets the state of the tokenizer and the insertion mode, and the result has the nodes of the fragment with no `html`, `head`, or `body` around them.}
            example {ztcl::html tree {<td>x} -fragment tr} {fragment {{element html td {} {{text x}}}}}
            example {ztcl::html tree {<p>x} -fragment {svg foreignObject}} {fragment {{element html p {} {{text x}}}}}
            error {ztcl::html tree x -fragment {}} {bad context "": must be a tag name, svg NAME, or math NAME} {ZTCL HTML CONTEXT}
            error {ztcl::html tree x -fragment {xml a}} {bad context "xml a": must be a tag name, svg NAME, or math NAME} {ZTCL HTML CONTEXT}
        }
        option -scripting {
            type boolean
            value BOOLEAN
            default 0
            summary {Parses as a browser with scripts on.}
            description {The scripting flag of the parser. With it, the content of a `noscript` element is text. The parser runs no script either way.}
            example {ztcl::html tree {<noscript><b>x</b>} -fragment head -scripting 1} {fragment {{element html noscript {} {{text <b>x</b>}}}}}
            error {ztcl::html tree x -scripting maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
        }
        example {ztcl::html tree {<svg viewBox="0 0 1 1"><circle r="1"/></svg>} -fragment div} {fragment {{element svg svg {viewBox {0 0 1 1}} {{element svg circle {r 1} {}}}}}}
        example {lindex [ztcl::html tree {<!DOCTYPE html>x}] 1 0} {doctype html {} {}}
        error {ztcl::html tree} {wrong # args: should be "ztcl::html tree markup ?-fragment context? ?-scripting bool?"} {TCL WRONGARGS}
        error {ztcl::html tree x -skip a} {bad option "-skip": must be -fragment or -scripting} {TCL LOOKUP INDEX option}
        error {ztcl::html tree [string repeat <div> 3000]} {html nesting is deeper than 2000 levels} {ZTCL HTML NESTING}
    }

    subcommand html {
        synopsis {ztcl::html html HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES?}
        summary {Gives the HTML of the tree of an HTML text.}
        description {Parses HTML and gives the HTML of the children of the document, or of the fragment with `-fragment`, by the serialization algorithm of 13.3 of the standard. Each element gets its end tag, each attribute value goes in double quotes, and `&`, `<`, `>`, U+00A0, and in an attribute `"` go out as character references. The text of `script`, `style`, and the other elements of raw text goes out as it is. A parse of the result does not always give the same tree: the standard gives `<a><table><a>` as one case.}
        returns {A string of HTML.}
        see {{ztcl::html text}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        option -skip {
            type list
            value NAMES
            summary {Leaves out the HTML elements of these names, each with its content.}
            description {Each name is the local name of an element of HTML, such as `script`. An element of SVG or MathML of the same name stays.}
            example {ztcl::html html {<p>a<script>b()</script>c} -fragment div -skip script} {<p>ac</p>}
            error {ztcl::html html x -skip "a \{"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
        }
        example {ztcl::html html {<P TITLE='a"b'>x &lt; y}} {<html><head></head><body><p title="a&quot;b">x &lt; y</p></body></html>}
        example {ztcl::html html {<ul><li>a<li>b</ul>} -fragment body} {<ul><li>a</li><li>b</li></ul>}
        example {ztcl::html html {<br><img src=a.png>} -fragment div} {<br><img src="a.png">}
        error {ztcl::html html} {wrong # args: should be "ztcl::html html markup ?-fragment context? ?-scripting bool? ?-skip names?"} {TCL WRONGARGS}
        error {ztcl::html html x -as text} {bad option "-as": must be -fragment, -scripting, or -skip} {TCL LOOKUP INDEX option}
        option -fragment {
            type {string}
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
        }
        option -scripting {
            type {boolean}
            summary {Parses as a browser with scripts on.}
        }
    }

    subcommand text {
        synopsis {ztcl::html text HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES? ?-blocks SEP?}
        summary {Gives the text of an HTML text.}
        description {Gives the text of the nodes of the tree in order, with the character references decoded, as `textContent` does in the DOM: the content of a `template` is not in it, and the text of a `script` or a `style` is.}
        returns {A string.}
        see {{ztcl::html find}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        option -skip {
            type list
            value NAMES
            summary {Leaves out the HTML elements of these names, each with its content.}
            description {Each name is the local name of an element of HTML. `{script style}` leaves out the code and the style sheets of a page.}
            example {ztcl::html text {<p>Fuel<script>x()</script><style>p{}</style>}} {Fuelx()p{}}
            example {ztcl::html text {<p>Fuel<script>x()</script><style>p{}</style>} -skip {script style}} Fuel
            error {ztcl::html text x -skip "a \{"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
        }
        option -blocks {
            type string
            value SEP
            summary {Puts a separator between the texts of two blocks.}
            description {SEP goes once between two texts with the start or the end of a block element between them, such as `p`, `div`, `li`, `h1`, `td`, `title`, or `br`.}
            example {ztcl::html text {<h1>Pad</h1>Fuel<br>Crew<p>Go} -blocks |} {Pad|Fuel|Crew|Go}
            example {ztcl::html text {<li>a<li><b>b</b>c}} abc
            noerrors {Each string is a separator, and an empty one puts none.}
        }
        example {ztcl::html text {&lt;b&gt; &amp;&nbsp;x}} "<b> & x"
        error {ztcl::html text} {wrong # args: should be "ztcl::html text markup ?-fragment context? ?-scripting bool? ?-skip names? ?-blocks sep?"} {TCL WRONGARGS}
        option -fragment {
            type {string}
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
        }
        option -scripting {
            type {boolean}
            summary {Parses as a browser with scripts on.}
        }
    }

    subcommand find {
        synopsis {ztcl::html find HTML NAMES ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-as tree|html|text? ?-skip NAMES? ?-blocks SEP?}
        summary {Gives the elements of some names of an HTML text.}
        description {Gives each element whose local name is in NAMES, in the order of the tree, in any namespace. The search does not look inside an element that it finds, nor inside the content of a `template`, so the result is linear in the size of the tree. `-skip` and `-blocks` work as they do for `text`, and `-skip` leaves the elements out of the HTML of `-as html` too.}
        returns {A list with an element for each element found.}
        see {{ztcl::html tree} {ztcl::html text}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        argument NAMES {
            type list
            summary {The local names of the elements to find, such as `{h1 h2 a}`.}
        }
        option -as {
            type string
            value tree|html|text
            default tree
            summary {Gives each element as a node of `tree`, as its HTML, or as its text.}
            description {`tree` gives the element in the form of a node of `ztcl::html tree`, `html` gives the element and its content in the serialization of 13.3, and `text` the text of its content, as `ztcl::html text` gives it.}
            example {ztcl::html find {<a href=/fuel>Fuel</a> and <a href=/crew>crew</a>} a} {{element html a {href /fuel} {{text Fuel}}} {element html a {href /crew} {{text crew}}}}
            example {ztcl::html find {<h2>Pad</h2><p>x<h2>Crew</h2>} h2 -as text} {Pad Crew}
            example {ztcl::html find {<div><div>in</div></div>} div -as html} {<div><div>in</div></div>}
            error {ztcl::html find x a -as dict} {bad value "dict": must be tree, html, or text} {TCL LOOKUP INDEX value}
        }
        option -skip {
            type list
            value NAMES
            summary {Leaves out the HTML elements of these names from each element found.}
            description {It works with `-as html` and `-as text`. The search for NAMES still looks inside them.}
            example {ztcl::html find {<p>a<script>b</script>} p -as text -skip script} a
            error {ztcl::html find x a -skip "a \{"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
        }
        option -blocks {
            type string
            value SEP
            summary {Puts a separator between the texts of two blocks of each element found, with `-as text`.}
            description {SEP goes once between two texts of an element found with the start or the end of a block element between them, as `ztcl::html text -blocks` puts it.}
            example {ztcl::html find {<ul><li>a<li>b</ul>} ul -as text -blocks ,} a,b
            noerrors {Each string is a separator, and an empty one puts none.}
        }
        example {ztcl::html find {<svg><title>t</title></svg>} title} {{element svg title {} {{text t}}}}
        example {ztcl::html find {<template><a>x</a></template>} a} {}
        error {ztcl::html find x} {wrong # args: should be "ztcl::html find markup names ?-fragment context? ?-scripting bool? ?-as tree|html|text? ?-skip names? ?-blocks sep?"} {TCL WRONGARGS}
        option -fragment {
            type {string}
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
        }
        option -scripting {
            type {boolean}
            summary {Parses as a browser with scripts on.}
        }
    }

    subcommand errors {
        synopsis {ztcl::html errors HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?}
        summary {Gives the parse errors of an HTML text.}
        description {Gives each parse error as `CODE LINE COLUMN`, in the order of the text. CODE is the name of the error in 13.2.2 of the standard, such as `unexpected-null-character`, or a name of the tree construction, such as `unexpected-end-tag`. LINE and COLUMN count from 1, and the column counts characters. A parse error is no error of the command: the parser recovers from each one.}
        returns {A list of lists of three elements.}
        see {{ztcl::html tree}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        example {ztcl::html errors "<!DOCTYPE html><p>a</x>\n<b>é<</b>"} {{unexpected-end-tag 1 24} {invalid-first-character-of-tag-name 2 6}}
        example {ztcl::html errors {<!DOCTYPE html><p>ok</p>}} {}
        example {ztcl::html errors {<td>} -fragment tr} {}
        error {ztcl::html errors} {wrong # args: should be "ztcl::html errors markup ?-fragment context? ?-scripting bool?"} {TCL WRONGARGS}
        option -fragment {
            type {string}
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
        }
        option -scripting {
            type {boolean}
            summary {Parses as a browser with scripts on.}
        }
    }

    subcommand dump {
        synopsis {ztcl::html dump HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?}
        summary {Gives the tree of an HTML text in the form of the tree-construction tests.}
        description {Gives a line for each node, as the tree-construction tests of html5lib-tests and of the Web Platform Tests write a tree: `| `, two spaces for each level, then the node. The attributes of an element follow it on lines of their own, in the order of their names. The command stops with the error `ZTCL HTML NESTING` when the elements nest deeper than the nesting limit of scripts, since the indent grows with the depth.}
        returns {A string with a line for each node and each attribute.}
        see {{ztcl::html tree}}
        argument HTML {
            type string
            summary {The HTML text.}
        }
        example {ztcl::html dump {<b id=x>a} -fragment div} "| <b>\n|   id=\"x\"\n|   \"a\"\n"
        example {ztcl::html dump {<math><mi>x} -fragment div} "| <math math>\n|   <math mi>\n|     \"x\"\n"
        error {ztcl::html dump} {wrong # args: should be "ztcl::html dump markup ?-fragment context? ?-scripting bool?"} {TCL WRONGARGS}
        option -fragment {
            type {string}
            summary {Parses the HTML as the content of an element, as `innerHTML` does.}
        }
        option -scripting {
            type {boolean}
            summary {Parses as a browser with scripts on.}
        }
    }
}
