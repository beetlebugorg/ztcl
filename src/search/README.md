# Full-text search

This folder is the module `ztcl::search`. It turns a list of documents into one byte string, a segment, that is an index of their words. A query on a segment gives the documents that match, with the best match first. A script can keep the segment in a variable, a file, or on a web server.

## How it works

```tcl
set seg [ztcl::search index {{Cats "a cat and a dog"} {Birds "a bird"}}]
ztcl::search query $seg cat
```

Building the index:

1. `cmd.zig`: `cmdIndex` reads the titles and texts and calls `build` in `segment.zig`.
2. `words.zig` cuts each text into words and makes them lower case.
3. `build` collects the documents of each word. It gives each pair of word and document a score of 8 bits (BM25: a rare word counts more, and a long document counts less).
4. It writes the words and their document lists, packed with `pack.zig`, into one byte string.

The query:

1. `cmdQuery` opens the bytes with `open` of `read.zig`.
2. `query` cuts the text with the same `words.zig`, finds each word with `lookup`, and reads its documents with `postings`.
3. It adds the scores and sorts: high score first, then the lower document number. Each hit is a list of the document number, the score, and the title.

## Where to look

| To change | Open |
|---|---|
| A command, an option, or an error | `cmd.zig` |
| What counts as a word | `words.zig` |
| The scores | `segment.zig`: `impact`; `read.zig`: `idf` and `query` |
| The layout of the bytes | `segment.zig` to write, `read.zig` to read, `pack.zig` for the numbers |

## What to watch out for

- A segment can come from anywhere, also from an attacker. `read.zig` checks each offset and length, and a bad segment gives an error. A new read needs a check too.
- The index and the query must cut words in the same way. A change of `words.zig` makes old segments give wrong results.
- The same documents must give the same bytes on each host. A change of the layout needs a new `version` in `segment.zig`.
- A title keeps 64 bytes in the segment.
- `unpack` reads 8 bytes at a time, so its input needs 8 readable bytes after its end.
- Several query words mean "any of them". There is no phrase search.

## How to test it

```sh
zig build test
```

`cmd_tests.zig` compares the order of the results with a direct count over the documents. It also changes random bytes of a segment, and each case must give an error or a result.

## Read more

- [`ztcl::search`](../../docs/modules/search.md): the commands
- [The design](../../docs/dev/search-design.md): the format, the measurements, and the plans that go past this module
