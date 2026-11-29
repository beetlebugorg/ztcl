# The command reference: case. The format is in
# docs/dev/reference-format.md.

command case {
    area control
    since 1.0.0-beta.1
    synopsis {case STRING ?in? PATTERNLIST BODY ?PATTERNLIST BODY ...?}
    synopsis {case STRING ?in? {PATTERNLIST BODY ?PATTERNLIST BODY ...?}}
    summary {Runs the body of the first glob pattern that matches a string: the old form of switch -glob.}
    description {
        The old form of `switch -glob`. Use `switch` in new code.

        Compares STRING with the patterns in order, and runs the BODY of the first PATTERNLIST with a pattern that matches. Each PATTERNLIST is a list of glob patterns, with the rules of `string match`, so one BODY can have several patterns. A PATTERNLIST of `default` matches each string. With no match, the result is an empty string.

        The word `in` after STRING can be left out. The pairs of PATTERNLIST and BODY are separate words, or one list in braces.
    }
    returns {The result of the BODY that ran, or an empty string when no pattern matches.}
    see {switch {string match}}
    argument STRING {
        type string
        summary {The value to match.}
    }
    argument PATTERNLIST {
        type {list of glob patterns}
        repeats
        summary {The patterns of one BODY, or `default`.}
    }
    argument BODY {
        type script
        repeats
        summary {The script that runs when a pattern of its list matches.}
    }
    example {case abc in {a* {set r yes}}} yes
    example {case abc {a* {set r yes}}} yes -note {The word in can be left out.}
    example {case b in {{a b} {set r ab}}} ab -note {A PATTERNLIST with two patterns.}
    example {case q in {a {set r a} default {set r d}}} d
    example {case q in {a {set r a}}} {}
    example {case abc in a* {set r yes}} yes -note {The pairs as separate words.}
    error {case a} {wrong # args: should be "case string ?in? ?pattern body ...? ?default body?"} {TCL WRONGARGS}
    error {case a {b}} {extra case pattern with no body} NONE
}
