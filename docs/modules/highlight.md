# Module `ztcl::highlight`

`ztcl::highlight` finds the parts of source code that a viewer shows in color: keywords, strings, comments, numbers, and names. It gives ranges with a class, and the script maps each class to a color of its theme.

The module needs no capability: the result depends only on the language and the text.

<!-- run: native -->
```tcl
package require ztcl::highlight
set text {if (n > 10) return "big"; // done}
foreach {start end class} [ztcl::highlight c $text] {
    puts "$class: [string range $text $start $end-1]"
}
```

```text
keyword: if
punct: (
operator: >
number: 10
punct: )
keyword: return
string: "big"
punct: ;
comment: // done
```

## Commands

[//]: # (commands ztcl::highlight)
[//]: # (end commands)

| Command | Description |
|---|---|
| `ztcl::highlight LANGUAGE TEXT` | Gives a flat list `START END CLASS ...`. START is the offset of the first character of a range, and END is the offset after its last character. The ranges are in order and do not overlap. Text with no class is in no range. |
| `ztcl::highlight language FILENAME ?FIRSTLINE?` | Gives the language of a file: from the extension of FILENAME, or from the program of a `#!` line in FIRSTLINE. The result is `text` when both are not known. The command does not read the file. |
| `ztcl::highlight languages` | Gives the list of the languages. |

A language that is not in the list is an error with the code `ZT HIGHLIGHT LANGUAGE`.

## Languages

| Language | Extensions |
|---|---|
| `tcl` | `tcl`, `tm`, `tk`, `exp` |
| `c` | `c`, `h` |
| `cpp` | `cc`, `cpp`, `cxx`, `c++`, `hh`, `hpp`, `hxx`, `ino` |
| `zig` | `zig`, `zon` |
| `go` | `go` |
| `rust` | `rs` |
| `python` | `py`, `pyi`, `pyw` |
| `javascript` | `js`, `mjs`, `cjs`, `jsx` |
| `typescript` | `ts`, `mts`, `cts`, `tsx` |
| `json` | `json`, `jsonc`, `geojson`, `webmanifest` |
| `sh` | `sh`, `bash`, `zsh`, `ksh` |
| `markdown` | `md`, `markdown` |
| `yaml` | `yaml`, `yml` |
| `toml` | `toml` |
| `diff` | `diff`, `patch` |
| `html` | `html`, `htm`, `xhtml`, `xml`, `svg` |
| `css` | `css` |
| `sql` | `sql` |
| `text` | `txt`, `text`, and each other file |

A code block in Markdown has the colors of its language, and so do a script and a style in HTML.

## Classes

| Class | Use |
|---|---|
| `keyword` | A word of the language, such as `if`. In HTML and CSS, the name of an element. |
| `string` | A string, a character, or a regular expression. In Markdown, code with no known language. |
| `comment` | A comment. |
| `number` | A number, or a color of CSS such as `#fff`. |
| `function` | A name in front of `(`. In Tcl, a command that is not built in. |
| `type` | A built-in type, or a name such as `Point`. In CSS, a class or an id. |
| `operator`, `punct` | Signs, such as `+`, and brackets, commas, and semicolons. |
| `variable` | A variable of a shell or of Tcl, the key of a value in JSON, YAML, and TOML, an attribute, or a property of CSS. |
| `builtin` | A built-in function or constant, such as `len`, `true`, or `@import` of Zig. |
| `heading` | A heading of Markdown, a table of TOML, or a `@@` line of a diff. |
| `link` | A link of Markdown. |

A diff uses four of these classes: an added line is `string`, a removed line is `keyword`, a `@@` line is `heading`, and the lines about the files are `comment`.

## Limits

The scanner has no grammar, so a class can be wrong. In Tcl, a word in braces can be a command or data: the module gives a class to the names of the built-in commands and to names with `::`.

The scan stops at 1 MB of text, and the rest has no class. The time is linear in the size of the text. A call costs one compute unit for each 1,024 bytes and one for each 64 ranges.

[References](../references/highlight.md) lists the sources.
