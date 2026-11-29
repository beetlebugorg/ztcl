# The command reference: switch. The format is in
# docs/dev/reference-format.md.

command switch {
    area control
    since 1.0.0-beta.1
    synopsis {switch ?OPTION ...? STRING PATTERN BODY ?PATTERN BODY ...?}
    synopsis {switch ?OPTION ...? STRING {PATTERN BODY ?PATTERN BODY ...?}}
    summary {Runs the body of the first pattern that matches a string.}
    description {
        Compares STRING with each PATTERN in order, and runs the BODY of the first one that matches. The patterns after it are not compared. With no match, the result is an empty string.

        The pairs of PATTERN and BODY are separate words, or one list in braces. In the list form, the Tcl parser does no substitution in the patterns, so the list form is the common one for patterns with `$` or `[`.

        A BODY of `-` uses the BODY of the next pattern, so that several patterns share one BODY. The last BODY cannot be `-`. A last PATTERN of `default` matches each string. In another place, `default` is a plain pattern.

        The way of matching is one of `-exact` (the default), `-glob`, `-regexp`, and, in Tcl 9.1, `-integer`. Only one of them can be given. `-nocase` goes with each of them. `-matchvar` and `-indexvar` go only with `-regexp`. The options come before STRING, and `--` ends them, for a STRING that starts with `-`. When the only words after the options are STRING and the list of pairs, a STRING that starts with `-` is STRING with no `--`.
    }
    returns {The result of the BODY that ran, or an empty string when no pattern matches.}
    see {if case regexp {string match}}
    release {Tcl 9.1 has the option `-integer`.}
    release {In Tcl 9.1 the message of a bad regular expression starts with `cannot compile`, and in Tcl 8.6 with `couldn't compile`.}
    argument STRING {
        type string
        summary {The value to match.}
    }
    argument PATTERN {
        type pattern
        repeats
        summary {A pattern, read by the way of matching, or `default` as the last pattern.}
    }
    argument BODY {
        type script
        repeats
        summary {The script of its pattern, or `-` for the BODY of the next pattern.}
    }
    example {switch -glob -- milk {m* {set r m} default {set r other}}} m
    example {switch abc {a* {set r glob} abc {set r exact}}} exact -note {With no option, the match is exact: a* is the text a*.}
    example {switch x {a {set r 1} default {set r d}}} d
    example {switch x {a {set r 1}}} {} -note {No pattern matches and there is no default.}
    example {switch b {a - b - c {set r abc} d {set r d}}} abc
    example {switch x a {set r 1} x {set r 2}} 2 -note {The pairs as separate words.}
    example {switch x {default {set r d} x {set r x}}} x -note {default is a plain pattern when it is not the last.}
    error {switch a} {wrong # args: should be "switch ?-option ...? string ?pattern body ...? ?default body?"} {TCL WRONGARGS}
    error {switch a {b}} {extra switch pattern with no body} NONE
    error {switch a {b -}} {no body specified for pattern "b"} NONE
    error {switch -bogus a b c} {bad option "-bogus": must be -exact, -glob, -indexvar, -integer, -matchvar, -nocase, -regexp, or --} {TCL LOOKUP INDEX option -bogus} -tcl 9.1
    error {switch -bogus a b c} {bad option "-bogus": must be -exact, -glob, -indexvar, -matchvar, -nocase, -regexp, or --} {TCL LOOKUP INDEX option} -tcl 8.6
    error {switch -glob -regexp a {a x}} {bad option "-regexp": -glob option already found} {TCL OPERATION SWITCH DOUBLEOPT}

    option -exact {
        type flag
        summary {Matches a pattern that is the same text as STRING; the default.}
        description {A PATTERN matches when it is the same text as STRING. A glob character such as `*` is a plain character.}
        example {switch -exact a* {a* {set r lit}}} lit
        example {switch -exact abc {a* {set r glob} default {set r none}}} none
        error {switch -exact -glob a {a x}} {bad option "-glob": -exact option already found} {TCL OPERATION SWITCH DOUBLEOPT}
    }
    option -glob {
        type flag
        summary {Matches each pattern as a glob pattern.}
        description {Matches STRING against each PATTERN with the rules of `string match`: `*`, `?`, `[chars]`, and `\` before a character to match it as text.}
        example {switch -glob abc {a* {set r glob} abc {set r exact}}} glob
        example {switch -glob -- -a {-* {set r dash}}} dash
        error {switch -glob -exact a {a x}} {bad option "-exact": -glob option already found} {TCL OPERATION SWITCH DOUBLEOPT}
    }
    option -regexp {
        type flag
        summary {Matches each pattern as a regular expression.}
        description {A PATTERN matches when the regular expression has a match anywhere in STRING, with the rules of `regexp`. Anchor it with `^` and `$` for a match of the whole string.}
        example {switch -regexp abc {^b {set r b} {^a.} {set r a}}} a
        example {switch -regexp xabc {b {set r found}}} found
        error {switch -regexp a {(} x} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
        error {switch -regexp a {(} x} {couldn't compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 8.6
    }
    option -integer {
        type flag
        tcl 9.1
        summary {Matches a pattern that is the same integer as STRING.}
        description {STRING and each PATTERN are integers, and a PATTERN matches when it has the same value, such as `16` and `0x10`, or `007` and `7`. A STRING or a PATTERN that is not an integer is an error, also a number such as `1.5`. A last PATTERN of `default` is still the default.}
        example {switch -integer 16 {0x10 {set r hex} default {set r no}}} hex
        example {switch -integer 007 {7 {set r same}}} same
        error {switch -integer x {1 {set r 1}}} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {switch -integer 1.5 {1 {}}} {expected integer but got "1.5"} {TCL VALUE NUMBER}
    }
    option -nocase {
        type flag
        summary {Matches letters with no regard to case.}
        description {Compares STRING and each PATTERN as lowercase, for each way of matching.}
        example {switch -nocase ABC {abc {set r yes}}} yes
        example {switch -nocase -glob ABC {a* {set r yes}}} yes
        example {switch -regexp -nocase ABC {^a {set r y}}} y
        noerrors {A flag has no value to check.}
    }
    option -matchvar {
        value VARNAME
        type {variable name}
        summary {With -regexp, sets a variable to the match and its groups.}
        description {When a PATTERN matches, sets VARNAME to a list: the text of the whole match, then the text of each group of the regular expression. The variable is set before BODY runs, so BODY can read it. It needs `-regexp`.}
        example {switch -regexp -matchvar m abc {(a)(b) {set m}}} {ab a b}
        error {switch -matchvar m a {a x}} {-matchvar option requires -regexp option} NONE
    }
    option -indexvar {
        value VARNAME
        type {variable name}
        summary {With -regexp, sets a variable to the indexes of the match and its groups.}
        description {When a PATTERN matches, sets VARNAME to a list of pairs: the index of the first and of the last character of the whole match, then of each group. It needs `-regexp`.}
        example {switch -regexp -indexvar m abc {(b)c {set m}}} {{1 2} {1 1}}
        error {switch -indexvar m a {a x}} {-indexvar option requires -regexp option} NONE
    }
    option -- {
        type flag
        summary {Ends the options, for a STRING that starts with -.}
        description {The word after `--` is STRING, also when it starts with `-`.}
        example {switch -- -x {-x {set r dash}}} dash
        example {switch -glob -- -nocase {-n* {set r opt}}} opt
        error {switch --} {wrong # args: should be "switch ?-option ...? string ?pattern body ...? ?default body?"} {TCL WRONGARGS}
    }
}
