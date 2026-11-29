# The command reference: concat. The format is in
# docs/dev/reference-format.md.

command concat {
    area strings
    since 1.0.0-beta.1
    synopsis {concat ?ARG ...?}
    summary {Joins its arguments with one space, after it trims the white space at the ends of each one.}
    description {
        Removes the white space at the start and at the end of each ARG, drops each ARG that is then empty, and joins the others with one space. The white space inside an ARG stays as it is.

        When each ARG is a list, the result is one list with the elements of each of them, in order: `concat` of lists makes a flat list one level deep. An element that is a list stays one element.

        With no ARG, or with only empty or blank ones, the result is an empty string.
    }
    returns {The joined string.}
    see {list lappend join append {string cat}}
    argument ARG {
        type string
        optional
        repeats
        summary {A value to join, often a list.}
    }
    example {concat {a b} {c d}} {a b c d}
    example {concat {a {b c}} d} {a {b c} d}
    example {concat " a  b " c} {a  b c} -note {The two spaces inside the first argument stay.}
    example {concat a {} b} {a b}
    example {concat} {}
    noerrors {Each value is a string, so each call with any count of arguments has a result.}
}
