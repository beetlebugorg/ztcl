# The command reference: unicode. The format is in
# docs/dev/reference-format.md.

command unicode {
    area strings
    since 1.0.0-beta.19
    tcl 9.1
    synopsis {unicode SUBCOMMAND ?-profile PROFILE? STRING}
    summary {Gives a normal form of Unicode of a string.}
    description {
        The normal forms of Unicode (UAX #15) of Tcl 9.1 (TIP 726). Two strings that look the same can have different characters: `é` is one character, U+00E9, or two, `e` and the combining acute accent U+0301. Each normal form gives one of them, so two strings compare equal in a normal form when they are equal in Unicode.

        `tonfd` and `tonfkd` decompose the characters, and `tonfc` and `tonfkc` decompose and then compose them again. The compatibility forms, `tonfkc` and `tonfkd`, also replace a character with the plain characters that it stands for, such as the ligature `ﬁ` with `fi`. The data is the Unicode Character Database 18.0.0.

        A surrogate half, from `\uD800` to `\uDFFF`, has no normal form. With the profile `strict`, the default, it is an error with its index. With `replace`, it becomes U+FFFD.
    }
    returns {The string in the normal form.}
    see {{string compare} {encoding convertto}}
    setup {proc cps s {join [lmap c [split $s ""] {format U+%04X [scan $c %c]}]}}
    example {expr {[unicode tonfc e\u0301] eq "\u00E9"}} 1
    error {unicode} {wrong # args: should be "unicode subcommand ?arg ...?"} {TCL WRONGARGS}
    error {unicode tonf x} {unknown or ambiguous subcommand "tonf": must be tonfc, tonfd, tonfkc, or tonfkd} {TCL LOOKUP SUBCOMMAND tonf}

    subcommand tonfc {
        synopsis {unicode tonfc ?-profile PROFILE? STRING}
        summary {Gives the form NFC of a string: the canonical composition.}
        description {Decomposes each character by its canonical decomposition, puts each run of combining marks in the canonical order, and joins each pair that has a composite, such as `e` and U+0301 to `é`.}
        returns {The string in the form NFC.}
        see {{unicode tonfd} {unicode tonfkc} {unicode tonfkd}}
        argument STRING {
            type string
            summary {The text to normalize.}
        }
        example {cps [unicode tonfc e\u0301]} {U+00E9}
        example {cps [unicode tonfc \u1100\u1161\u11A8]} {U+AC01} -note {Three jamo of Hangul join to one syllable.}
        example {cps [unicode tonfc \uFB01]} {U+FB01} -note {A compatibility character stays.}
        error {unicode tonfc a\uD800b} {unexpected character at index 1: 'U+00D800'} {TCL ENCODING ILLEGALSEQUENCE 1}
        error {unicode tonfc} {wrong # args: should be "unicode tonfc ?-profile PROFILE? STRING"} {TCL WRONGARGS}
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict}
            summary {Sets what a surrogate half gives.}
            description {With `strict`, a surrogate half is an error. With `replace`, it becomes U+FFFD. The profile `tcl8` of `encoding` is an error here.}
            example {cps [unicode tonfc -profile replace a\uD800b]} {U+0061 U+FFFD U+0062}
            error {unicode tonfc -profile tcl8 x} {Invalid value "tcl8" supplied for option "-profile". Must be "strict" or "replace".} NONE
        }
    }

    subcommand tonfd {
        synopsis {unicode tonfd ?-profile PROFILE? STRING}
        summary {Gives the form NFD of a string: the canonical decomposition.}
        description {Decomposes each character by its full canonical decomposition, and puts each run of combining marks in the canonical order: by their combining class, with marks of the same class in the order of the text.}
        returns {The string in the form NFD.}
        see {{unicode tonfc} {unicode tonfkc} {unicode tonfkd}}
        argument STRING {
            type string
            summary {The text to normalize.}
        }
        example {cps [unicode tonfd \u00E9]} {U+0065 U+0301}
        example {cps [unicode tonfd \u1E0A\u0323]} {U+0044 U+0323 U+0307} -note {The dot below (class 220) comes before the dot above (class 230).}
        example {cps [unicode tonfd \uAC01]} {U+1100 U+1161 U+11A8}
        error {unicode tonfd a\uD800b} {unexpected character at index 1: 'U+00D800'} {TCL ENCODING ILLEGALSEQUENCE 1}
        error {unicode tonfd} {wrong # args: should be "unicode tonfd ?-profile PROFILE? STRING"} {TCL WRONGARGS}
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict}
            summary {Sets what a surrogate half gives.}
            description {With `strict`, a surrogate half is an error. With `replace`, it becomes U+FFFD. The profile `tcl8` of `encoding` is an error here.}
            example {cps [unicode tonfd -profile replace a\uD800b]} {U+0061 U+FFFD U+0062}
            error {unicode tonfd -profile tcl8 x} {Invalid value "tcl8" supplied for option "-profile". Must be "strict" or "replace".} NONE
        }
    }

    subcommand tonfkc {
        synopsis {unicode tonfkc ?-profile PROFILE? STRING}
        summary {Gives the form NFKC of a string: the compatibility composition.}
        description {As `unicode tonfc`, with the compatibility decomposition in place of the canonical one: a ligature, a circled digit, or a width variant becomes its plain characters.}
        returns {The string in the form NFKC.}
        see {{unicode tonfc} {unicode tonfd} {unicode tonfkd}}
        argument STRING {
            type string
            summary {The text to normalize.}
        }
        example {unicode tonfkc \uFB01\u2460} {fi1}
        example {cps [unicode tonfkc \uFF21]} {U+0041} -note {A fullwidth A becomes A.}
        error {unicode tonfkc a\uD800b} {unexpected character at index 1: 'U+00D800'} {TCL ENCODING ILLEGALSEQUENCE 1}
        error {unicode tonfkc} {wrong # args: should be "unicode tonfkc ?-profile PROFILE? STRING"} {TCL WRONGARGS}
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict}
            summary {Sets what a surrogate half gives.}
            description {With `strict`, a surrogate half is an error. With `replace`, it becomes U+FFFD. The profile `tcl8` of `encoding` is an error here.}
            example {cps [unicode tonfkc -profile replace a\uD800b]} {U+0061 U+FFFD U+0062}
            error {unicode tonfkc -profile tcl8 x} {Invalid value "tcl8" supplied for option "-profile". Must be "strict" or "replace".} NONE
        }
    }

    subcommand tonfkd {
        synopsis {unicode tonfkd ?-profile PROFILE? STRING}
        summary {Gives the form NFKD of a string: the compatibility decomposition.}
        description {As `unicode tonfd`, with the compatibility decomposition in place of the canonical one.}
        returns {The string in the form NFKD.}
        see {{unicode tonfc} {unicode tonfd} {unicode tonfkc}}
        argument STRING {
            type string
            summary {The text to normalize.}
        }
        example {cps [unicode tonfkd \u01C4\u0323]} {U+0044 U+005A U+0323 U+030C}
        example {unicode tonfkd \u2460} {1}
        error {unicode tonfkd a\uD800b} {unexpected character at index 1: 'U+00D800'} {TCL ENCODING ILLEGALSEQUENCE 1}
        error {unicode tonfkd} {wrong # args: should be "unicode tonfkd ?-profile PROFILE? STRING"} {TCL WRONGARGS}
        option -profile {
            value PROFILE
            type {profile name}
            default strict
            values {replace strict}
            summary {Sets what a surrogate half gives.}
            description {With `strict`, a surrogate half is an error. With `replace`, it becomes U+FFFD. The profile `tcl8` of `encoding` is an error here.}
            example {cps [unicode tonfkd -profile replace a\uD800b]} {U+0061 U+FFFD U+0062}
            error {unicode tonfkd -profile tcl8 x} {Invalid value "tcl8" supplied for option "-profile". Must be "strict" or "replace".} NONE
        }
    }
}
