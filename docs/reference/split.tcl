# The command reference: split. The format is in
# docs/dev/reference-format.md.

command split {
    area strings
    since 1.0.0-beta.1
    synopsis {split STRING ?SPLITCHARS?}
    synopsis {split STRING SPLITCHARS -grapheme}
    summary {Makes a list of the parts of a string between separator characters.}
    description {
        Cuts STRING at each character that is in SPLITCHARS, and gives the parts as a list. The separators are not in the result. Each character of SPLITCHARS is a separator on its own, so a SPLITCHARS of `::` cuts at each colon.

        Two separators in a row give an empty element between them, and a separator at the start or at the end gives an empty element there. With no SPLITCHARS the separators are space, tab, newline, and carriage return.

        An empty SPLITCHARS cuts between each two characters, so the result has one element for each character. An empty STRING gives an empty list.

        With `-grapheme` as the third argument, the unit is the grapheme cluster in place of the character. The form with `-grapheme` needs the module ztcl::text in the build, with no `package require`.
    }
    returns {A list of the parts of STRING.}
    see {join {regexp} {string map} lindex {tcl_endOfWord}}
    difference {The form with `-grapheme` is new in ztcl. In Tcl a third argument is an error.}
    argument STRING {
        type string
        summary {The text to cut.}
    }
    argument SPLITCHARS {
        type string
        default {space, tab, newline, and carriage return}
        optional
        summary {The separator characters, each one on its own.}
    }
    example {split "a,b,,c" ,} {a b {} c}
    example {split ",a," ,} {{} a {}}
    example {split abc ""} {a b c}
    example {split "a b\tc"} {a b c}
    example {split "a,b;c" ",;"} {a b c} -note {Each character of the second argument is a separator.}
    example {split ""} {}
    error {split a b c} {wrong # args: should be "split string ?splitChars?"} {TCL WRONGARGS}
    error {split "a b" " " -bogus} {wrong # args: should be "split string ?splitChars?"} {TCL WRONGARGS}

    option -grapheme {
        ztcl 1.0.0-beta.1
        type flag
        summary {Splits in grapheme clusters in place of characters.}
        description {
            With `-grapheme`, an empty SPLITCHARS gives each grapheme cluster as one element, so a letter keeps its combining marks and a flag keeps its two regional indicators. A character of SPLITCHARS cuts only where it is a whole cluster: a letter that has a combining mark after it is not a separator.

            The option is the third argument, after SPLITCHARS. As the second argument, `-grapheme` is a SPLITCHARS of nine characters.
        }
        example {split "éx" "" -grapheme} "é x"
        example {llength [split "\U1F1FA\U1F1F8x" "" -grapheme]} 2 -note {A flag of two regional indicators is one cluster.}
        example {llength [split "\U1F1FA\U1F1F8x" ""]} 3
        example {split "é,x" , -grapheme} "é x"
        example {split "áb" a -grapheme} "áb" -note {The a has a combining accent after it, so it is no whole cluster and no separator.}
        error {split abc "" x} {wrong # args: should be "split string ?splitChars?"} {TCL WRONGARGS}
    }
}
