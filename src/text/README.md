# Text segmentation and direction

This folder answers questions about text that a count of characters cannot answer. Where does one visible character end when an emoji has several code points? Where are the words and the sentences? How many columns does a text fill in a terminal? In which order does a line with Hebrew or Arabic show?

The commands of `ztcl::text` use it. So do the `-grapheme` options of `string` and `split`, the line editor of the shell (`src/shell/`), and the terminal screens (`src/tui/`).

## How it works

A visible character is a grapheme cluster in the words of Unicode. Take `string length -grapheme` on a flag emoji, which has two code points:

1. `src/stringcmd.zig` sees `-grapheme` and calls `length` in `cmd.zig`.
2. `cmd.zig` charges the compute units for the bytes, and asks `seg.zig` for the count.
3. `seg.zig` looks up the class of each code point in `tables.zig`, and the rules for each pair of classes give the place where a new cluster starts.
4. The two halves of the flag stay together, so the result is 1.

`Words` and `Sentences` in `seg.zig` work in the same way with other classes. For the direction, `resolve` in `bidi.zig` gives each code point a level (even is left to right, odd is right to left), and `reorder` gives the visual order of a line.

## Where to look

| To change | Open |
|---|---|
| A command of `ztcl::text` or a `-grapheme` form | `cmd.zig` |
| How clusters, words, or sentences break | `seg.zig` |
| The width in columns | `seg.zig`: `clusterWidth` and `width` |
| The order of right-to-left text | `bidi.zig` |
| The Unicode data | The generators in `../../tools/gen/` |

## What to watch out for

- `tables.zig` and `bidi_tables.zig` are generated files. Do not edit them. [The generators](../../tools/gen/README.md) (`text-gen.tcl` and `bidi-gen.tcl`) write them from the Unicode data.
- A new Unicode release needs new tables and new test files in `src/testdata/unicode/` in the same change.
- `seg.zig` has a fast path that reads 16 or 32 bytes at a time. It must give the same count as the slow path.
- `cmd.zig` keeps marks for long strings in a cache, so a loop over one string stays fast. A sweep of the collector clears the cache, because a mark must not outlive its string.
- The plain commands, such as `string length`, count code points as Tcl does. Only the `-grapheme` forms use this folder.
- A build without this module still has the `-grapheme` options, and they give an error (`text_cmd` in `src/listcmd.zig`).

## How to test it

```sh
zig build test
zig build text-bench -- FILE    # the speed on a UTF-8 file, on Linux only
```

`tests.zig` and `bidi_tests.zig` run the full test files of the Unicode standard.

## Read more

- [`ztcl::text`](../../docs/modules/text.md): the commands
- [Sources](../../docs/references/text.md): the Unicode files and their versions
