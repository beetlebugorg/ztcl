# Module `ztcl::search`

`ztcl::search` builds a full-text index of a list of documents and finds the documents of a query, ranked by BM25. The index is one byte string, a segment: a script writes it to a file, serves it over HTTP, or keeps it in a database, and reads it back with no parse step. The same documents give the same bytes on each host.

<!-- run -->
```tcl
package require ztcl::search
set docs {
    {{Fuel pumps} {The fuel pump moves fuel from the tank to the engine.}}
    {{Engines} {An engine burns fuel and air. The engine turns the shaft.}}
    {{Tanks} {A tank holds water or fuel.}}
}
set seg [ztcl::search index $docs]
foreach hit [ztcl::search query $seg {fuel engine}] {
    lassign $hit doc score title
    puts "$doc $title"
}
# 1 Engines
# 0 Fuel pumps
# 2 Tanks
```

The module needs no capability. It reads no file: the script gives the documents and keeps the segment.

## Synopsis

```tcl
package require ztcl::search
ztcl::search index DOCUMENTS ?-block BYTES?
ztcl::search query SEGMENT TEXT ?-limit COUNT?
ztcl::search info SEGMENT
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::search)
[//]: # (end commands)

## Terms and scores

A term is a word in lower case: a run of ASCII letters and digits and of the letters of UTF-8. Punctuation, spaces, and the symbols of Unicode break words. The capitals of Latin-1 fold to lower case, so `Éte` and `éte` are one term. A word of more than 255 bytes is not a term.

A query finds each document with one or more of its terms. The score of a document is the sum, over the terms of the query in it, of the BM25 weight of the term (k1 = 1.2, b = 0.75). The weight of a term in a document is kept in 8 bits, so two scores can be equal where the exact BM25 scores differ by a little. Equal scores go in the order of the documents.

## The segment

A segment has a head, the dictionary of terms in blocks, the lists of the documents of each term in blocks of 128, and the titles. A client that reads a segment over HTTP with Range requests gets the head first, then one block of the dictionary and the lists of the documents of each term of the query. `-block` sets the size of a block of the dictionary. [Design: an offline search engine](../dev/search-design.md) has the format and the measurements of the design.

A segment from another host or from a user is safe to read: `query` and `info` check each length, offset, and count before they use it, and a changed segment gives the error `ZTCL SEARCH SEGMENT`, never a crash.

## Limits

`index` charges one compute unit for each 4,096 bytes of the documents and of the segment. `query` charges for the bytes of the text and for each hit. The memory of the terms counts against the memory limit while the command runs. A segment holds at most 2^32-1 documents and 4 GB.
