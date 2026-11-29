# The command reference: tcl::prefix. The format is in
# docs/dev/reference-format.md.

command tcl::prefix {
    area strings
    since 1.0.0-beta.1
    synopsis {tcl::prefix SUBCOMMAND ?ARG ...?}
    summary {Matches a word to the entries of a table by a prefix, as a command does with its options.}
    description {
        The commands that match a word to a table of words by a prefix. A command with options, such as `lsearch`, uses the same rule: a unique prefix of an option is the option.

        TABLE is a list of words. A prefix of an entry is a string that the entry starts with. The comparison is case-sensitive, and an entry is its own prefix. The first argument names the subcommand, and a unique prefix of its name is enough: `tcl::prefix m` is `tcl::prefix match`.
    }
    returns {The result of the subcommand.}
    see {{string first} lsearch {string match}}
    example {tcl::prefix match {apple banana} ban} banana
    example {tcl::prefix all {apple apricot banana} ap} {apple apricot}
    example {tcl::prefix longest {apple apricot banana} a} ap
    example {tcl::prefix m {red green} g} green -note {A unique prefix of a subcommand is the subcommand.}
    error {tcl::prefix bogus} {unknown or ambiguous subcommand "bogus": must be all, longest, or match} NONE
    error {tcl::prefix} {wrong # args: should be "tcl::prefix subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand match {
        synopsis {tcl::prefix match ?-exact? ?-message TEXT? ?-error OPTIONS? TABLE STRING}
        summary {Gives the entry of a table that a string is a unique prefix of.}
        description {
            Gives the entry of TABLE that STRING is a prefix of. When STRING is an entry of TABLE, the result is that entry, also when it is a prefix of other entries. When STRING is a prefix of more than one entry and is not an entry itself, or a prefix of no entry, the match fails.

            A failed match is an error with a message that names each entry of TABLE, such as `bad option "x": must be red or green`. An ambiguous prefix gives `ambiguous option` in place of `bad option`. The error code is `TCL LOOKUP INDEX`, the word of `-message`, and STRING. `-error` changes the error.

            An empty STRING is a prefix of each entry, so with two entries or more it fails as a bad option.
        }
        returns {The entry of TABLE, or an empty string when `-error` is empty and the match fails.}
        see {{tcl::prefix all} {tcl::prefix longest}}
        argument TABLE {
            type list
            summary {The words to match against.}
        }
        argument STRING {
            type string
            summary {The word to match, the full word or a prefix of it.}
        }
        example {tcl::prefix match {apple banana} b} banana
        example {tcl::prefix match {app apple} app} app -note {An entry that is also the prefix of another entry is a match.}
        error {tcl::prefix match {apple apricot} ap} {ambiguous option "ap": must be apple or apricot} {TCL LOOKUP INDEX option ap}
        error {tcl::prefix match {apple apricot} x} {bad option "x": must be apple or apricot} {TCL LOOKUP INDEX option x}
        error {tcl::prefix match {Apple} a} {bad option "a": must be Apple} {TCL LOOKUP INDEX option a} -note {The comparison is case-sensitive.}
        error {tcl::prefix match {red green}} {wrong # args: should be "tcl::prefix match ?options? table string"} {TCL WRONGARGS}
        error {tcl::prefix match -bogus {red green} x} {bad option "-bogus": must be -error, -exact, or -message} {TCL LOOKUP INDEX option}
        error "tcl::prefix match \"a \{b\" a" {unmatched open brace in list} {TCL VALUE LIST BRACE}
        option -exact {
            type flag
            summary {Accepts only a STRING that is a whole entry.}
            description {With `-exact`, a prefix is no match: STRING must be one of the entries of TABLE.}
            example {tcl::prefix match -exact {apple banana} banana} banana
            error {tcl::prefix match -exact {apple banana} ban} {bad option "ban": must be apple or banana} {TCL LOOKUP INDEX option ban}
        }
        option -message {
            value TEXT
            type string
            default option
            summary {Names the kind of word in the message of a failed match.}
            description {The message of a failed match starts with `bad TEXT` or `ambiguous TEXT`, and TEXT is also the third word of the error code.}
            example {catch {tcl::prefix match -message color {red green} x} m; set m} {bad color "x": must be red or green}
            error {tcl::prefix match -message color {red green} x} {bad color "x": must be red or green} {TCL LOOKUP INDEX color x}
            error {tcl::prefix match -message {red green} x} {missing value for -message} NONE
        }
        option -error {
            value OPTIONS
            type {dictionary of return options}
            default {-level 0}
            summary {Sets the return options of a failed match, or turns the error off.}
            description {
                OPTIONS is a dictionary of the options of `return`, such as `-errorcode`. A failed match returns its message with these options and with `-code error`. The default, `-level 0`, makes the error at the place of the call.

                With no `-level` in OPTIONS, the level is 1, as for `return`, so the error comes from the procedure that called `tcl::prefix`. Give `-level 0` with the other options for an error at the place of the call.

                An empty OPTIONS turns the error off: a failed match gives an empty string.
            }
            example {tcl::prefix match -error {} {red green} x} {}
            example {catch {tcl::prefix match -error {-level 0 -errorcode MINE} {red green} x} m o; dict get $o -errorcode} MINE
            example {proc pick {w} { tcl::prefix match -error {-errorcode {APP COLOR}} {red green} $w }
catch {pick x} m o
list $m [dict get $o -errorcode]} {{bad option "x": must be red or green} {APP COLOR}} -note {With no -level, the error comes from the procedure pick.}
            error {tcl::prefix match -error {-level 0 -errorcode MINE} {red green} x} {bad option "x": must be red or green} MINE
            error {tcl::prefix match -error x {red green} x} {error options must have an even number of elements} NONE
        }
    }

    subcommand all {
        synopsis {tcl::prefix all TABLE STRING}
        summary {Gives each entry of a table that starts with a string.}
        description {
            Gives the entries of TABLE that STRING is a prefix of, in the order of TABLE. An empty STRING gives each entry, and a STRING that is a prefix of no entry gives an empty list. The comparison is case-sensitive.
        }
        returns {A list of entries of TABLE, empty when no entry matches.}
        see {{tcl::prefix match} {tcl::prefix longest} lsearch}
        argument TABLE {
            type list
            summary {The words to search.}
        }
        argument STRING {
            type string
            summary {The prefix.}
        }
        example {tcl::prefix all {apple apricot banana} ap} {apple apricot}
        example {tcl::prefix all {apple apricot banana} ""} {apple apricot banana}
        example {tcl::prefix all {apple apricot banana} x} {}
        error {tcl::prefix all {apple apricot banana}} {wrong # args: should be "tcl::prefix all table string"} {TCL WRONGARGS}
        error "tcl::prefix all \"a \{b\" a" {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }

    subcommand longest {
        synopsis {tcl::prefix longest TABLE STRING}
        summary {Gives the longest common prefix of the entries of a table that start with a string.}
        description {
            Finds the entries of TABLE that STRING is a prefix of, and gives the longest string that each of them starts with. The result starts with STRING, so it completes STRING as far as the table allows, as a shell completes a word.

            A STRING that is a prefix of no entry gives an empty string. An empty STRING gives the longest common prefix of the whole table. That prefix is empty when the entries start with different characters.
        }
        returns {A string: STRING or a longer prefix, or an empty string when no entry matches.}
        see {{tcl::prefix all} {tcl::prefix match}}
        argument TABLE {
            type list
            summary {The words to search.}
        }
        argument STRING {
            type string
            summary {The prefix to extend.}
        }
        example {tcl::prefix longest {apple apricot banana} a} ap
        example {tcl::prefix longest {apple apricot banana} apple} apple
        example {tcl::prefix longest {apple apricot banana} x} {}
        example {tcl::prefix longest {apple apricot banana} ""} {}
        example {tcl::prefix longest {apple apricot} ""} ap
        error {tcl::prefix longest {apple}} {wrong # args: should be "tcl::prefix longest table string"} {TCL WRONGARGS}
        error "tcl::prefix longest \"a \{b\" a" {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
}
