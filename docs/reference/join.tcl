# The command reference: join. The format is in
# docs/dev/reference-format.md.

command join {
    area strings
    since 1.0.0-beta.1
    synopsis {join LIST ?JOINSTRING?}
    summary {Makes a string of the elements of a list with a separator between them.}
    description {
        Gives the elements of LIST, each as its text, with JOINSTRING between each two of them. An element that is itself a list gives its text with no braces added. JOINSTRING can have any count of characters, and an empty JOINSTRING joins the elements with no text between them.

        An empty LIST gives an empty string, and a list of one element gives that element. `join` is the reverse of `split` for a separator of one character.
    }
    returns {The joined string.}
    see {split concat {string cat} list}
    argument LIST {
        type list
        summary {The elements to join.}
    }
    argument JOINSTRING {
        type string
        default {a space}
        optional
        summary {The text between each two elements.}
    }
    example {join {a b c} ", "} {a, b, c}
    example {join {a b c}} {a b c}
    example {join {a b c} ""} abc
    example {join [list a {b c}] |} {a|b c}
    example {join {}} {}
    example {join [split 2026-11-29 -] /} 2026/11/29
    error "join \"a \{b\" ," {unmatched open brace in list} {TCL VALUE LIST BRACE}
    error {join {a} , x} {wrong # args: should be "join list ?joinString?"} {TCL WRONGARGS}
}
