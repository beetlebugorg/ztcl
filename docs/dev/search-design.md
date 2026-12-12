# Design: an offline search engine for ztcl

This page is the design and the first measurements of a search engine for ztcl. The first user is the search of Flight Manual. The module [`ztcl::search`](../modules/search.md) (#2366) has the segment format, the reader, and the query of this page in `src/search/`. The fast builder, the benchmarks, and the synthetic corpus stay on the branch `park/2366-search-proto`, so `zig build search-bench` and the files that this page names are there.

## Goal and scale

- A full reindex reads all the data and writes all the index files again. The goal is 1 to 2 GB/s for each core, end to end.
- The target scale is 100,000,000 articles of about 5 KB, 400,000,000 image captions of about 100 bytes, and 1,000,000,000 metadata values (authors, tags, topics, dates).
- The source of truth is an SQLite database (the module `sqlite3`, `-Dmod-sqlite=true`). The index is build output, as a site build is.
- A static HTTP host serves the index files. A client gets a small head of each file, then gets only the blocks that a query needs, with HTTP Range requests. The goal is 3 round trips or fewer for each query, after the head.
- The format is our own code in Zig. It links no library of DuckDB, Arrow, or Parquet (rule 7).

## Results

All numbers come from `zig build search-bench` (ReleaseFast) on an Intel i7-6700K (4 cores, 8 threads, AVX2, 4.0 GHz, 8 MB L3). Each time is the CPU time of one thread, after the page cache has the input. The corpus is synthetic and seeded (`src/search/corpus.zig`); the section [The corpus](#the-corpus) gives its limits.

| Measure | Articles, 1 GB | Captions, 1 GB |
|---|---|---|
| Documents | 205,038 | 15,505,670 |
| Tokens | 182,019,012 | 193,813,503 |
| Distinct terms | 4,547,469 | 1,485,671 |
| Postings (term, document) | 139,040,044 | 188,752,607 |
| Tokenizer alone, 1 core | 1.17 GB/s | 0.97 GB/s |
| Tokenizer alone, 8 threads, total | 4.63 GB/s | not measured |
| Full segment build, 1 core | 0.178 GB/s (6.0 s) | 0.165 GB/s (6.5 s) |
| Peak memory of the build (VmHWM) | 3,945 MB | 5,455 MB |
| Segment file | 474 MB | 1,589 MB |
| Postings / dictionary / titles | 396 MB / 65 MB / 13 MB | 576 MB / 21 MB / 992 MB |
| Head (16 KB dictionary blocks) | 51,634 bytes | 16,213 bytes |

The tokenizer reaches the goal of 1 GB/s for each core. The full build does not: it is at 0.17 GB/s for each core. The section [The reindex pipeline](#the-reindex-pipeline) gives the time of each phase and the next steps.

Queries on a static host, 1,000 random queries of 1 to 3 terms, with no cache, 16 KB dictionary blocks (section [Queries over HTTP](#queries-over-http)):

| Measure | Articles | Captions |
|---|---|---|
| Head: bytes, requests | 51,634, 1 | 16,213, 1 |
| Block-max path: mean bytes for each query | 75,421 | 142,528 |
| Block-max path: bytes at p50, p90, p99 | 50,028, 191,389, 330,932 | 61,357, 432,613, 692,952 |
| Block-max path: recall at 10 against a full scan | 1.0000 | 1.0000 |
| Round trips after the head: 3 / 4 | 226 / 773 | 147 / 853 |
| Tiers alone (3 round trips): recall at 10 | 0.741 | 0.803 |

The ingest from SQLite (section [Ingest from SQLite](#ingest-from-sqlite)):

| Path, 1 GB of article text | Rate |
|---|---|
| Page reader, 4 KB pages, read and copy each value | 3.1 GB/s of values |
| Page reader, 64 KB pages, read and copy each value | 3.2 GB/s of values |
| Page reader, captions, 4 KB pages, no copy | 18.7 million rows/s |
| C API of SQLite, `SELECT body FROM data`, articles, 4 KB pages | 4.1 GB/s of values, 0.78 million rows/s |
| C API of SQLite, captions, 4 KB pages | 7.7 million rows/s |
| `db eval` of ztcl with a script for each row, articles | 0.97 GB/s of values (wall clock) |
| `db eval` of ztcl, captions | 2.4 million rows/s (wall clock) |

## Where the data lives

- The SQLite database is the editable truth. Each table that the search covers has an `INTEGER PRIMARY KEY` (the rowid), and a column `updated_at`.
- The index is a set of segment files. A build makes them from the database. The build is deterministic: the same rows give the same bytes.
- A full reindex reads each row of each table, in rowid order, and writes new segments. It replaces the old set in one step: a new manifest file names the new segments.
- An incremental reindex reads the rows with `updated_at` above the watermark of the last build, and the rows of a table of deletes. A trigger on `DELETE` and on `UPDATE` writes the rowid to that table. The build writes the changed rows to a new small segment, and a delete file (a bitmap of document numbers) for each old segment. A query skips each document in a delete file.
- A merge (as in an LSM tree) joins small segments into one large segment when their count is above a limit, and drops the deleted documents.
- A static host gets the files of the last build. A file name has the hash of its content, so a cache never holds a stale block. The manifest is the only file that changes in place.

## The segment file

A segment is one immutable file of about 1 GB of source text. One core builds one segment. The file has five regions, in this order:

| Region | Content |
|---|---|
| Postings | For each term with 3 or more postings: a tier (if more than 256 postings), then the full list. |
| Dictionary | Blocks of about 16 KB (a build option) of front coded terms, in byte order. |
| Titles | 64 bytes for each document, at offset `title_off + doc * 64`. |
| Head | The counts, the offsets of the regions, and the first term of each dictionary block. |
| Footer | 32 bytes at the end of the file. |

All integers are little endian, except the varints, which are LEB128.

### Footer

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | Offset of the head |
| 8 | 8 | Length of the head |
| 16 | 4 | Version (1) |
| 20 | 4 | Zero |
| 24 | 8 | `ZTSRCH01` |

### Head

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | `ZSHD` |
| 4 | 4 | Version |
| 8 | 4 | Documents |
| 12 | 4 | Terms |
| 16 | 4 | Mean document length in tokens (f32) |
| 20 | 4 | Dictionary blocks (B) |
| 24 | 8 | Zero |
| 32 | 8 | Offset of the dictionary |
| 40 | 8 | Offset of the titles |
| 48 | 4 | Title width (64) |
| 52 | 4 | Length of the dictionary |
| 56 | 4 B | Offset of each dictionary block in the dictionary |
| 56 + 4 B | | For each block: the length of its first term (1 byte), then the bytes |

### Dictionary entry

Each block starts with a term with no shared prefix. An entry is:

1. The length of the prefix that the term shares with the term before it (1 byte), the length of the rest (1 byte), and the rest.
2. The document frequency (varint).
3. For 1 or 2 postings: the document (varint) and the impact (1 byte) of each. The term needs no read of the postings region.
4. For 3 or more postings: the largest impact (1 byte), the tier threshold (1 byte, 0 with no tier), the offset of the tier or of the list (varint), the length of the tier (varint, 0 with no tier), and the length of the full list (varint). The full list starts at the end of the tier.

On the article segment, 3,953 blocks hold 4,547,469 terms. Most terms are rare, so most entries have their postings inline.

### Postings list

A list of n postings has `ceil(n / 128)` blocks. A skip table of 12 bytes for each block comes first:

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | The last document of the block |
| 4 | 4 | The end of the block, from the end of the skip table |
| 8 | 1 | The largest impact of the block |
| 9 | 1 | Bits of each gap |
| 10 | 1 | Bits of each impact |
| 11 | 1 | Postings in the block, minus 1 |

Each block has the gaps (document minus the document before it, minus 1), bit packed, then the impacts, bit packed. The prototype packs with a scalar 64-bit accumulator. A SIMD layout (4 lanes of 32 values, as in the paper of Lemire and Boytsov) is the next step; the format keeps 128 values in a block for it.

A tier has the 256 postings of the term with the largest impacts, in document order, in the same format. The tier threshold is the impact of the smallest posting in the tier. Each posting outside the tier has an impact at or below it.

### Impacts

The impact of a posting is the term frequency part of BM25 (k1 = 1.2, b = 0.75), with the length of the document, divided by k1 + 1, as 8 bits:

```
impact = ceil(255 * tf / (tf + k1 * (1 - b + b * dl / avgdl)))
score(doc) = sum over terms of idf(term) * impact / 255 * (k1 + 1)
```

The idf comes from the document frequency in the dictionary and the count of documents in the head. A query thus needs no column of document lengths, and it saves one round trip. The cost is up to 8 bits of impact for each posting, in place of about 1 bit for the term frequency. The article segment has 22.8 bits for each posting, with the skip tables and the tiers. The bench does not split that number into gaps and impacts. A coarser impact (4 or 5 bits) is an open question.

## The reindex pipeline

The build of one segment has these phases. The times are for the 1 GB article corpus, on one core.

| Phase | Time | What it does |
|---|---|---|
| Tokenize and route | 1,376 ms | The tokenizer, then each token goes to 1 of 256 partitions by the top 8 bits of its hash, as 12 bytes. |
| Count | 1,441 ms | For each partition, a hash table of 32,768 slots of 16 bytes (512 KB, in L2) gives the term id and counts the tf of each (term, document) pair. |
| Sort terms | 970 ms | The terms in byte order: a sort of (first 8 bytes, id) with a compare of the full bytes only for equal prefixes. |
| Group and impacts | 884 ms | A counting sort of the pairs by term, one partition at a time, and the impact of each posting. |
| Encode | 759 ms | The tiers and the lists, in the order of the partitions. |
| Dictionary | 553 ms | The blocks of the dictionary, in the order of the terms. |
| Titles | 63 ms | The column of titles. |
| Total | 6,046 ms | 0.178 GB/s |

### The tokenizer

The tokenizer (`src/search/tokenize.zig`) reads 16 KB chunks. Each chunk ends at a byte that is not part of a word.

1. Vector pass. For each 64 bytes, compares of `@Vector(64, u8)` give a bit mask of the letters, the digits, the bytes of 0x80 and above, and the document separators. The same pass writes the bytes in lower case to a scratch buffer.
2. UTF-8 pass. Only a chunk with a byte of 0x80 or above gets it. It decodes each sequence, folds the capitals of Latin-1, and clears the word bits of punctuation (U+2000 to U+206F, U+3000 to U+303F, and parts of Latin-1).
3. The bit masks give the starts (`w & ~(w << 1 | carry)`) and the ends of the tokens. A loop with no branch for each bit writes their positions to two arrays, as in simdjson.
4. For each token, the hash is one load of 8 bytes, a mask, and one 128-bit multiply (the mum step of wyhash). A token of more than 8 bytes needs one more multiply for each 8 bytes.

The masks come from range compares. The prototype has no `vpshufb` lookup: range compares need no table, and they give the same masks for the classes that the tokenizer needs. A test compares the tokenizer with a scalar tokenizer on 200 random texts with ASCII, Latin-1, CJK, punctuation, and bytes that are not valid UTF-8.

The tokenizer gives 1.17 GB/s on articles (5.0 ns for each token, 4.7 bytes for each token). The loop over the tokens is most of the time. The vector pass is a small part (perf). With 8 threads on 4 cores, the total is 4.63 GB/s.

### What the measurements show

- A token costs 5.0 ns in the tokenizer. The goal of 1 GB/s end to end is 5.5 ns for each token, for all the phases. At 182 tokens per KB, the rest of the build has almost no time left.
- The first builder had one hash table for the full segment (4.5 million terms, 384 MB). It took 4,143 ms for the tokenizer and the table (0.26 GB/s): most loads of the table missed the caches. The partitions by hash cut that to 2,817 ms.
- The count phase has about 5 misses of the L1 cache and 1 branch miss for each token (perf stat). A prefetch of the slot 16 tokens ahead made it slower.
- Captions have the same number of tokens for each GB, and 1.36 postings for each 1 of articles. Their build is at 0.165 GB/s.

### Next steps for the pipeline

Each item has its own measurement to do.

1. Count the most frequent terms in the tokenizer. A small table of the most frequent terms, in L1 or L2, can take a large part of the tokens with no routing. The part for real text is not measured.
2. Drop the sort of all terms by bytes. The dictionary can be in hash order, with a second, small dictionary in byte order for prefix search.
3. Build the posting lists in one pass with lists of blocks for each term in the count phase, in place of the pairs and the counting sort.
4. Pack with SIMD.
5. Build segments in parallel. The tokenizer scales to 4.63 GB/s on 8 threads. The full build on several cores is not measured.

On this CPU, with this density of tokens, the goal of 1 to 2 GB/s for each core end to end is not in reach of these changes. A goal of 0.5 GB/s for each core, and 2 GB/s for a machine of 4 cores, is a fit with the measurements. That is a decision for the owner.

## Queries over HTTP

A client of a static host runs the query. The bench (`src/search/query.zig`) counts each request, each round trip, and each byte. A request for a range of the file is one HTTP Range request. The requests of one round trip go in parallel (HTTP/2) or in one request with several ranges.

### Round trips

1. Once for each session: a request for the last 64 KB of the file gives the footer and, for a head of up to 64 KB, the full head. A larger head needs a second request.
2. Round trip 1: the dictionary block of each term of the query. The client finds the block with a binary search of the first terms of the head.
3. Round trip 2: for each term with a tier, the tier and the skip table of its full list, in one range (they are adjacent). For each other term, its full list. A term with 1 or 2 postings needs no request.
4. Round trip 3: the blocks that the skip tables do not rule out (see below). A run of adjacent blocks is one range.
5. Round trip 4: the titles of the top 10, 64 bytes each.

The block-max step: the 10th best score of the tiers is a lower bound of the 10th best score. The block ends of all terms split the document numbers into intervals. The upper bound of an interval is the sum of the largest impact of the block of each term that covers it. The client gets the blocks of each interval with an upper bound at or above the threshold. The documents of those intervals then have exact scores, and no other document can have a higher score. The bench compares the result with a full scan of the full lists: the recall at 10 is 1.0000 on both corpora.

A query with one term, or with terms whose tiers prove the top 10, needs no round trip 3. That gives 3 round trips after the head (226 of 1,000 queries on articles). The other queries need 4.

### Options to reach 3 round trips for each query

- Accept the result of the tiers when the check of the tiers fails. The recall at 10 is then 0.741 on articles. The synthetic corpus has no correlation between words, so the recall on real text is not known.
- Get the titles of the top 10 of the tiers in round trip 3, together with the blocks. A title that the blocks change costs a 5th round trip for that query.
- Put the skip table of each term with more than 256 postings in the dictionary block. This makes the dictionary larger.

### The size of the head

The head grows with the count of dictionary blocks. On the article segment:

| Dictionary block | Head | Requests for the head | Mean bytes for each query |
|---|---|---|---|
| 4 KB | 206,120 bytes | 2 | 50,759 |
| 16 KB | 51,634 bytes | 1 | 75,421 |

At the full target scale (about 500 article segments), one head for each segment is too much for a client. A static site needs a different layout: one global dictionary for all segments, split by term range into files, with a head of the first term of each file. That adds one level, and one round trip, unless the head of that level is in the first request. Flight Manual sites (thousands of pages) fit in one segment, with a head of a few KB.

### Cache

A client keeps each block that it gets. On 1,000 queries in one session, with a cache, the mean bytes for each query of the tier path go from 71,931 to 62,821 on articles. Dictionary blocks of frequent query terms come from the cache. File names with the hash of the content let the browser cache the blocks too.

## Facets and metadata

This part is a design only. The prototype does not build it.

- Each facet (author, tag, topic) is a column of dictionary codes: a sorted dictionary of the values in the head of the column, and one integer code for each document, bit packed in pages of 65,536 documents. A page has its offset in a page index, so a client gets one page by range.
- For each value with many documents, a roaring bitmap of its documents (containers of 65,536 documents: arrays, bitmaps, or runs). A filter on a facet is a bitmap AND with the result of the query.
- A date is a column of sorted 64-bit integers, in pages of 128 values with the minimum and the maximum of each page in the page index. A range filter reads only the pages that overlap the range.
- The 1,000,000,000 metadata values of the target are about 10 values for each article. They are columns of the same segments, with the same document numbers.

## Parquet or a custom format

Parquet has row groups, column chunks, and pages. The footer is the FileMetaData (Thrift compact protocol), then its length (4 bytes) and `PAR1`. The page index (ColumnIndex: minimum and maximum of each page; OffsetIndex: the offset and the size of each page) is before the footer. These are the properties that make Parquet a fit for range reads.

A Parquet layout of the index:

- Postings: a table (term, document, impact), sorted by term and document. The term column is a dictionary page and codes. The document column uses DELTA_BINARY_PACKED: blocks of 128 values in miniblocks of 32, close to the blocks above. The ColumnIndex of the term column is the sparse dictionary. The ColumnIndex of the impact column has the largest impact of each page: the block-max data.
- Facets and dates: plain columns. The ColumnIndex gives the minimum and the maximum of each page.

| Property | Parquet layout | Custom layout |
|---|---|---|
| Readers outside ztcl | DuckDB, Arrow, Spark, and Polars read it. | Only ztcl. |
| Code to write | A Thrift compact encoder and decoder, the page headers, the encodings, the page index. | The format above. |
| Round trips | Footer, then the page index (a second range unless both are in the last 64 KB), then pages. | Footer and head in one request, then the blocks. |
| Postings of one term | Pages do not stop at the end of a term. A read can get the postings of the next terms. | A list has its own offset and length. |
| Tiers, inline postings, skip tables | No place for them in the format. A tier is a second table. | Part of the format. |
| Size of the metadata | A FileMetaData with many row groups and pages is large, and a client must decode all of it. | The head holds only the first term of each block. |

Recommendation: use the custom format for the postings, the dictionary, and the head. Write the facet and date columns as pages with a page index, in the same file. Add an export to Parquet (our own writer in Zig) for the tables of documents and facets, so other tools can read the data. The postings stay in the custom format, because the tiers, the inline postings, and the skip tables have no place in Parquet.

## Ingest from SQLite

A full reindex is `SELECT * FROM data` with each row through the indexer. Three paths read the table:

1. `db eval` of the module `sqlite3` of ztcl, with a Tcl script for each row (`bench/search/sqlite-scan.tcl`).
2. The C API of SQLite: `sqlite3_step` and `sqlite3_column_blob` (`src/search/sqlite_api_bench.zig`, built with the SQLite library of the host for the measurement only).
3. A direct reader of the pages of the file (`src/search/sqlite_pages.zig`). It walks the table B-tree from the root page in `sqlite_schema`, decodes each cell and each record, and follows the chains of overflow pages.

The test database has the 1 GB article corpus in a table `data(id INTEGER PRIMARY KEY, title TEXT, body TEXT, updated_at INTEGER)`. The page reader gives the same 182,019,012 tokens as the corpus file.

| Path | Database | Time | Rate |
|---|---|---|---|
| Page reader, values only (a copy only for overflow) | articles, 4 KB pages | 167 ms | 1.23 million rows/s |
| Page reader, values only | articles, 64 KB pages | 25 ms | 8.3 million rows/s |
| Page reader, values only | captions, 4 KB pages | 829 ms | 18.7 million rows/s |
| Page reader, read and copy the body to a text for the tokenizer | articles, 4 KB pages | 351 ms | 3.1 GB/s |
| Page reader, read and copy | articles, 64 KB pages | 334 ms | 3.2 GB/s |
| Page reader, read and copy | captions, 4 KB pages | 1,155 ms | 13.4 million rows/s |
| C API, values only | articles, 4 KB pages | 262 ms | 0.78 million rows/s |
| C API, values only | articles, 64 KB pages | 233 ms | 0.88 million rows/s |
| C API, values only | captions, 4 KB pages | 2,002 ms | 7.7 million rows/s |
| `db eval` (wall clock) | articles, 4 KB pages | 1,100 ms | 0.19 million rows/s |
| `db eval` (wall clock) | captions, 4 KB pages | 6,390 ms | 2.4 million rows/s |

"Values only" reads each value and its last byte. For a value in a leaf page, that is a pointer and no copy. The C API runs with `PRAGMA mmap_size` set, so its leaf values are pointers too. The page reader is 1.6 times as fast as the C API on articles and 2.4 times as fast on captions. Most of the gain is the cost of each row: the virtual machine of SQLite runs some code for each row and each column. `db eval` adds a Tcl value and a run of the script for each row.

The time of a record decode is small next to the tokenizer. The records of these tables have 4 columns, so a SIMD decode of the varints of a record header gives little. The bytes of each page that matter are the values: the copy of an article of 5 KB out of a leaf page and its overflow pages is most of the cost. The page reader needs a file with no writer during the scan (a copy, or a snapshot of a WAL database). It reads no lock and no WAL file.

The ingest is not the slow part of the build. Even the C API reads articles at 4.1 GB/s, and the tokenizer reads at 1.17 GB/s. For many small rows (captions), the page reader saves about 1.2 s for each 1 GB. The page reader gives a gain only for tables of small rows. The C API path is the simpler default, and `db eval` is too slow for a full reindex of small rows (6.4 s for each 1 GB of captions).

## The corpus

`corpus.zig` makes text with a seed. The vocabulary has n words (4,000,000 for articles, 1,000,000 for captions). A word of rank r has `1 + log2(r + 1) / 3` letters, plus 0 or 1. The rank of each word of the text follows the Zipf law with s = 1. The mean token has 4.7 bytes. About 1% of words have a Latin-1 letter, and some sentences have curly quotes or an em dash.

Limits of the synthetic corpus:

- The words of a document have no correlation, so the results of OR queries differ from real text. The rate of queries that the tiers prove on this corpus is no forecast for real text.
- The vocabulary of real text has a longer tail (names, numbers, misspellings). The count of terms for each segment can be higher.
- No document is longer than about 7 KB.

## Open questions for the owner

1. The goal of the build. The measured full build is 0.17 GB/s for each core. Is 0.5 GB/s for each core, with all cores, an acceptable goal?
2. The number of round trips. 3 round trips for each query (after the head) needs results from the tiers alone for some queries, or a larger dictionary. Is 4 round trips acceptable for queries with several frequent terms?
3. The order of the dictionary. Byte order gives prefix search (search as you type) and costs about 1 s of each 6 s of the build. Hash order is faster and needs a second dictionary for prefixes.
4. The layout for a static site at the full scale: one global dictionary by term range, in place of one head for each segment.
5. The width of an impact: 8 bits now. 4 or 5 bits make the postings smaller and the ranking coarser.
6. Positions: the prototype has no positions, so it has no phrase queries. Positions about double the size of the postings.
7. Tokens: no stemming, no stop words, and only Latin-1 case folding. CJK text needs a segmenter (`ztcl::text` has word segmentation).
8. The incremental path: a watermark on `updated_at` and a table of deletes from a trigger. This needs a column and a trigger in each table of the CMS.

## Reproduce

Run each command under `systemd-run --user --scope -q -p MemoryMax=8G -p MemorySwapMax=0 --`.

```sh
zig build search-bench -- gen scratch/art1g.txt 1024 article 1
zig build search-bench -- gen scratch/cap1g.txt 1024 caption 2
zig build search-bench -- tok scratch/art1g.txt
zig build search-bench -- tok scratch/art1g.txt 8
zig build search-bench -- index scratch/art1g.txt scratch/art1g.seg 4000000 1 1000 16384
zig build search-bench -- index scratch/cap1g.txt scratch/cap1g.seg 1000000 2 1000 16384
zig build search-bench -- sqlpages scratch/art4k.db data 2
zig test src/search/tokenize.zig
zig test src/search/pack.zig
```

The database of the ingest bench comes from the corpus file with the `sqlite3` shell: `.mode ascii`, `.separator "\x1F" "\x1E"`, `.import` into a table with one column, then `INSERT INTO data SELECT rowid, substr(body, 1, 60), body, 1765000000 + rowid FROM raw`.
