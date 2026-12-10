# Module `ztcl::text`

`ztcl::text` cuts text into the units that a reader sees: grapheme clusters, words, and sentences. It also gives the display width of text in columns. The rules are those of Unicode 18.0.0: UAX #29 for the segments, and UAX #11 with UTS #51 for the width. [References](../references/text.md) lists the sources.

Tcl counts code points. A user sees one character in `e` + U+0301 (a combining accent), in a flag (two regional indicators), and in a family emoji (several emoji joined by U+200D). `string length` gives 2, 2, and 5 for them. A grapheme cluster is the unit of the user:

<!-- run -->
```tcl
package require ztcl::text
set s "é\U1F1FA\U1F1F8\U1F468‍\U1F469‍\U1F467"
puts [string length $s]               ;# 9
puts [string length -grapheme $s]     ;# 3
puts [llength [ztcl::text graphemes $s]]   ;# 3
```

The module needs no capability. The `-grapheme` forms of `string` and `split` need the module in the build, and no `package require`. The plain forms of `string length`, `string index`, `string range`, `string reverse`, and `split` keep the behavior of Tcl.

## Synopsis

```tcl
package require ztcl::text
ztcl::text graphemes STRING
ztcl::text words ?-all? STRING
ztcl::text sentences STRING
ztcl::text width ?-ambiguous narrow|wide? STRING
ztcl::text bounds ?-unit grapheme|word|sentence? STRING
ztcl::text find ?-not? ?-start INDEX? CHARS STRING
ztcl::text count ?-not? CHARS STRING

string length -grapheme STRING
string index -grapheme STRING INDEX
string range -grapheme STRING FIRST LAST
string reverse -grapheme STRING
split STRING SPLITCHARS -grapheme
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::text)

| Command | Description |
|---|---|
| [`ztcl::text graphemes STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/graphemes/) | Gives the list of the grapheme clusters of a string. |
| [`ztcl::text words ?-all? STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/words/) | Gives the list of the words of a string. |
| [`ztcl::text sentences STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/sentences/) | Gives the list of the sentences of a string. |
| [`ztcl::text width ?-ambiguous narrow\|wide? STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/width/) | Gives the count of columns of a string in a terminal or a monospace font. |
| [`ztcl::text bounds ?-unit grapheme\|word\|sentence? STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/bounds/) | Gives the character index of each boundary of a string. |
| [`ztcl::text find ?-not? ?-start INDEX? CHARS STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/find/) | Gives the index of the first character of a string that is in a set of characters. |
| [`ztcl::text count ?-not? CHARS STRING`](https://beetlebug.org/ztcl/reference/ztcl-text/count/) | Gives the count of the characters of a string that are in a set of characters. |

[//]: # (end commands)

## Find and count the characters of a set

`find` gives the index of the first character of a string in a set of characters, and `count` gives the count of them. With `-not` they take the characters out of the set. The scan reads a vector of 16 to 64 bytes at a time, as the parsers of ztcl do (the HTML tokenizer, JSON, Markdown, and the parser of Tcl scripts), so one call replaces a loop of `string first` for each character of the set.

<!-- run -->
```tcl
package require ztcl::text
set line "name=value; path=/a/b"
puts [ztcl::text find "=;" $line]              ;# 4
puts [ztcl::text find -start 5 "=;" $line]     ;# 10
puts [ztcl::text count "/" $line]              ;# 2
puts [ztcl::text find -not " " "   indented"]  ;# 3
```

## The -grapheme forms

`string length -grapheme`, `string index -grapheme`, `string range -grapheme`, and `string reverse -grapheme` count in grapheme clusters. The indexes take `end`, `end-N`, and `M+N` as in Tcl. `string reverse -grapheme` keeps the code points of each cluster in order, so an accent stays on its letter.

`split STRING SPLITCHARS -grapheme` cuts at the clusters. An empty `SPLITCHARS` gives each cluster. Else the string is cut at each cluster that is one of the characters of `SPLITCHARS`, so a comma with an accent on it is not a separator. Each form has one more argument than the plain form, so in Tcl each form is an error.

<!-- run -->
```tcl
set s "não"
puts [string length -grapheme $s]
puts [string equal [string index -grapheme $s 1] "ã"]
puts [string equal [string reverse -grapheme $s] "oãn"]
puts [llength [split $s "" -grapheme]]
```

```text
3
1
1
3
```

## Speed

The tables are 23,584 bytes, in three stages, and one lookup gives each property of a code point. A text of ASCII and Latin letters (U+0000 to U+02FF) goes 16 or 32 bytes at a time with vector instructions. A string of 256 bytes or more keeps a list of the byte offset of every 64th cluster until the next garbage collection, so a loop of `string index -grapheme` on one string does not walk from the start each time. [Performance](../performance.md#text) has the numbers.

Each command uses one compute unit for each 4,096 bytes of its string.

## Errors

| Command | Message |
|---|---|
| `ztcl::text width -x a` | `wrong # args: should be "ztcl::text width ?-ambiguous narrow\|wide? string"` |
| `ztcl::text width -ambiguous big a` | `bad value "big": must be narrow or wide` |
| `ztcl::text bounds -unit line a` | `bad unit "line": must be grapheme, word, or sentence` |
| `ztcl::text find -x a b` | `bad option "-x": must be -not or -start` |
| `string length -grapheme x` in a build with no module | `-grapheme needs the module ztcl::text in the build` |

## Platforms

Each target, and WebAssembly. `-Dbatteries=core` leaves the module and its tables out of the build.

## In Zig

`@import("ztcl").text` is the segmenter for a Zig program: `graphemeEnd`, `graphemeBefore`, `skip`, `count`, `Words`, `wordAt`, `Sentences`, `clusterWidth`, and `width`. `ztk` uses it for the cursor, the selection, and the line wrap of its text widgets.
