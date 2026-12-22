# The Markdown reader

This folder turns Markdown into HTML, or into a list of what the text contains with the position of each part. It follows CommonMark and the additions of GitHub: tables, task lists, strikethrough, and bare links. The Tcl command is `ztcl::markdown`.

## How it works

Follow `ztcl::markdown html "Some *text*"`:

1. `cmdHtml` in [cmd.zig](cmd.zig) reads the options and calls `events` in [markdown.zig](markdown.zig).
2. The block pass ([block.zig](block.zig)) goes through the lines and builds a tree of paragraphs, lists, quotes, and code blocks. It also collects the link definitions, which can stand after the links that use them.
3. The inline pass ([inline.zig](inline.zig)) then reads the text of each paragraph and finds emphasis, links, and code spans.
4. The result is one flat list of events, in the order of the text: enter a paragraph, text, enter emphasis, and so on. A walk of the tree gives the events of the blocks, and the inline pass gives the events inside each one.
5. `render` in [html.zig](html.zig) writes the HTML from that list.

`ztcl::markdown events` returns the same list to the script, and `tree` nests it. So a difference between the HTML and the events is a problem in `html.zig`, and a wrong event is a problem in one of the two passes.

## Where to look

| To change | Open |
|---|---|
| An option, or a hook such as `-link` or `-fence` | [cmd.zig](cmd.zig) |
| Lists, quotes, headings, tables, code blocks | [block.zig](block.zig) |
| Emphasis, links, code spans, bare links | [inline.zig](inline.zig) |
| The HTML of an element, or the id of a heading | [html.zig](html.zig) |
| What counts as a link target, a tag, or punctuation | [scan.zig](scan.zig) |
| Names such as `&copy;` | `tools/gen/markdown-entities.tcl`, which writes [entities.zig](entities.zig) |

## What to watch out for

- The HTML must match the examples of the CommonMark spec byte for byte, including the line breaks.
- Reading must stay linear in time. Text such as a long run of `*` or `[` can make a simple algorithm very slow, and the reader pays compute units for that work. Keep the bounds in `inline.zig`.
- A read uses one arena and frees it at the end. Copy a result out of it before you return.
- The text of an event can differ from the source at its position, for example after an escape.
- Books use a different reader, [md.zig](../typeset/md.zig) in `src/typeset`.

## How to test it

`zig build test` runs our own examples in [tests.zig](tests.zig) and the tests of the commands in [cmd_tests.zig](cmd_tests.zig). The examples of the two specs need a download, which this tool does:

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/markdown-spec.tcl
```

## Read more

- [The design](../../docs/dev/markdown.md)
- [The module page](../../docs/modules/markdown.md)
- [The specs](../../docs/references/markdown.md)
