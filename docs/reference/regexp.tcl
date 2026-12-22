# The command reference: regexp. The format is in
# docs/dev/reference-format.md.

command regexp {
    area strings
    since 1.0.0-beta.1
    synopsis {regexp ?OPTION ...? EXP STRING ?MATCHVAR? ?SUBMATCHVAR ...?}
    summary {Finds a match of a regular expression in a string.}
    description {
        Searches STRING for the first match of the regular expression EXP. With no option of its kind, it gives 1 for a match and 0 for no match, puts the text of the match in MATCHVAR, and puts the text of each group in parentheses in the next SUBMATCHVAR, in the order of the open parentheses. A group that has no part in the match gives an empty string, and a variable with no group of its own gets an empty string too. With no match the variables do not change.

        EXP has the syntax of the advanced regular expressions of Tcl:

        - `.` any character, `[...]` a set such as `[a-z]` or `[[:alpha:]]`, and `[^...]` the characters not in the set;
        - `*`, `+`, `?`, and `{M,N}` for a count, and `*?`, `+?`, and `??` for the shortest match;
        - `^` and `$` for the start and the end of STRING, and `\A` and `\Z` for the same with each option;
        - `\d`, `\w`, and `\s` for a digit, a word character, and white space, and `\D`, `\W`, and `\S` for the others;
        - `\m`, `\M`, and `\y` for the start, the end, and either edge of a word;
        - `(...)` for a group, `(?:...)` for a group that is not counted, `\1` to `\9` for the text of a group, and `(?=...)` and `(?!...)` for a lookahead;
        - `(?i)` and the other letters of an embedded option at the start, and `***=` at the start for a literal EXP.

        Put EXP in braces, so that the Tcl parser does not change its backslashes and brackets. A character class such as `\w` and `[[:alpha:]]` matches each Unicode letter, also the letters outside ASCII.

        The options come before EXP, and `--` ends them, so an EXP that starts with `-` needs `--`. An option needs its whole name, except that a prefix of `-nocase` such as `-noc` is `-nocase`.
    }
    returns {1 for a match and 0 for none, the count of matches with `-all`, a list with `-inline`, or a list of the groups and the flags with `-about`.}
    see {regsub {string match} lsearch scan {string first}}
    release {In Tcl 9.1 the message of a bad regular expression starts with `cannot compile`, and in Tcl 8.6 with `couldn't compile`.}
    argument EXP {
        type {regular expression}
        summary {The pattern to find.}
    }
    argument STRING {
        type string
        summary {The text to search.}
    }
    argument MATCHVAR {
        type {variable name}
        optional
        summary {The variable for the text of the match, or its indexes with `-indices`.}
    }
    argument SUBMATCHVAR {
        type {variable name}
        optional
        repeats
        summary {A variable for the text of the next group in parentheses.}
    }
    example {regexp {^\d+$} 42} 1
    example {regexp {^\d+$} 42abc} 0
    example {regexp {(\d+)-(\d+)} "pages 12-40" all from to; list $all $from $to} {12-40 12 40}
    example {regexp -inline {(\d+)-(\d+)} "pages 12-40"} {12-40 12 40}
    example {regexp -all -inline {#\w+} "a #b c #d"} {{#b} #d}
    example {regexp {(a)|(b)} b m x y; list $m $x $y} {b {} b} -note {The first group has no part in the match.}
    example {regexp -inline {a+?} aaa} a -note {A quantifier with ? gives the shortest match.}
    example {regexp -inline {(a)\1} xaay} {aa a}
    example {regexp -inline {\w+} "héllo wörld"} héllo
    example {regexp -inline {***=a.b} xa.b} a.b -note {With ***= the dot is a plain character.}
    example {regexp -- -a -a} 1
    error {regexp {(} x} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
    error {regexp {(} x} {couldn't compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 8.6
    error {regexp {[} a} {cannot compile regular expression pattern: brackets [] not balanced} {REGEXP REG_EBRACK {brackets [] not balanced}} -tcl 9.1
    error {regexp {*} a} {cannot compile regular expression pattern: invalid quantifier operand} {REGEXP REG_BADRPT {invalid quantifier operand}} -tcl 9.1
    error {regexp {a{2,1}} a} {cannot compile regular expression pattern: invalid repetition count(s)} {REGEXP REG_BADBR {invalid repetition count(s)}} -tcl 9.1
    error {regexp -bogus a a} {bad option "-bogus": must be -all, -about, -indices, -inline, -expanded, -line, -linestop, -lineanchor, -nocase, -start, or --} {TCL LOOKUP INDEX switch}
    error {regexp a} {wrong # args: should be "regexp ?-option ...? exp string ?matchVar? ?subMatchVar ...?"} {TCL WRONGARGS}

    option -nocase {
        type flag
        summary {Matches letters with no regard to case.}
        description {Upper case and lower case letters of EXP and of STRING match each other. The variables get the text of STRING as it is.}
        example {regexp -nocase {ABC} xabcx} 1
        example {regexp -nocase -inline {[a-z]+} ABC} ABC
        noerrors {A flag has no value to check.}
    }
    option -all {
        type flag
        summary {Finds each match in place of the first one.}
        description {
            Finds each match that does not overlap the one before it, from the start of STRING to the end, and gives the count of matches. The variables get the match and the groups of the last match. An EXP that matches an empty string matches at each place between characters.

            With `-inline`, the result is the text of each match and of its groups, in one flat list.
        }
        example {regexp -all {a} banana} 3
        example {regexp -all {x} banana} 0
        example {regexp -all {a(.)} banana m g; list $m $g} {an n}
        example {regexp -all -inline {(a)(b)?} "ab a"} {ab a b a a {}}
        noerrors {A flag has no value to check.}
    }
    option -inline {
        type flag
        summary {Gives the match and its groups as a list, and sets no variable.}
        description {Gives a list of the match and of each group, in place of 1 or 0. No match gives an empty list. With `-all` the list has the match and the groups of each match, one after the other. A MATCHVAR with `-inline` is an error.}
        example {regexp -inline {(a)(x)?} abc} {a a {}}
        example {regexp -inline {z} abc} {}
        error {regexp -inline a b c} {regexp match variables not allowed when using -inline} NONE
    }
    option -indices {
        type flag
        summary {Gives the first and last index of each match and group in place of its text.}
        description {Each variable, or each element of the result with `-inline`, is a list of the index of the first character and of the last character. A group that has no part in the match gives `-1 -1`. An empty match gives a last index one less than the first.}
        example {regexp -indices {b+} abbbc m; set m} {1 3}
        example {regexp -indices -inline {(b)(x)?} abc} {{1 1} {1 1} {-1 -1}}
        example {regexp -all -inline -indices {a} banana} {{1 1} {3 3} {5 5}}
        noerrors {A flag has no value to check.}
    }
    option -start {
        value INDEX
        type index
        default 0
        summary {Starts the search at an index of STRING.}
        description {
            The search starts at INDEX, and the indexes of `-indices` count from the start of STRING. `^` does not match at INDEX unless INDEX is 0, and `\A` does match there. An INDEX below 0 is 0. `end` is the place after the last character, so `-start end` finds only an empty match.
        }
        example {regexp -start 2 -inline {a.} banana} an
        example {regexp -start 3 -indices {a} banana m; set m} {3 3}
        example {regexp -start 1 {^a} aa} 0
        example {regexp -start 1 {\Aa} aa} 1
        example {regexp -start end {$} abc} 1
        error {regexp -start x {b} banana} {bad index "x": must be integer?[+-]integer? or end?[+-]integer?} {TCL VALUE INDEX}
    }
    option -line {
        type flag
        summary {Makes the newlines of STRING the ends of lines: both -linestop and -lineanchor.}
        description {With `-line`, `^` and `$` match at the start and at the end of each line, and `.` and a set with `^` do not match a newline. It is the same as `-linestop` with `-lineanchor`.}
        example {regexp -line {^b$} "a\nb\nc"} 1
        example {regexp {^b$} "a\nb\nc"} 0
        example {regexp -line {a.c} "a\nc"} 0
        noerrors {A flag has no value to check.}
    }
    option -linestop {
        type flag
        summary {Stops `.` and a set with `^` at a newline.}
        description {With `-linestop`, `.` and a set such as `[^a]` do not match a newline. `^` and `$` still match only at the ends of STRING.}
        example {regexp -linestop {a.c} "a\nc"} 0
        example {regexp {a.c} "a\nc"} 1
        noerrors {A flag has no value to check.}
    }
    option -lineanchor {
        type flag
        summary {Makes `^` and `$` match at the start and at the end of each line.}
        description {With `-lineanchor`, `^` also matches after each newline, and `$` before each newline. `.` still matches a newline.}
        example {regexp -lineanchor {^b$} "a\nb\nc"} 1
        noerrors {A flag has no value to check.}
    }
    option -expanded {
        type flag
        summary {Ignores the white space and the `#` comments of EXP.}
        description {With `-expanded`, white space in EXP is no part of the pattern, and `#` starts a comment to the end of the line. A backslash before a space or a `#` makes it part of the pattern. The embedded option `(?x)` at the start of EXP does the same.}
        example {regexp -expanded {a b # a comment} ab} 1
        example {regexp {(?x) a b } ab} 1
        noerrors {A flag has no value to check.}
    }
    option -about {
        type flag
        summary {Gives facts about EXP in place of a search.}
        description {With `-about`, `regexp` compiles EXP and gives a list of two elements: the count of groups in parentheses, and a list of flags about the pattern, such as `REG_UNONPOSIX` for a feature that POSIX does not have. STRING is not needed.}
        example {regexp -about {(a)(b)}} {2 {}}
        example {regexp -about {(a)(?:b)(c)}} {2 REG_UNONPOSIX}
        error {regexp -about {(}} {cannot compile regular expression pattern: parentheses () not balanced} {REGEXP REG_EPAREN {parentheses () not balanced}} -tcl 9.1
    }
}
