# References for the Markdown reader

The reader of `src/markdown/` is new code, written from the two specs below. ztcl reads no code of cmark, cmark-gfm, markdown-it, or another Markdown library. The design is [docs/dev/markdown.md](../dev/markdown.md).

## The CommonMark spec

CommonMark Spec, version 0.31.2, by John MacFarlane. https://spec.commonmark.org/0.31.2/. **License:** CC BY-SA 4.0. **What ztcl takes:** the rules of the blocks and the inlines, the parsing strategy of appendix A (the open containers, the lazy lines, the delimiter list with the lower bound of the openers, the bracket stack), and the HTML form of the examples. **How ztcl uses the file:** `tools/test/markdown-spec.tcl` fetches `spec.txt` of the tag `0.31.2` from https://github.com/commonmark/commonmark-spec, checks its SHA-256, and runs its 652 examples. The file is not in the repository.

## The GFM spec

GitHub Flavored Markdown Spec, the file `test/spec.txt` of cmark-gfm at the tag `0.29.0.gfm.14`, https://github.com/github/cmark-gfm. The spec text is at https://github.github.com/gfm/. **License:** CC BY-SA 4.0. **What ztcl takes:** the rules of the extensions: tables, task list items, strikethrough, extended autolinks, and the filter of raw HTML tags. **How ztcl uses the file:** `tools/test/markdown-spec.tcl` fetches it, checks its SHA-256, and runs each example that names an extension. The file is not in the repository.

## The named character references of HTML

The HTML Standard, section 13.5, https://html.spec.whatwg.org/multipage/named-characters.html, and its file https://html.spec.whatwg.org/entities.json. **License:** CC BY 4.0. **What ztcl takes:** the names and the code points. `tools/gen/markdown-entities.tcl` reads `entities.json` and writes `src/markdown/entities.zig`: each name that ends with `;`, without the `&` and the `;`, in sorted order.
