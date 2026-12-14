# The command reference: ztcl::train::bpe. The format is in
# docs/dev/reference-format.md.

command ztcl::train::bpe {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::bpe SUBCOMMAND ?ARG ...?}
    summary {Learns and applies a byte-level BPE tokenizer.}
    description {
        A tokenizer is a dict with the key `merges`: the list of the pairs of ids that `learn` merged, in order. Ids 0 to 255 are the bytes of the UTF-8 form of the text, and merge i makes the id 256 + i. Text splits into words first: a run of letters or digits, or a run of other marks, each with the space before it, or a run of spaces. A merge never crosses two words.

        Load the module with `package require ztcl::train`. It needs no capability.
    }
    returns {The result of the subcommand.}
    page modules/train/
    example {ztcl::train::bpe learn "ab ab ab" -vocab 258} {merges {{97 98} {32 256}}}
    error {ztcl::train::bpe bogus} {unknown or ambiguous subcommand "bogus": must be decode, encode, learn, or size} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand learn {
        synopsis {ztcl::train::bpe learn TEXT ?-vocab N?}
        summary {Learns the merges of a tokenizer from a text.}
        description {Counts each word of TEXT, then merges the most frequent pair of ids in the words again and again, up to N ids in all (512 by default). A tie goes to the pair with the lower ids, so the result depends only on TEXT and N. It stops early when no pair occurs twice.}
        returns {A tokenizer: a dict with the key `merges`.}
        example {ztcl::train::bpe learn "ab ab ab" -vocab 258} {merges {{97 98} {32 256}}}
        error {ztcl::train::bpe learn "ab" -vocab 10} {train bpe learn: -vocab needs an integer of 256 or more} {ZTCL TRAIN}

        option -vocab {
            value N
            type {integer}
            default {512}
            summary {Sets the count of ids in all, with the 256 ids of bytes.}
            description {The learning stops at N ids, or earlier when no pair occurs twice. N is 256 or more.}
            example {ztcl::train::bpe learn "ab ab ab" -vocab 257} {merges {{97 98}}}
            error {ztcl::train::bpe learn abc -vocab x} {train bpe learn: the option -vocab needs a number, not "x"} {ZTCL TRAIN}
        }
    }

    subcommand encode {
        synopsis {ztcl::train::bpe encode TOKENIZER TEXT}
        summary {Gives the ids of a text.}
        description {Splits TEXT into words and applies the merges to each word, the merge with the lowest id first, as GPT-2 does.}
        returns {A list of integer ids.}
        example {ztcl::train::bpe encode [ztcl::train::bpe learn "ab ab ab" -vocab 258] "ab abc"} {256 257 99}
        example {ztcl::train::bpe encode {merges {}} "hé"} {104 195 169}
        error {ztcl::train::bpe encode {merges {}}} {wrong # args: should be "ztcl::train::bpe encode tok text"} {TCL WRONGARGS}
    }

    subcommand decode {
        synopsis {ztcl::train::bpe decode TOKENIZER IDS}
        summary {Gives the text of a list of ids.}
        description {Joins the bytes of each id and reads them as UTF-8. A byte that starts no valid sequence gives U+FFFD.}
        returns {A string.}
        example {ztcl::train::bpe decode [ztcl::train::bpe learn "ab ab ab" -vocab 258] {256 257 99}} {ab abc}
        error {ztcl::train::bpe decode {merges {}} {300}} {train bpe decode: the id "300" is not in the vocabulary} {ZTCL TRAIN}
    }

    subcommand size {
        synopsis {ztcl::train::bpe size TOKENIZER}
        summary {Gives the count of ids of a tokenizer.}
        description {Gives 256 plus the count of merges: the `-vocab` of a model for the tokenizer.}
        returns {An integer.}
        example {ztcl::train::bpe size [ztcl::train::bpe learn "ab ab ab" -vocab 258]} {258}
        error {ztcl::train::bpe size {}} {key "merges" not known in dictionary} {TCL LOOKUP DICT merges}
    }
}
