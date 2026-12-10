# References for the HTML parser

The parser of `src/html/` is new code, written from the HTML Standard below. ztcl reads no code of html5lib, html5ever, lexbor, Gumbo, or another HTML parser. The design is on ztcl#2112.

## The HTML Standard

HTML Living Standard, by WHATWG, chapter 13.2 "Parsing HTML documents", https://html.spec.whatwg.org/multipage/parsing.html, as of 2026-12-09. **License:** CC BY 4.0. **What ztcl takes:** the preprocessing of the input stream (13.2.3.5), the names of the parse errors (13.2.2), and the 84 states of the tokenizer (13.2.5), with the character references and the table of 13.2.5.84 for the C1 range. Each state is one case of `src/html/tokenizer.zig`, with its section number. Then the tree construction (13.2.4 and 13.2.6): the stack of open elements and its scopes, the list of active formatting elements, the adoption agency algorithm, and the 23 insertion modes, in `src/html/builder.zig` and `src/html/stack.zig`, and the HTML fragment parsing algorithm (13.4) for `parseFragment`. Then the HTML fragment serialization algorithm (13.3, "Serializing HTML fragments"), with its rules for void elements, raw text, the names of attributes in a namespace, and the escape of a string, in `src/html/serialize.zig`. From chapter 4.10 "Forms", https://html.spec.whatwg.org/multipage/form-elements.html: the list of options of a `select`, its selectedness setting algorithm, and the clone of the selected `option` into each `selectedcontent` (4.10.7 and 4.10.12), in `src/html/select.zig`.

## The named character references

The HTML Standard, section 13.5, https://html.spec.whatwg.org/multipage/named-characters.html, and its file https://html.spec.whatwg.org/entities.json. **License:** CC BY 4.0. **What ztcl takes:** the names and the code points. `tools/gen/html-entities.tcl` reads `entities.json` and writes `src/html/entity_table.zig`: all 2,231 names, with their `;` when they have one, without the `&`, in sorted order.

## html5lib-tests

https://github.com/html5lib/html5lib-tests, at the commit c5495c539ca8a79c3c5107f5f14010bcff9a35d5. **License:** MIT. **What ztcl takes:** the test data of `tokenizer/`: an input, the tokens, and the parse errors with their lines and columns. **How ztcl uses the files:** they are in `tests/html5lib/tokenizer/`, with no change and with their LICENSE, and `zig build html-test` runs them (`tools/test/html5lib.zig`). The column of an error counts UTF-16 code units, and an end of the input inside a processing instruction gives its error at the character after the target: the tokenizer follows both, since the spec gives no position.

## The tree-construction tests of WPT

https://github.com/web-platform-tests/wpt, the directory `html/syntax/parsing/resources/`, at the commit 65785923acdc2f5be7d3dd5ba39e6a732e7fa56f. The tree-construction tests of html5lib-tests moved there in June 2026. **License:** BSD-3-Clause. **What ztcl takes:** the `.dat` files: an input, a context element for a fragment, the parse errors, and the tree. **How ztcl uses the files:** they are in `tests/html5lib/tree-construction/`, with no change and with their LICENSE.md and README.md, and `zig build html-test` parses each input, as a document or as a fragment, with the scripting flag on and off, and checks its tree. The files `scripted_*.dat` need a script to run and are skipped. The number of parse errors is counted apart and fails no test: some inputs list fewer errors than the standard asks for, such as no error for a document with no doctype.
