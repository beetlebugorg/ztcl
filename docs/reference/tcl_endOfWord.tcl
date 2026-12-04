# The command reference: tcl_endOfWord and the other commands of word
# edges. The format is in docs/dev/reference-format.md.

command tcl_endOfWord {
    area strings
    since 1.0.0-beta.1
    synopsis {tcl_endOfWord STR START}
    synopsis {tcl_startOfNextWord STR START}
    synopsis {tcl_startOfPreviousWord STR START}
    synopsis {tcl_wordBreakAfter STR START}
    synopsis {tcl_wordBreakBefore STR START}
    summary {Finds the edges of the words of a string, from an index.}
    description {
        Five commands that find an edge of a word in STR, for the movement of a cursor by words. A word is a run of word characters: letters, digits, and the underscore `_`. A letter is each Unicode letter, such as `é`. Each other character is a separator.

        Each command searches from the index START and gives an index of STR, or -1 when there is no such edge:

        - `tcl_endOfWord` gives the index after the last character of the first word that ends after START.
        - `tcl_startOfNextWord` gives the index of the first character of the first word that starts after START.
        - `tcl_startOfPreviousWord` gives the index of the first character of the last word that starts before START.
        - `tcl_wordBreakAfter` gives the index of the first edge after START, between a word character and a separator in either order. The index is the character after the edge.
        - `tcl_wordBreakBefore` gives the index of the last edge at or before START, as the character after that edge.

        As in Tcl, a word must be followed by a separator: `tcl_endOfWord` gives -1 for a word that runs to the end of STR, and `tcl_startOfPreviousWord` looks only below START and below the last character of STR.

        The global variables `tcl_wordchars` and `tcl_nonwordchars` change the two classes, as in tclsh: each is a regexp of one character, such as `\S` and `\s`. With one set, the other keeps its default, `\w` or `\W`. A character can then be in both classes or in neither, and the commands search as greedy regexps over the classes do in tclsh.

        START is an index: an integer, `end`, or `end-N`. A START below 0 counts as the start of STR.
    }
    returns {An index of STR, or -1.}
    see {split {string wordend} {string wordstart} regexp}
    names {tcl_startOfNextWord tcl_startOfPreviousWord tcl_wordBreakAfter tcl_wordBreakBefore}
    difference {The default word character is `\w` on each platform, as `tcl_platform(platform)` is `unix`. tclsh on Windows uses `\S` and `\s`: set `tcl_wordchars` and `tcl_nonwordchars` for that form.}
    argument STR {
        type string
        summary {The text.}
    }
    argument START {
        type index
        summary {The index to search from.}
    }
    example {tcl_endOfWord "buy milk" 0} 3
    example {tcl_endOfWord "buy milk." 3} 8 -note {The first word that ends after index 3 is milk.}
    example {tcl_endOfWord "buy milk" 3} -1 -note {milk runs to the end of the string, with no separator after it.}
    example {tcl_endOfWord "buy milk" 8} -1
    example {tcl_endOfWord "a_b1 c" 0} 4
    example {tcl_endOfWord "é ü" 0} 1
    example {tcl_startOfNextWord "buy milk" 0} 4
    example {tcl_startOfNextWord "buy  milk now" 1} 5
    example {tcl_startOfNextWord "buy milk" 4} -1
    example {tcl_startOfPreviousWord "buy milk" 8} 4
    example {tcl_startOfPreviousWord "buy milk" 4} 0
    example {tcl_startOfPreviousWord "buy milk" 0} -1
    example {tcl_wordBreakAfter "buy milk" 0} 3
    example {tcl_wordBreakAfter "buy milk" 3} 4
    example {tcl_wordBreakAfter "buy milk" 7} -1
    example {tcl_wordBreakBefore "buy milk" 5} 4
    example {tcl_wordBreakBefore "buy milk" 3} 3
    example {tcl_wordBreakBefore "buy milk" 2} -1
    example {tcl_endOfWord "buy milk" -5} 3
    example {set tcl_wordchars {\S}; set tcl_nonwordchars {\s}; tcl_endOfWord "a-b c" 0} 3 -note {The form of tclsh on Windows.}
    error {tcl_endOfWord "buy milk" x} {bad index "x": must be integer?[+-]integer? or end?[+-]integer?} {TCL VALUE INDEX}
    error {tcl_endOfWord a} {wrong # args: should be "tcl_endOfWord str start"} {TCL WRONGARGS}
    error {tcl_startOfNextWord a} {wrong # args: should be "tcl_startOfNextWord str start"} {TCL WRONGARGS}
}
