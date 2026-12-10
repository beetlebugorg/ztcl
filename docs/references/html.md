# References for the HTML parser

The parser of `src/html/` is new code, written from the HTML Standard below. ztcl reads no code of html5lib, html5ever, lexbor, Gumbo, or another HTML parser. The design is on ztcl#2112.

## The HTML Standard

HTML Living Standard, by WHATWG, chapter 13.2 "Parsing HTML documents", https://html.spec.whatwg.org/multipage/parsing.html, as of 2026-12-09. **License:** CC BY 4.0. **What ztcl takes:** the preprocessing of the input stream (13.2.3.5), the names of the parse errors (13.2.2), and the 84 states of the tokenizer (13.2.5), with the character references and the table of 13.2.5.84 for the C1 range. Each state is one case of `src/html/tokenizer.zig`, with its section number.

## The named character references

The HTML Standard, section 13.5, https://html.spec.whatwg.org/multipage/named-characters.html, and its file https://html.spec.whatwg.org/entities.json. **License:** CC BY 4.0. **What ztcl takes:** the names and the code points. `tools/gen/html-entities.tcl` reads `entities.json` and writes `src/html/entity_table.zig`: all 2,231 names, with their `;` when they have one, without the `&`, in sorted order.

## html5lib-tests

https://github.com/html5lib/html5lib-tests, at the commit c5495c539ca8a79c3c5107f5f14010bcff9a35d5. **License:** MIT. **What ztcl takes:** the test data of `tokenizer/`: an input, the tokens, and the parse errors with their lines and columns. **How ztcl uses the files:** they are in `tests/html5lib/tokenizer/`, with no change and with their LICENSE, and `zig build html-test` runs them (`tools/test/html5lib.zig`). The column of an error counts UTF-16 code units, and an end of the input inside a processing instruction gives its error at the character after the target: the tokenizer follows both, since the spec gives no position.
