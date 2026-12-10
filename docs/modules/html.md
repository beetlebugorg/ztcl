# Module `ztcl::html`

`ztcl::html` parses HTML as a browser does and gives its tree, its HTML, its text, its elements of some names, or its parse errors. The parser follows chapter 13 of the HTML Living Standard of WHATWG: the tokenizer, the tree construction with each insertion mode, foreign content (SVG and MathML), templates, the parse of a fragment in the context of an element, and the serialization of 13.3. It passes each tokenizer test of html5lib-tests and each tree-construction test of the Web Platform Tests with no script. [References](../references/html.md) lists the sources.

<!-- run -->
```tcl
package require ztcl::html
set page {<title>Launch</title><h1>Pad 39A</h1><p>The pad is <b>clear<p>Crew: 4}
puts [ztcl::html html $page]
puts [ztcl::html text $page -blocks "\n"]
puts [ztcl::html find $page b]
```

```text
<html><head><title>Launch</title></head><body><h1>Pad 39A</h1><p>The pad is <b>clear</b></p><p><b>Crew: 4</b></p></body></html>
Launch
Pad 39A
The pad is clear
Crew: 4
{element html b {} {{text clear}}} {element html b {} {{text {Crew: 4}}}}
```

The second `b` is the work of the parser: an open `b` goes on into the next paragraph, as it does in a browser.

The module needs no capability, and its output depends only on its arguments.

## Synopsis

```tcl
package require ztcl::html
ztcl::html tree HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?
ztcl::html html HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES?
ztcl::html text HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES? ?-blocks SEP?
ztcl::html find HTML NAMES ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-as tree|html|text? ?-skip NAMES? ?-blocks SEP?
ztcl::html errors HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?
ztcl::html dump HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::html)

| Command | Description |
|---|---|
| [`ztcl::html tree HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-html/tree/) | Gives the tree of an HTML text as nested lists. |
| [`ztcl::html html HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES?`](https://beetlebug.org/ztcl/reference/ztcl-html/html/) | Gives the HTML of the tree of an HTML text. |
| [`ztcl::html text HTML ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-skip NAMES? ?-blocks SEP?`](https://beetlebug.org/ztcl/reference/ztcl-html/text/) | Gives the text of an HTML text. |
| [`ztcl::html find HTML NAMES ?-fragment CONTEXT? ?-scripting BOOLEAN? ?-as tree\|html\|text? ?-skip NAMES? ?-blocks SEP?`](https://beetlebug.org/ztcl/reference/ztcl-html/find/) | Gives the elements of some names of an HTML text. |
| [`ztcl::html errors HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-html/errors/) | Gives the parse errors of an HTML text. |
| [`ztcl::html dump HTML ?-fragment CONTEXT? ?-scripting BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-html/dump/) | Gives the tree of an HTML text in the form of the tree-construction tests. |

[//]: # (end commands)

## No handles

Each command parses its HTML and gives a plain value. There is no document to free and no state between two calls, so a script cannot use a document after its end or leak one. A parse runs at tens of megabytes a second, and a script that asks two things of a page parses it twice at little cost.

## The tree

`ztcl::html tree` gives `document CHILDREN`, or `fragment CHILDREN` with `-fragment`. Each node in CHILDREN has one of these forms:

| Node | What it is |
|---|---|
| `element NS NAME ATTRIBUTES CHILDREN` | An element. NS is `html`, `svg`, or `math`, NAME is its local name, such as `p` or `foreignObject`, and ATTRIBUTES is a dict of its attributes in the order of the source. |
| `text TEXT` | Text, with its character references decoded. |
| `comment TEXT` | A comment. |
| `doctype NAME PUBLIC SYSTEM` | A document type declaration, with its public and system identifiers. |
| `pi TARGET DATA` | A processing instruction. |

The children of a `template` element are the nodes of its content. An attribute in a namespace has the name that the serialization gives it, such as `xlink:href`.

<!-- run -->
```tcl
package require ztcl::html
puts [ztcl::html tree {<p class=note>Fuel &amp; crew<br>}]
```

```text
document {{element html html {} {{element html head {} {}} {element html body {} {{element html p {class note} {{text {Fuel & crew}} {element html br {} {}}}}}}}}}
```

## Fragments

`-fragment CONTEXT` parses the HTML as the content of an element, as `innerHTML` does in a browser: the context element sets the state of the tokenizer and the insertion mode. CONTEXT is a tag name, such as `td` or `textarea`, or `svg NAME` or `math NAME` for an element of SVG or MathML. The result has the nodes of the fragment, with no `html`, `head`, or `body` around them.

<!-- run -->
```tcl
package require ztcl::html
puts [ztcl::html html {<td>A<td>B} -fragment tr]
puts [ztcl::html html {<b>no tags</b>} -fragment textarea]
```

```text
<td>A</td><td>B</td>
&lt;b&gt;no tags&lt;/b&gt;
```

## Text

`ztcl::html text` gives the text of the nodes in the order of the tree, as `textContent` does in the DOM: the content of a `template` is not in it, and the text of a `script` or a `style` is. `-skip {script style}` leaves them out. `-blocks SEP` puts SEP once between two texts with the start or the end of a block element between them: `address`, `article`, `aside`, `blockquote`, `body`, `br`, `caption`, `dd`, `details`, `dialog`, `div`, `dl`, `dt`, `fieldset`, `figcaption`, `figure`, `footer`, `form`, `h1` to `h6`, `header`, `hgroup`, `hr`, `li`, `main`, `nav`, `ol`, `p`, `pre`, `section`, `summary`, `table`, `td`, `th`, `title`, `tr`, and `ul`.

## Errors

`ztcl::html errors` gives each parse error as `CODE LINE COLUMN`, in the order of the text. CODE is the name of 13.2.2 of the standard, such as `unexpected-null-character`, or a name of the tree construction such as `unexpected-end-tag`. LINE and COLUMN count from 1, and the column counts characters. A parse error is no error of the command: the parser recovers from each one, as a browser does.

## Limits

The parser reads hostile input with no crash and with time and memory in proportion to the input:

- The tree counts in the memory limit of the interpreter. A parse stops with the error `ZTCL HTML SIZE` past 256 bytes of nodes for each byte of input and 1 MiB more, which a document of thousands of clones of formatting elements can reach.
- No walk of the tree recurses, so a deep tree needs no deep call stack. `tree` and `dump` stop with the error `ZTCL HTML NESTING` when the elements nest deeper than the nesting limit of scripts, since a value of nested lists and the indent of a dump grow with the depth.
- Each result is linear in the size of the tree. `find` does not look inside an element that it finds, so nested matches cannot give a result of quadratic size.
- A parse costs one compute unit for each 64 bytes of the HTML, and a result one for each 256 bytes of it.

## Conformance

`zig build html-test` runs the tests of the parser with no build of ztcl: the 14 tokenizer test files of html5lib-tests and the 62 tree-construction files of the Web Platform Tests, their fragment cases too, and all of them pass. The 4 files `scripted_*.dat` need a script to run, and the parser runs no script. `zig build html-fuzz` runs random inputs against the invariants of the tree, and checks that the time of 58 patterns of input grows in proportion to their size.

The serialization of 13.3 does not always give HTML that parses back into the same tree. The standard gives `<a><table><a>` as one case: the parser nests the second `a` in the first one, and a parse of its serialization does not.
