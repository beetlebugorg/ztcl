# The command reference: ztcl::search. The format is in
# docs/dev/reference-format.md.

command ztcl::search {
    area ztcl
    since 1.0.0-beta.19
    setup {
        package require ztcl::search
        set docs {
            {{Fuel pumps} {The fuel pump moves fuel from the tank to the engine.}}
            {{Engines} {An engine burns fuel and air. The engine turns the shaft.}}
            {{Tanks} {A tank holds water or fuel.}}
            {{Wings} {The wing lifts the plane.}}
        }
        set seg [ztcl::search index $docs]
    }
    synopsis {ztcl::search SUBCOMMAND ?ARG ...?}
    summary {Builds a full-text index of a list of documents as one byte string, and finds the documents of the words of a query, ranked by BM25.}
    description {
        `index` reads a list of documents, each a title and a text, and gives a segment: a byte string that holds the terms of the texts, the documents of each term, and the titles. `query` gives the documents of a segment that have the words of a text, with the best first. `info` gives the counts of a segment.

        A term is a word of the text in lower case: a run of ASCII letters and digits and of the letters of UTF-8, with the punctuation of Unicode as a break. The rank of a document is the sum of the BM25 scores of the terms of the query that it has. The same documents give the same bytes on each build and each host, so a segment can go in a file, on a web server, or in a database, and come back.

        Load the module with `package require ztcl::search`. It needs no capability. A segment from anywhere is safe to read: each read is checked, and a changed segment gives an error. Each subcommand is also the command `ztcl::search::NAME`.
    }
    returns {The result of the subcommand.}
    cost {`index`: one compute unit for each 4,096 bytes of the documents and of the segment. `query`: the bytes of the text and each hit. The memory of the terms counts while a command runs.}
    page modules/search/
    names {ztcl::search::index ztcl::search::query ztcl::search::info}
    see {lsearch {string first}}
    example {lindex [ztcl::search query $seg fuel] 0 2} {Fuel pumps}
    example {lmap h [ztcl::search query $seg {fuel engine}] {lindex $h 0}} {1 0 2}
    error {ztcl::search bogus} {unknown or ambiguous subcommand "bogus": must be index, info, or query} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::search} {wrong # args: should be "ztcl::search subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand index {
        synopsis {ztcl::search index DOCUMENTS ?-block BYTES?}
        summary {Gives the segment of a list of documents: a byte string with the index of their words.}
        description {DOCUMENTS is a list. Each element is a list of two elements, the title and the text of a document. A document gets the number of its place in the list, from 0. The segment keeps the first 64 bytes of each title, and no text: `query` gives the number and the title of a document. A word of more than 255 bytes is not a term. The result is a byte array, which a script writes to a file with `-translation binary`.}
        returns {A byte array.}
        see {{ztcl::search query} {ztcl::search info}}
        argument DOCUMENTS {
            type list
            summary {The documents, each a list of a title and a text.}
        }
        example {dict get [ztcl::search info [ztcl::search index {{a {one two}} {b {two three}}}]] terms} 3
        example {expr {[ztcl::search index $docs] eq $seg}} 1
        example {dict get [ztcl::search info [ztcl::search index {}]] documents} 0
        error {ztcl::search index} {wrong # args: should be "ztcl::search index documents ?-block bytes?"} {TCL WRONGARGS}
        error {ztcl::search index {{a b c}}} {document 0 is not a list of a title and a text} {ZTCL SEARCH DOCUMENT}

        option -block {
            value BYTES
            type {integer from 256 to 16777216}
            default 16384
            summary {Gives the size of a block of the dictionary of terms.}
            description {The dictionary of the segment is in blocks of about BYTES bytes of terms, and the head of the segment has the first term of each block. A client that reads a segment over HTTP gets the head, then one block for each term of a query: a smaller block reads fewer bytes for each term and makes a larger head.}
            example {dict get [ztcl::search info [ztcl::search index $docs -block 256]] blocks} 1
            error {ztcl::search index {} -block 10} {-block must be from 256 to 16777216, not 10} {ZTCL SEARCH VALUE}
            error {ztcl::search index {} -size 1} {bad option "-size": must be -block} {TCL LOOKUP INDEX option}
        }
    }

    subcommand query {
        synopsis {ztcl::search query SEGMENT TEXT ?-limit COUNT?}
        summary {Gives the documents of a segment that have the words of a text, the best first.}
        description {The terms of TEXT are its words in lower case, as for `index`, and a term that comes twice counts once. A document that has one or more of the terms is a hit. Its score is the sum over its terms of the BM25 weight of the term in the document, with k1 = 1.2 and b = 0.75, and the weight of a term in a document is kept in 8 bits. The hits are in the order of the score, high first, then of the number of the document, low first. Each hit is a list of three elements: the number of the document, its score with 4 digits after the point, and its title.}
        returns {A list of hits, each a list of the number, the score, and the title of a document.}
        see {{ztcl::search index}}
        argument SEGMENT {
            type {byte array}
            summary {A segment of `ztcl::search index`.}
        }
        argument TEXT {
            type string
            summary {The words to find.}
        }
        example {lindex [ztcl::search query $seg FUEL] 0 2} {Fuel pumps}
        example {llength [ztcl::search query $seg {no such words}]} 0
        example {string is double [lindex [ztcl::search query $seg wing] 0 1]} 1
        error {ztcl::search query abc fuel} {not a segment of ztcl::search} {ZTCL SEARCH SEGMENT}
        error {ztcl::search query $seg} {wrong # args: should be "ztcl::search query segment text ?-limit count?"} {TCL WRONGARGS}

        option -limit {
            value COUNT
            type {integer from 0 to 1073741824}
            default 10
            summary {Gives the most hits to return.}
            description {The query gives at most COUNT hits, the best ones. A COUNT of 0 gives an empty list.}
            example {llength [ztcl::search query $seg {fuel engine} -limit 1]} 1
            example {llength [ztcl::search query $seg fuel -limit 0]} 0
            error {ztcl::search query $seg fuel -limit -1} {-limit must be from 0 to 1073741824, not -1} {ZTCL SEARCH VALUE}
            error {ztcl::search query $seg fuel -max 1} {bad option "-max": must be -limit} {TCL LOOKUP INDEX option}
        }
    }

    subcommand info {
        synopsis {ztcl::search info SEGMENT}
        summary {Gives the counts of a segment as a dict.}
        description {The dict has the keys `documents` (the count of documents), `terms` (the count of distinct terms), `blocks` (the count of blocks of the dictionary), and `bytes` (the length of the segment).}
        returns {A dict.}
        see {{ztcl::search index}}
        argument SEGMENT {
            type {byte array}
            summary {A segment of `ztcl::search index`.}
        }
        example {ztcl::search info $seg} {documents 4 terms 21 blocks 1 bytes 568}
        error {ztcl::search info} {wrong # args: should be "ztcl::search info segment"} {TCL WRONGARGS}
        error {ztcl::search info {}} {not a segment of ztcl::search} {ZTCL SEARCH SEGMENT}
    }
}
